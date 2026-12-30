//
//  ContentView.swift
//  GripSense Brush
//
//  Created by Jinia Randhawa on 2026-06-21.
//

import CoreBluetooth
import CryptoKit
import Foundation
import Observation
import SwiftUI
import UIKit

private let weakGripRawThreshold = 10.0
private let excessiveGripRawThreshold = 42.0
private let brushingSessionDurationSeconds = 120
private let squeezeGetReadySeconds = 2
private let squeezeTestSeconds = 5
private let rawToGramsLogSquaredCoefficient = 0.021873
private let rawToGramsLogCoefficient = 0.632204
private let rawToGramsIntercept = 2.830084

private func rawToGrams(_ raw: Double) -> Double {
    guard raw > 0 else { return 0 }

    let x = log(raw)
    let logGrams = rawToGramsLogSquaredCoefficient * pow(x, 2) + rawToGramsLogCoefficient * x + rawToGramsIntercept
    return exp(logGrams)
}

private func rawToKilograms(_ raw: Double) -> Double {
    rawToGrams(raw) / 1_000
}

private func formattedGripForceKilograms(fromRaw raw: Double) -> String {
    String(format: "%.2f kg", rawToKilograms(raw))
}

struct ContentView: View {
    @AppStorage("userProfilesData") private var userProfilesData = Data()
    @AppStorage("currentProfileID") private var currentProfileID = ""
    @State private var userProfiles: [UserProfile] = []
    @State private var lastWeakTrendAlertSessionID = ""
    @State private var authMode: AuthenticationMode = .signIn
    @State private var authEmail = ""
    @State private var authFirstName = ""
    @State private var authLastName = ""
    @State private var authPassword = ""
    @State private var isPasswordVisible = false
    @State private var authMessage = ""
    @State private var bleGripReader = BLEGripReader()
    @State private var isBrushing = false
    @State private var elapsedSeconds = 0
    @State private var weakSamples = 0
    @State private var comfortableSamples = 0
    @State private var excessiveSamples = 0
    @State private var sessionAverage = 250.0
    @State private var sessionGripSamples: [SessionGripSample] = []
    @State private var sessionStartedAt: Date?
    @State private var lastReadingAt: Date?
    @State private var sessionClockTask: Task<Void, Never>?
    @State private var sessionTimeoutTask: Task<Void, Never>?
    @State private var lastSessionScore: Int?
    @State private var gripHistory: [GripSessionAverage] = []
    @State private var maxGripHistory: [MaxGripStrengthReading] = []
    @State private var showGripTrendAlert = false
    @State private var gripTrendAlertMessage = ""
    @State private var showSqueezePrompt = false
    @State private var showPrivacyPolicy = false
    @State private var showDeleteAccountConfirmation = false
    @State private var squeezePromptPhase: SqueezePromptPhase = .getReady
    @State private var squeezePromptSecondsRemaining = squeezeGetReadySeconds
    @State private var squeezePromptTask: Task<Void, Never>?
    @State private var squeezeRawSamples: [Double] = []
    @State private var didStartSqueezePrompt = false

    private var gripStrength: Double {
        bleGripReader.gripStrength ?? 0
    }

    private var currentProfile: UserProfile? {
        userProfiles.first { $0.id.uuidString == currentProfileID }
    }

    private var displayedGripStrength: Double {
        if isBrushing || totalSamples == 0 {
            gripStrength
        } else {
            sessionAverage
        }
    }

    private var gripState: GripState {
        GripState(strength: displayedGripStrength)
    }

    private var displayedGripCaption: String {
        isBrushing || totalSamples == 0 ? "sensor value" : "sustained average"
    }

    private var trendInsight: GripTrendInsight {
        GripTrendInsight(history: gripHistory)
    }

    private var recentGripHistory: [GripSessionAverage] {
        Array(gripHistory.prefix(14))
    }

    private var olderGripHistory: [GripSessionAverage] {
        Array(gripHistory.dropFirst(14))
    }

    private var recentMaxGripHistory: [MaxGripStrengthReading] {
        Array(maxGripHistory.prefix(14))
    }

    private var maxGripTrendInsight: MaxGripTrendInsight {
        MaxGripTrendInsight(readings: maxGripHistory)
    }

    private var elapsedTimeText: String {
        let minutes = elapsedSeconds / 60
        let seconds = elapsedSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    private var totalSamples: Int {
        weakSamples + comfortableSamples + excessiveSamples
    }

    private var goodPercentage: Int {
        guard totalSamples > 0 else { return 0 }
        return Int((Double(comfortableSamples) / Double(totalSamples) * 100).rounded())
    }

    private var weakPercentage: Int {
        guard totalSamples > 0 else { return 0 }
        return Int((Double(weakSamples) / Double(totalSamples) * 100).rounded())
    }

    private var excessivePercentage: Int {
        guard totalSamples > 0 else { return 0 }
        return Int((Double(excessiveSamples) / Double(totalSamples) * 100).rounded())
    }

    var body: some View {
        NavigationStack {
            Group {
                if let currentProfile {
                    ScrollView {
                        VStack(spacing: 18) {
                            headerView
                            bleConnectionView
                            liveGripView
                            sessionSummary
                            gripTrendView
                            gripHistoryView
                            squeezeTestView
                            gripGuide
                            sendReportButton
                            accountManagementView
                        }
                        .padding(20)
                    }
                    .navigationTitle("")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Text("Hi \(currentProfile.firstName)")
                                .font(.headline)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Sign Out", action: signOut)
                        }
                    }
                } else {
                    authenticationView
                        .navigationTitle(authMode.title)
                }
            }
            .background(Color(.systemGroupedBackground))
            .onAppear(perform: loadProfiles)
            .overlay {
                if showSqueezePrompt {
                    squeezePromptView
                }
            }
            .onChange(of: bleGripReader.latestReadingID) { _, _ in
                recordToothbrushReading()
            }
            .onChange(of: bleGripReader.latestMaxGripReadingID) { _, _ in
                recordMaxGripReading()
            }
            .onChange(of: bleGripReader.latestSqueezeTestID) { _, _ in
                startSqueezeTestFromHardware()
            }
            .onChange(of: bleGripReader.connectionState) { _, newState in
                if isBrushing && newState == .idle {
                    finishSession()
                }
            }
            .onDisappear {
                sessionClockTask?.cancel()
                sessionTimeoutTask?.cancel()
                squeezePromptTask?.cancel()
            }
            .alert("Grip trend needs attention", isPresented: $showGripTrendAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(gripTrendAlertMessage)
            }
            .alert("Delete account?", isPresented: $showDeleteAccountConfirmation) {
                Button("Cancel", role: .cancel) { }
                Button("Delete Account", role: .destructive, action: deleteCurrentAccount)
            } message: {
                Text("This removes your profile and saved grip history from this device.")
            }
            .sheet(isPresented: $showPrivacyPolicy) {
                PrivacyPolicyView(agreeAction: acceptPrivacyPolicy)
                    .interactiveDismissDisabled(true)
            }
        }
    }

    private var headerView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Current grip")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(gripState.title)
                        .font(.largeTitle.bold())
                        .foregroundStyle(gripState.color)
                }

                Spacer()

                Image(systemName: gripState.symbolName)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(gripState.color)
                    .frame(width: 56, height: 56)
                    .background(gripState.color.opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
            }

            Text(gripState.message)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var authenticationView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 58, height: 58)
                            .background(.green, in: Circle())

                        VStack(alignment: .leading, spacing: 4) {
                            Text("GripSense")
                                .font(.largeTitle.bold())
                            Text("Sign in to use your GripSense")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        Capsule()
                            .fill(Color.orange)
                        Capsule()
                            .fill(Color.green)
                        Capsule()
                            .fill(Color.red)
                    }
                    .frame(height: 8)
                    .accessibilityHidden(true)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                Picker("Account mode", selection: $authMode) {
                    ForEach(AuthenticationMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .tint(.green)

                VStack(alignment: .leading, spacing: 14) {
                    Text(authMode.title)
                        .font(.title2.bold())

                    if authMode == .createAccount {
                        TextField("First name", text: $authFirstName)
                            .textContentType(.givenName)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()

                        TextField("Last name", text: $authLastName)
                            .textContentType(.familyName)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                    }

                    TextField("Email", text: $authEmail)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .autocorrectionDisabled()

                    passwordField

                    if !authMessage.isEmpty {
                        Text(authMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    Button {
                        handleAuthentication()
                    } label: {
                        Label(authMode.buttonTitle, systemImage: authMode.symbolName)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                }
                .textFieldStyle(.roundedBorder)
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .padding(20)
        }
    }

    private var passwordField: some View {
        HStack(spacing: 8) {
            Group {
                if isPasswordVisible {
                    TextField("Password", text: $authPassword)
                        .textContentType(authMode == .createAccount ? .newPassword : .password)
                } else {
                    SecureField("Password", text: $authPassword)
                        .textContentType(authMode == .createAccount ? .newPassword : .password)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            Button {
                isPasswordVisible.toggle()
            } label: {
                Image(systemName: isPasswordVisible ? "eye.slash" : "eye")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(isPasswordVisible ? "Hide password" : "Show password")
            }
            .buttonStyle(.plain)
        }
    }

    private var bleConnectionView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: bleGripReader.connectionState.symbolName)
                    .font(.title2)
                    .foregroundStyle(bleGripReader.connectionState.color)
                    .frame(width: 34, height: 34)
                    .background(bleGripReader.connectionState.color.opacity(0.12), in: Circle())

                VStack(alignment: .leading, spacing: 4) {
                    Text(bleGripReader.connectionState.title)
                        .font(.headline)
                    Text(bleGripReader.statusMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()
            }

            HStack(spacing: 12) {
                Button {
                    bleGripReader.startScanning()
                } label: {
                    Label("Scan", systemImage: "dot.radiowaves.left.and.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(!bleGripReader.canScan)

                Button {
                    bleGripReader.disconnect()
                } label: {
                    Label("Disconnect", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!bleGripReader.canDisconnect)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var liveGripView: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .stroke(Color(.systemGray5), lineWidth: 22)

                Circle()
                    .trim(from: 0, to: min(displayedGripStrength / excessiveGripRawThreshold, 1))
                    .stroke(gripState.color, style: StrokeStyle(lineWidth: 22, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.25), value: displayedGripStrength)

                VStack(spacing: 4) {
                    Text("\(Int(displayedGripStrength.rounded()))")
                        .font(.system(size: 56, weight: .bold, design: .rounded))
                    Text(displayedGripCaption)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 220, height: 220)
            .accessibilityLabel("Grip strength")
            .accessibilityValue("\(Int(displayedGripStrength.rounded())) \(displayedGripCaption), \(gripState.title)")

            HStack {
                Label("Toothbrush data", systemImage: "sensor.tag.radiowaves.forward")
                    .font(.headline)
                Spacer()
                Text(bleGripReader.gripStrength == nil ? "Waiting" : "SmartToothbrush")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(bleGripReader.gripStrength == nil ? Color.secondary : Color.green)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background((bleGripReader.gripStrength == nil ? Color.secondary : Color.green).opacity(0.12), in: Capsule())
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var sessionSummary: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(isBrushing ? "Brush On" : "Last Session", systemImage: "clock")
                    .font(.headline)
                Spacer()
                Text(elapsedTimeText)
                    .font(.title3.monospacedDigit().weight(.semibold))
            }

            HStack(spacing: 10) {
                MetricTile(title: "Comfort", value: "\(goodPercentage)%", color: .green)
                MetricTile(title: "Weak", value: "\(weakPercentage)%", color: .orange)
                MetricTile(title: "Excessive", value: "\(excessivePercentage)%", color: .red)
            }

            if let lastSessionScore {
                Label("Last brushing session was comfortable for \(lastSessionScore)% of samples.", systemImage: "chart.xyaxis.line")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("Turn on the toothbrush to start tracking automatically.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var gripTrendView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("During Brushing Trend")
                .font(.headline)

            HStack(alignment: .top, spacing: 12) {
                Image(systemName: trendInsight.symbolName)
                    .font(.title2)
                    .foregroundStyle(trendInsight.color)
                    .frame(width: 34, height: 34)
                    .background(trendInsight.color.opacity(0.12), in: Circle())

                VStack(alignment: .leading, spacing: 5) {
                    Text(trendInsight.title)
                        .font(.headline)
                    Text(trendInsight.message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let comparisonText = trendInsight.comparisonText {
                Text(comparisonText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var gripHistoryView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("During Brushing", systemImage: "calendar.badge.clock")
                    .font(.headline)

                Spacer()

                if !olderGripHistory.isEmpty {
                    NavigationLink {
                        GripHistoryPage(sessions: olderGripHistory, deleteSession: deleteSession)
                    } label: {
                        Label("Grip History", systemImage: "chevron.right")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Open older grip history")
                }
            }

            if gripHistory.isEmpty {
                Text("Turn the toothbrush on and off to save its average grip reading.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 10) {
                    ForEach(recentGripHistory) { session in
                        GripHistoryRow(session: session) {
                            deleteSession(session.id)
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var squeezeTestView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Squeeze Test", systemImage: "hand.raised.fill")
                .font(.headline)

            HStack(alignment: .top, spacing: 12) {
                Image(systemName: maxGripTrendInsight.symbolName)
                    .font(.title2)
                    .foregroundStyle(maxGripTrendInsight.color)
                    .frame(width: 34, height: 34)
                    .background(maxGripTrendInsight.color.opacity(0.12), in: Circle())

                VStack(alignment: .leading, spacing: 5) {
                    Text(maxGripTrendInsight.title)
                        .font(.headline)
                    Text(maxGripTrendInsight.message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let comparisonText = maxGripTrendInsight.comparisonText {
                Text(comparisonText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if recentMaxGripHistory.isEmpty {
                Text("Complete a squeeze test after brushing to save maximum grip strength readings.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 10) {
                    ForEach(recentMaxGripHistory) { reading in
                        MaxGripHistoryRow(reading: reading) {
                            deleteMaxGripReading(reading.id)
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var sendReportButton: some View {
        NavigationLink {
            GripExportPage(
                profile: currentProfile.map { ReportProfile(fullName: $0.fullName, email: $0.email) },
                sessions: gripHistory,
                maxGripReadings: maxGripHistory
            )
        } label: {
            Label("Send Report", systemImage: "square.and.arrow.up")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(gripHistory.isEmpty && maxGripHistory.isEmpty)
    }

    private var accountManagementView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Account")
                .font(.headline)

            Button(role: .destructive) {
                showDeleteAccountConfirmation = true
            } label: {
                Label("Delete Account", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var gripGuide: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Grip range")
                .font(.headline)

            GripRangeRow(state: .weak, range: "<10", detail: "Weak grip. Roughly under 100g of grip force.")
            GripRangeRow(state: .comfortable, range: "10-42", detail: "Comfortable brushing grip. Roughly 100g-250g of grip force.")
            GripRangeRow(state: .excessive, range: ">42", detail: "Excessive grip. Roughly above 250g of grip force.")
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var squeezePromptView: some View {
        ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: squeezePromptPhase.symbolName)
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(squeezePromptPhase.color)
                    .frame(width: 72, height: 72)
                    .background(squeezePromptPhase.color.opacity(0.14), in: Circle())

                Text("Squeeze the handle as hard as you can!")
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)

                Text(squeezePromptPhase.title)
                    .font(.headline)
                    .foregroundStyle(squeezePromptPhase.color)

                Text("\(squeezePromptSecondsRemaining)")
                    .font(.system(size: 56, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(squeezePromptPhase.color)
                    .contentTransition(.numericText())
                    .accessibilityLabel("\(squeezePromptSecondsRemaining) seconds remaining")
            }
            .padding(24)
            .frame(maxWidth: 320)
            .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(radius: 18)
            .padding(24)
        }
    }

    private func recordToothbrushReading() {
        guard bleGripReader.gripStrength != nil else { return }

        let readingDate = Date()

        if !isBrushing {
            resetSession(clearLastScore: false)
            sessionStartedAt = readingDate
            isBrushing = true
            startSessionClock()
        }

        lastReadingAt = readingDate
        recordGripSample()
        scheduleSessionTimeout()
    }

    private func finishSession() {
        guard isBrushing else { return }

        updateElapsedSeconds()
        sessionClockTask?.cancel()
        sessionClockTask = nil
        sessionTimeoutTask?.cancel()
        sessionTimeoutTask = nil
        saveSessionAverage()
        isBrushing = false
        lastSessionScore = goodPercentage
    }

    private func startSessionClock() {
        sessionClockTask?.cancel()
        sessionClockTask = Task { @MainActor in
            while !Task.isCancelled {
                updateElapsedSeconds()

                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
            }
        }
    }

    private func updateElapsedSeconds() {
        guard let sessionStartedAt else {
            elapsedSeconds = 0
            return
        }

        let timerEnd = isBrushing ? Date() : lastReadingAt ?? Date()
        elapsedSeconds = max(0, Int(timerEnd.timeIntervalSince(sessionStartedAt).rounded(.down)))

        if elapsedSeconds >= brushingSessionDurationSeconds && !didStartSqueezePrompt {
            startSqueezePromptCountdown()
        }
    }

    private func scheduleSessionTimeout() {
        sessionTimeoutTask?.cancel()
        sessionTimeoutTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }

            finishSession()
        }
    }

    private func resetSession(clearLastScore: Bool = true) {
        isBrushing = false
        elapsedSeconds = 0
        weakSamples = 0
        comfortableSamples = 0
        excessiveSamples = 0
        sessionAverage = gripStrength
        sessionGripSamples = []
        sessionStartedAt = nil
        lastReadingAt = nil
        didStartSqueezePrompt = false
        showSqueezePrompt = false
        squeezePromptPhase = .getReady
        squeezePromptSecondsRemaining = squeezeGetReadySeconds
        squeezeRawSamples = []
        sessionClockTask?.cancel()
        sessionClockTask = nil
        sessionTimeoutTask?.cancel()
        sessionTimeoutTask = nil
        squeezePromptTask?.cancel()
        squeezePromptTask = nil

        if clearLastScore {
            lastSessionScore = nil
        }
    }

    private func startSqueezePromptCountdown() {
        guard !showSqueezePrompt else { return }

        didStartSqueezePrompt = true
        squeezePromptTask?.cancel()
        squeezePromptTask = Task { @MainActor in
            showSqueezePrompt = true
            squeezePromptPhase = .getReady
            squeezePromptSecondsRemaining = squeezeGetReadySeconds
            squeezeRawSamples = []

            for second in stride(from: squeezeGetReadySeconds, through: 1, by: -1) {
                squeezePromptSecondsRemaining = second

                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
            }

            squeezePromptPhase = .squeezeNow
            squeezePromptSecondsRemaining = squeezeTestSeconds

            for second in stride(from: squeezeTestSeconds, through: 1, by: -1) {
                squeezePromptSecondsRemaining = second

                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
            }

            finishSqueezeTest()
        }
    }

    private func startSqueezeTestFromHardware() {
        guard canStartSqueezeTest else { return }

        if isBrushing {
            finishSession()
        }

        startSqueezePromptCountdown()
    }

    private func recordMaxGripReading() {
        guard let rawValue = bleGripReader.maxGripPeakRawValue else { return }

        if !showSqueezePrompt && squeezePromptTask == nil {
            guard canStartSqueezeTest else { return }
            startImmediateSqueezeCollection()
        }

        squeezeRawSamples.append(rawValue)
    }

    private var canStartSqueezeTest: Bool {
        guard totalSamples > 0, !didStartSqueezePrompt else { return false }

        if elapsedSeconds >= brushingSessionDurationSeconds {
            return true
        }

        guard let sessionStartedAt else { return false }
        return Date().timeIntervalSince(sessionStartedAt) >= Double(brushingSessionDurationSeconds)
    }

    private func startImmediateSqueezeCollection() {
        didStartSqueezePrompt = true
        squeezeRawSamples = []
        squeezePromptTask?.cancel()
        squeezePromptTask = Task { @MainActor in
            showSqueezePrompt = true
            squeezePromptPhase = .squeezeNow
            squeezePromptSecondsRemaining = squeezeTestSeconds

            for second in stride(from: squeezeTestSeconds, through: 1, by: -1) {
                squeezePromptSecondsRemaining = second

                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
            }

            finishSqueezeTest()
        }
    }

    private func finishSqueezeTest() {
        defer {
            showSqueezePrompt = false
            squeezePromptTask = nil
            squeezeRawSamples = []
        }

        guard !squeezeRawSamples.isEmpty else { return }

        let peakRawValue = squeezeRawSamples.max() ?? 0
        let reading = MaxGripStrengthReading(
            measuredAt: Date(),
            rawValue: peakRawValue,
            forceKilograms: rawToKilograms(peakRawValue)
        )
        maxGripHistory.insert(reading, at: 0)
        maxGripHistory = Array(maxGripHistory.prefix(200))
        persistMaxGripHistory()
    }

    private func recordGripSample() {
        let sample = SessionGripSample(timestamp: lastReadingAt ?? Date(), value: gripStrength)
        sessionGripSamples.append(sample)
        sessionAverage = Self.sustainedGripAverage(from: sessionGripSamples, sessionStartedAt: sessionStartedAt)

        switch GripState(strength: gripStrength) {
        case .weak:
            weakSamples += 1
        case .comfortable:
            comfortableSamples += 1
        case .excessive:
            excessiveSamples += 1
        }
    }

    private static func sustainedGripAverage(from samples: [SessionGripSample], sessionStartedAt: Date?) -> Double {
        guard !samples.isEmpty else { return 0 }
        guard samples.count >= 4 else {
            return samples.map(\.value).reduce(0, +) / Double(samples.count)
        }

        let startDate = sessionStartedAt ?? samples[0].timestamp
        let analysisSamples = samples.filter { sample in
            sample.timestamp.timeIntervalSince(startDate) <= 120
        }
        let usableSamples = analysisSamples.isEmpty ? samples : analysisSamples
        let windows = Dictionary(grouping: usableSamples) { sample in
            max(0, Int(sample.timestamp.timeIntervalSince(startDate) / 10))
        }

        let stats = windows.values.compactMap { windowSamples -> GripWindowStat? in
            guard windowSamples.count >= 3 else { return nil }

            let values = windowSamples.map(\.value).sorted()
            let median = Self.median(values)
            let spread = Self.interquartileRange(values)
            return GripWindowStat(median: median, spread: spread, sampleCount: values.count)
        }

        guard !stats.isEmpty else {
            let values = usableSamples.map(\.value).sorted()
            return Self.median(values)
        }

        let sortedByConsistency = stats.sorted {
            if $0.spread == $1.spread {
                return $0.sampleCount > $1.sampleCount
            }

            return $0.spread < $1.spread
        }
        let selectedWindowCount = max(1, Int(ceil(Double(sortedByConsistency.count) * 0.6)))
        let selectedWindows = sortedByConsistency.prefix(selectedWindowCount)
        return selectedWindows.map(\.median).reduce(0, +) / Double(selectedWindows.count)
    }

    private static func median(_ sortedValues: [Double]) -> Double {
        guard !sortedValues.isEmpty else { return 0 }

        let middleIndex = sortedValues.count / 2
        if sortedValues.count.isMultiple(of: 2) {
            return (sortedValues[middleIndex - 1] + sortedValues[middleIndex]) / 2
        }

        return sortedValues[middleIndex]
    }

    private static func interquartileRange(_ sortedValues: [Double]) -> Double {
        guard sortedValues.count >= 4 else { return 0 }

        let lowerHalf = Array(sortedValues.prefix(sortedValues.count / 2))
        let upperHalf = Array(sortedValues.suffix(sortedValues.count / 2))
        return median(upperHalf) - median(lowerHalf)
    }

    private func saveSessionAverage() {
        guard totalSamples > 0 else { return }

        let averageState = GripState(strength: sessionAverage)
        let session = GripSessionAverage(
            startedAt: sessionStartedAt ?? Date(),
            endedAt: Date(),
            averageValue: sessionAverage,
            state: averageState,
            durationSeconds: elapsedSeconds
        )
        gripHistory.insert(session, at: 0)
        gripHistory = Array(gripHistory.prefix(100))
        persistGripHistory()
        evaluateGripTrendAlert(for: session)
    }

    private func evaluateGripTrendAlert(for session: GripSessionAverage) {
        let insight = GripTrendInsight(history: gripHistory)
        guard insight.needsCareAlert, lastWeakTrendAlertSessionID != session.id.uuidString else { return }

        lastWeakTrendAlertSessionID = session.id.uuidString
        gripTrendAlertMessage = insight.careMessage
        showGripTrendAlert = true
        updateCurrentProfile { profile in
            profile.lastWeakTrendAlertSessionID = lastWeakTrendAlertSessionID
        }
    }

    private func loadProfiles() {
        do {
            userProfiles = userProfilesData.isEmpty ? [] : try JSONDecoder().decode([UserProfile].self, from: userProfilesData)
        } catch {
            userProfiles = []
        }

        loadCurrentProfileData()
    }

    private func loadCurrentProfileData() {
        guard let currentProfile else {
            gripHistory = []
            maxGripHistory = []
            lastWeakTrendAlertSessionID = ""
            return
        }

        gripHistory = currentProfile.gripHistory
        maxGripHistory = currentProfile.maxGripHistory
        lastWeakTrendAlertSessionID = currentProfile.lastWeakTrendAlertSessionID
    }

    private func persistGripHistory() {
        updateCurrentProfile { profile in
            profile.gripHistory = gripHistory
            profile.lastWeakTrendAlertSessionID = lastWeakTrendAlertSessionID
        }
    }

    private func persistMaxGripHistory() {
        updateCurrentProfile { profile in
            profile.maxGripHistory = maxGripHistory
        }
    }

    private func updateCurrentProfile(_ update: (inout UserProfile) -> Void) {
        guard let index = userProfiles.firstIndex(where: { $0.id.uuidString == currentProfileID }) else { return }

        update(&userProfiles[index])
        persistUserProfiles()
    }

    private func persistUserProfiles() {
        do {
            userProfilesData = try JSONEncoder().encode(userProfiles)
        } catch {
            userProfilesData = Data()
        }
    }

    private func handleAuthentication() {
        authMessage = ""
        switch authMode {
        case .signIn:
            signIn()
        case .createAccount:
            createAccount()
        }
    }

    private func signIn() {
        let email = normalizedEmail(authEmail)
        guard !email.isEmpty, !authPassword.isEmpty else {
            authMessage = "Enter your email and password."
            return
        }

        guard let profile = userProfiles.first(where: { $0.email == email }) else {
            authMessage = "No account found for this email."
            return
        }

        guard profile.passwordHash == Self.passwordHash(for: authPassword) else {
            authMessage = "Password does not match this account."
            return
        }

        currentProfileID = profile.id.uuidString
        clearAuthenticationFields()
        loadCurrentProfileData()

        if !profile.hasAcceptedPrivacyPolicy {
            showPrivacyPolicy = true
        }
    }

    private func createAccount() {
        let email = normalizedEmail(authEmail)
        let firstName = authFirstName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastName = authLastName.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !firstName.isEmpty, !lastName.isEmpty, !email.isEmpty, !authPassword.isEmpty else {
            authMessage = "Enter your first name, last name, email, and password."
            return
        }

        guard !userProfiles.contains(where: { $0.email == email }) else {
            authMessage = "An account already exists for this email."
            return
        }

        let profile = UserProfile(
            firstName: firstName,
            lastName: lastName,
            email: email,
            passwordHash: Self.passwordHash(for: authPassword),
            hasAcceptedPrivacyPolicy: false
        )
        userProfiles.insert(profile, at: 0)
        persistUserProfiles()
        currentProfileID = profile.id.uuidString
        clearAuthenticationFields()
        loadCurrentProfileData()
        showPrivacyPolicy = true
    }

    private func acceptPrivacyPolicy() {
        updateCurrentProfile { profile in
            profile.hasAcceptedPrivacyPolicy = true
        }
        showPrivacyPolicy = false
    }

    private func signOut() {
        resetSession()
        bleGripReader.disconnect()
        currentProfileID = ""
        gripHistory = []
        maxGripHistory = []
        lastWeakTrendAlertSessionID = ""
    }

    private func deleteCurrentAccount() {
        let deletedProfileID = currentProfileID
        userProfiles.removeAll { $0.id.uuidString == deletedProfileID }
        persistUserProfiles()
        signOut()
    }

    private func clearAuthenticationFields() {
        authEmail = ""
        authFirstName = ""
        authLastName = ""
        authPassword = ""
        isPasswordVisible = false
        authMessage = ""
    }

    private func normalizedEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func passwordHash(for password: String) -> String {
        let digest = SHA256.hash(data: Data(password.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func deleteSession(_ id: UUID) {
        gripHistory.removeAll { $0.id == id }

        if lastWeakTrendAlertSessionID == id.uuidString {
            lastWeakTrendAlertSessionID = ""
        }

        persistGripHistory()
    }

    private func deleteMaxGripReading(_ id: UUID) {
        maxGripHistory.removeAll { $0.id == id }
        persistMaxGripHistory()
    }
}

private struct UserProfile: Identifiable, Codable {
    let id: UUID
    var firstName: String
    var lastName: String
    var email: String
    var passwordHash: String
    var gripHistory: [GripSessionAverage]
    var maxGripHistory: [MaxGripStrengthReading]
    var lastWeakTrendAlertSessionID: String
    var hasAcceptedPrivacyPolicy: Bool

    var fullName: String {
        "\(firstName) \(lastName)"
    }

    init(
        id: UUID = UUID(),
        firstName: String,
        lastName: String,
        email: String,
        passwordHash: String,
        gripHistory: [GripSessionAverage] = [],
        maxGripHistory: [MaxGripStrengthReading] = [],
        lastWeakTrendAlertSessionID: String = "",
        hasAcceptedPrivacyPolicy: Bool = false
    ) {
        self.id = id
        self.firstName = firstName
        self.lastName = lastName
        self.email = email
        self.passwordHash = passwordHash
        self.gripHistory = gripHistory
        self.maxGripHistory = maxGripHistory
        self.lastWeakTrendAlertSessionID = lastWeakTrendAlertSessionID
        self.hasAcceptedPrivacyPolicy = hasAcceptedPrivacyPolicy
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case firstName
        case lastName
        case email
        case passwordHash
        case gripHistory
        case maxGripHistory
        case lastWeakTrendAlertSessionID
        case hasAcceptedPrivacyPolicy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        firstName = try container.decode(String.self, forKey: .firstName)
        lastName = try container.decode(String.self, forKey: .lastName)
        email = try container.decode(String.self, forKey: .email)
        passwordHash = try container.decode(String.self, forKey: .passwordHash)
        gripHistory = try container.decode([GripSessionAverage].self, forKey: .gripHistory)
        maxGripHistory = try container.decode([MaxGripStrengthReading].self, forKey: .maxGripHistory)
        lastWeakTrendAlertSessionID = try container.decode(String.self, forKey: .lastWeakTrendAlertSessionID)
        hasAcceptedPrivacyPolicy = try container.decodeIfPresent(Bool.self, forKey: .hasAcceptedPrivacyPolicy) ?? true
    }
}

private struct ReportProfile {
    let fullName: String
    let email: String
}

private struct PrivacyPolicyView: View {
    let agreeAction: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Privacy Policy", systemImage: "checkmark.shield")
                            .font(.largeTitle.bold())
                            .foregroundStyle(.green)

                        Text("Last updated: August 21, 2026")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Text("GripSense Brush uses your information only to run your profile, show your brushing and squeeze test history, and create reports that you choose to share.")
                            .font(.body)
                    }

                    PrivacyPolicySection(
                        title: "Information We Collect",
                        content: "We store the account details you enter, including first name, last name, email address, and a protected password hash. We also store brushing-session readings, grip force estimates, Weak / Comfortable / Excessive summaries, squeeze test readings, dates, times, trends, and report data generated from those readings."
                    )

                    PrivacyPolicySection(
                        title: "Bluetooth Toothbrush Data",
                        content: "When you connect the toothbrush, the app reads sensor messages from the device so it can display live brushing force, save session history, and save squeeze test results. The app does not use Bluetooth to collect unrelated device information."
                    )

                    PrivacyPolicySection(
                        title: "How We Use Your Data",
                        content: "Your data is used to keep separate profiles on this device, calculate brushing force, classify readings, show trends, generate graphs, and create a report for a doctor or caregiver if you decide to send one. The app does not use your data for advertising, tracking, or data broker activity."
                    )

                    PrivacyPolicySection(
                        title: "Storage and Disclosure",
                        content: "Your profile and grip history are stored locally in the app on this device. GripSense Brush does not sell, rent, or disclose your personal information. Reports are shared only when you tap Send Report and choose where to send them. After you share a report, the selected recipient or service handles that copy outside the app."
                    )

                    PrivacyPolicySection(
                        title: "Health-Related Information",
                        content: "Grip force readings may be sensitive health-related information. They are provided to help you and your doctor review brushing force and maximum grip trends, but they are not a diagnosis, treatment plan, or replacement for professional medical advice."
                    )

                    PrivacyPolicySection(
                        title: "Security and Your Choices",
                        content: "Passwords are stored as hashes instead of plain text. You should still protect access to this device because local app data can be viewed by anyone who can unlock the device and open the app. You can sign out, use separate profiles, delete saved sessions, and control whether to share reports."
                    )

                    PrivacyPolicySection(
                        title: "Contact",
                        content: "For questions about this policy or your data, contact the app developer through the support channel provided with the app."
                    )

                    Text("By tapping I Agree, you confirm that you understand how GripSense Brush stores and uses your information.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Privacy Policy")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Button(action: agreeAction) {
                    Label("I Agree", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(16)
                .background(.background)
            }
        }
    }
}

private struct PrivacyPolicySection: View {
    let title: String
    let content: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)

            Text(content)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private enum AuthenticationMode: String, CaseIterable, Identifiable {
    case signIn
    case createAccount

    var id: String { rawValue }

    var title: String {
        switch self {
        case .signIn:
            "Sign In"
        case .createAccount:
            "Create Account"
        }
    }

    var buttonTitle: String {
        switch self {
        case .signIn:
            "Sign In"
        case .createAccount:
            "Create Account"
        }
    }

    var symbolName: String {
        switch self {
        case .signIn:
            "person.crop.circle"
        case .createAccount:
            "person.badge.plus"
        }
    }
}

private struct SessionGripSample {
    let timestamp: Date
    let value: Double
}

private struct GripWindowStat {
    let median: Double
    let spread: Double
    let sampleCount: Int
}

private struct MaxGripStrengthReading: Identifiable, Codable {
    let id: UUID
    let measuredAt: Date
    let rawValue: Double
    let forceKilograms: Double
    let readingType: String

    init(id: UUID = UUID(), measuredAt: Date, rawValue: Double, forceKilograms: Double) {
        self.id = id
        self.measuredAt = measuredAt
        self.rawValue = rawValue
        self.forceKilograms = forceKilograms
        self.readingType = "max grip strength"
    }
}

private struct GripSessionAverage: Identifiable, Codable {
    let id: UUID
    let startedAt: Date
    let endedAt: Date
    let averageValue: Double
    let state: GripState
    let durationSeconds: Int

    init(id: UUID = UUID(), startedAt: Date, endedAt: Date, averageValue: Double, state: GripState, durationSeconds: Int) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.averageValue = averageValue
        self.state = state
        self.durationSeconds = durationSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case startedAt
        case endedAt
        case averageValue
        case state
        case durationSeconds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        endedAt = try container.decode(Date.self, forKey: .endedAt)
        averageValue = try container.decode(Double.self, forKey: .averageValue)
        state = try container.decode(GripState.self, forKey: .state)
        durationSeconds = try container.decodeIfPresent(Int.self, forKey: .durationSeconds)
            ?? max(0, Int(endedAt.timeIntervalSince(startedAt).rounded(.down)))
    }
}

private struct GripExportPage: View {
    private enum ReportScope {
        case all
        case last14Days
    }

    let profile: ReportProfile?
    let sessions: [GripSessionAverage]
    let maxGripReadings: [MaxGripStrengthReading]
    @State private var reportScope: ReportScope = .all
    @State private var exportURL: URL?
    @State private var exportError: String?

    private var sessionsToExport: [GripSessionAverage] {
        switch reportScope {
        case .all:
            sessions
        case .last14Days:
            sessions.filter { $0.startedAt >= last14DaysStartDate }
        }
    }

    private var maxGripReadingsToExport: [MaxGripStrengthReading] {
        switch reportScope {
        case .all:
            maxGripReadings
        case .last14Days:
            maxGripReadings.filter { $0.measuredAt >= last14DaysStartDate }
        }
    }

    private var hasReportData: Bool {
        !sessionsToExport.isEmpty || !maxGripReadingsToExport.isEmpty
    }

    private var last14DaysStartDate: Date {
        Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    reportScopeButton("Select All", systemImage: "checkmark.circle", scope: .all)
                    reportScopeButton("Last 14 Days", systemImage: "calendar", scope: .last14Days)
                }

                if sessionsToExport.isEmpty {
                    Text("No brushing sessions are available for this selection. Squeeze test data will still be included if available.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 10) {
                        ForEach(sessionsToExport) { session in
                            GripHistoryRow(session: session)
                        }
                    }
                }

                if let exportError {
                    Text(exportError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Send Report")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let exportURL {
                    ShareLink(
                        item: exportURL,
                        subject: Text("GripSense Brush Report"),
                        message: Text("Grip history report from GripSense Brush")
                    ) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .disabled(!hasReportData)
                } else {
                    Button {
                        prepareExport()
                    } label: {
                        Label("Prepare", systemImage: "doc.badge.plus")
                    }
                    .disabled(!hasReportData)
                }
            }
        }
        .onChange(of: reportScope) { _, _ in
            exportURL = nil
            exportError = nil
        }
    }

    private func reportScopeButton(_ title: String, systemImage: String, scope: ReportScope) -> some View {
        Group {
            if reportScope == scope {
                Button {
                    reportScope = scope
                } label: {
                    Label(title, systemImage: systemImage)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    reportScope = scope
                } label: {
                    Label(title, systemImage: systemImage)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func prepareExport() {
        do {
            exportURL = try GripReportExporter.writeReport(for: sessionsToExport, maxGripReadings: maxGripReadingsToExport, profile: profile)
            exportError = nil
        } catch {
            exportURL = nil
            exportError = "Could not prepare report: \(error.localizedDescription)"
        }
    }
}

private enum GripReportExporter {
    private static let graphMonthCount = 6
    private static let predictionMonthCount = 3
    private static let pageBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let pageMargin = 44.0
    private static let rowHeight = 24.0

    static func writeReport(for sessions: [GripSessionAverage], maxGripReadings: [MaxGripStrengthReading], profile: ReportProfile?) throws -> URL {
        let sortedSessions = sessions.sorted { $0.startedAt > $1.startedAt }
        let sortedMaxGripReadings = maxGripReadings.sorted { $0.measuredAt > $1.measuredAt }
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("GripSense-Brush-Report.pdf")
        try renderReport(for: sortedSessions, maxGripReadings: sortedMaxGripReadings, profile: profile, to: fileURL)
        return fileURL
    }

    private static func renderReport(for sessions: [GripSessionAverage], maxGripReadings: [MaxGripStrengthReading], profile: ReportProfile?, to fileURL: URL) throws {
        let renderer = UIGraphicsPDFRenderer(bounds: pageBounds)
        let data = renderer.pdfData { context in
            context.beginPage()

            var y = pageMargin
            y = drawHeader(sessions: sessions, profile: profile, y: y)
            y = drawSummary(sessions: sessions, y: y + 18)
            y = drawGraph(sessions: sessions, y: y + 24)
            y = drawSessionTable(sessions: sessions, context: context, y: y + 28)
            drawMaximumGripSection(readings: maxGripReadings, context: context, y: y + 34)
        }

        try data.write(to: fileURL, options: .atomic)
    }

    private static func monthlyGripPoints(for sessions: [GripSessionAverage]) -> [MonthlyGripPoint] {
        let calendar = Calendar.current
        guard let latestSessionDate = sessions.map(\.startedAt).max(),
              let latestMonth = calendar.dateInterval(of: .month, for: latestSessionDate)?.start,
              let firstMonth = calendar.date(byAdding: .month, value: -(graphMonthCount - 1), to: latestMonth) else {
            return []
        }

        let recentSessions = sessions.filter { $0.startedAt >= firstMonth }
        let sessionsByMonth = Dictionary(grouping: recentSessions) { session in
            calendar.dateInterval(of: .month, for: session.startedAt)?.start ?? session.startedAt
        }

        return sessionsByMonth.keys.sorted().compactMap { month in
            guard let monthSessions = sessionsByMonth[month], !monthSessions.isEmpty else { return nil }

            let averageForce = monthSessions.map { rawToKilograms($0.averageValue) }.reduce(0, +) / Double(monthSessions.count)
            return MonthlyGripPoint(month: month, forceKilograms: averageForce, isPredicted: false)
        }
    }

    private static func weeklyMaximumGripPoints(for readings: [MaxGripStrengthReading]) -> [MonthlyGripPoint] {
        weeklyMaximumGripSummaries(for: readings).reversed().map { summary in
            MonthlyGripPoint(month: summary.weekStart, forceKilograms: summary.averageDailyBestKilograms, isPredicted: false)
        }
    }

    private static func weeklyMaximumGripSummaries(for readings: [MaxGripStrengthReading]) -> [MaximumGripWeeklySummary] {
        let calendar = Calendar.current
        let readingsByDay = Dictionary(grouping: readings) { reading in
            calendar.startOfDay(for: reading.measuredAt)
        }
        let dailyBestReadings = readingsByDay.values.compactMap { dayReadings in
            dayReadings.max { $0.forceKilograms < $1.forceKilograms }
        }
        let readingsByWeek = Dictionary(grouping: dailyBestReadings) { reading in
            calendar.dateInterval(of: .weekOfYear, for: reading.measuredAt)?.start ?? calendar.startOfDay(for: reading.measuredAt)
        }

        return readingsByWeek.keys.sorted(by: >).compactMap { weekStart in
            guard let weekReadings = readingsByWeek[weekStart],
                  let weekEnd = calendar.date(byAdding: .day, value: 6, to: weekStart) else {
                return nil
            }

            let averageDailyBest = weekReadings.map(\.forceKilograms).reduce(0, +) / Double(weekReadings.count)
            let highestReading = weekReadings.map(\.forceKilograms).max() ?? 0
            return MaximumGripWeeklySummary(
                weekStart: weekStart,
                weekEnd: weekEnd,
                averageDailyBestKilograms: averageDailyBest,
                highestReadingKilograms: highestReading
            )
        }
    }

    private static func predictedGripPoints(from actualPoints: [MonthlyGripPoint], count: Int, component: Calendar.Component) -> [MonthlyGripPoint] {
        guard let lastMonth = actualPoints.last?.month else { return [] }

        let slope: Double
        let intercept: Double
        if actualPoints.count > 1 {
            let indexedPoints = actualPoints.enumerated().map { index, point in
                (x: Double(index), y: point.forceKilograms)
            }
            let averageX = indexedPoints.map(\.x).reduce(0, +) / Double(indexedPoints.count)
            let averageY = indexedPoints.map(\.y).reduce(0, +) / Double(indexedPoints.count)
            let numerator = indexedPoints.map { ($0.x - averageX) * ($0.y - averageY) }.reduce(0, +)
            let denominator = indexedPoints.map { pow($0.x - averageX, 2) }.reduce(0, +)

            slope = denominator == 0 ? 0 : numerator / denominator
            intercept = averageY - slope * averageX
        } else {
            slope = 0
            intercept = actualPoints[0].forceKilograms
        }

        return (1...count).compactMap { offset in
            guard let month = Calendar.current.date(byAdding: component, value: offset, to: lastMonth) else {
                return nil
            }

            let x = Double(actualPoints.count - 1 + offset)
            let predictedForce = max(0, intercept + slope * x)
            return MonthlyGripPoint(month: month, forceKilograms: predictedForce, isPredicted: true)
        }
    }

    private static func formattedKilograms(_ value: Double) -> String {
        String(format: "%.2f kg", value)
    }

    @discardableResult
    private static func drawHeader(sessions: [GripSessionAverage], profile: ReportProfile?, y: Double) -> Double {
        let titleAttributes = attributes(font: .boldSystemFont(ofSize: 24), color: .label)
        let bodyAttributes = attributes(font: .systemFont(ofSize: 10), color: .secondaryLabel)
        let noteAttributes = attributes(font: .systemFont(ofSize: 11), color: .label)

        draw("GripSense Brush Report", in: CGRect(x: pageMargin, y: y, width: 360, height: 30), attributes: titleAttributes)
        draw("Generated: \(Date().formatted(date: .abbreviated, time: .shortened))", in: CGRect(x: pageMargin, y: y + 34, width: 250, height: 14), attributes: bodyAttributes)
        draw("Sessions included: \(sessions.count)", in: CGRect(x: pageMargin + 270, y: y + 34, width: 160, height: 14), attributes: bodyAttributes)

        if let profile {
            draw("Name: \(profile.fullName)", in: CGRect(x: pageMargin, y: y + 56, width: 250, height: 14), attributes: attributes(font: .boldSystemFont(ofSize: 11), color: .label))
            draw("Email: \(profile.email)", in: CGRect(x: pageMargin + 270, y: y + 56, width: 250, height: 14), attributes: attributes(font: .systemFont(ofSize: 11), color: .label))
        }

        let note = "This report summarizes sustained brushing averages. Grip Force During Brushing is estimated from FSR sensor readings and is not a clinical maximum-effort dynamometer score."
        draw(note, in: CGRect(x: pageMargin, y: y + 82, width: contentWidth, height: 34), attributes: noteAttributes)

        return y + 120
    }

    @discardableResult
    private static func drawSummary(sessions: [GripSessionAverage], y: Double) -> Double {
        drawSectionTitle("Grip Force During Brushing Summary", y: y)

        guard !sessions.isEmpty else {
            draw("No sessions selected.", in: CGRect(x: pageMargin, y: y + 24, width: contentWidth, height: 16), attributes: attributes(font: .systemFont(ofSize: 11), color: .secondaryLabel))
            return y + 48
        }

        let forceValues = sessions.map { rawToKilograms($0.averageValue) }
        let averageForce = forceValues.reduce(0, +) / Double(forceValues.count)
        let lowestForce = forceValues.min() ?? 0
        let highestForce = forceValues.max() ?? 0
        let cards = [
            ("Average", formattedKilograms(averageForce)),
            ("Lowest session average", formattedKilograms(lowestForce)),
            ("Highest session average", formattedKilograms(highestForce))
        ]
        let cardWidth = (contentWidth - 20) / 3

        for (index, card) in cards.enumerated() {
            let rect = CGRect(x: pageMargin + Double(index) * (cardWidth + 10), y: y + 24, width: cardWidth, height: 58)
            UIColor.secondarySystemGroupedBackground.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: 8).fill()
            draw(card.0, in: rect.insetBy(dx: 12, dy: 10), attributes: attributes(font: .systemFont(ofSize: 9), color: .secondaryLabel))
            draw(card.1, in: CGRect(x: rect.minX + 12, y: rect.minY + 30, width: rect.width - 24, height: 20), attributes: attributes(font: .boldSystemFont(ofSize: 16), color: .label))
        }

        return y + 92
    }

    @discardableResult
    private static func drawGraph(sessions: [GripSessionAverage], y: Double) -> Double {
        drawSectionTitle("Grip Force During Brushing Trend", y: y)
        draw("Actual monthly averages with a 3-month linear projection.", in: CGRect(x: pageMargin, y: y + 20, width: contentWidth, height: 14), attributes: attributes(font: .systemFont(ofSize: 10), color: .secondaryLabel))

        let chartRect = CGRect(x: pageMargin, y: y + 42, width: contentWidth, height: 214)
        UIColor.secondarySystemGroupedBackground.setFill()
        UIBezierPath(roundedRect: chartRect, cornerRadius: 8).fill()

        let actualPoints = monthlyGripPoints(for: sessions)
        guard !actualPoints.isEmpty else {
            draw("No sessions available for the last \(graphMonthCount) months.", in: chartRect.insetBy(dx: 16, dy: 82), attributes: attributes(font: .systemFont(ofSize: 11), color: .secondaryLabel))
            return y + 270
        }

        let predictedPoints = predictedGripPoints(from: actualPoints, count: predictionMonthCount, component: .month)
        let graphPoints = actualPoints + predictedPoints
        let plotRect = chartRect.insetBy(dx: 46, dy: 38)
            .offsetBy(dx: 0, dy: -10)
        let maxForce = max((graphPoints.map(\.forceKilograms).max() ?? 0) * 1.15, 0.01)

        drawAxes(in: plotRect, maxForce: maxForce)
        drawLine(points: actualPoints, allPoints: graphPoints, plotRect: plotRect, maxForce: maxForce, color: .systemGreen, dashed: false)
        if let lastActualPoint = actualPoints.last {
            drawLine(points: [lastActualPoint] + predictedPoints, allPoints: graphPoints, plotRect: plotRect, maxForce: maxForce, color: .systemOrange, dashed: true)
        }
        drawPointLabels(points: graphPoints, plotRect: plotRect, maxForce: maxForce)
        drawLegend(y: chartRect.maxY - 18)

        return y + 270
    }

    @discardableResult
    private static func drawSessionTable(sessions: [GripSessionAverage], context: UIGraphicsPDFRendererContext, y: Double) -> Double {
        var currentY = y
        drawSectionTitle("Session Averages", y: currentY)
        currentY += 26
        drawTableHeader(y: currentY)
        currentY += rowHeight

        for session in sessions {
            if currentY + rowHeight > pageBounds.maxY - pageMargin {
                context.beginPage()
                currentY = pageMargin
                drawSectionTitle("Session Averages Continued", y: currentY)
                currentY += 26
                drawTableHeader(y: currentY)
                currentY += rowHeight
            }

            drawTableRow(session: session, y: currentY)
            currentY += rowHeight
        }

        return currentY
    }

    private static func drawMaximumGripSection(readings: [MaxGripStrengthReading], context: UIGraphicsPDFRendererContext, y: Double) {
        var currentY = y
        if currentY + 330 > pageBounds.maxY - pageMargin {
            context.beginPage()
            currentY = pageMargin
        }

        drawSectionTitle("Maximum Grip Strength", y: currentY)
        draw("Maximal-effort squeeze test results captured after brushing. This metric is separate from Grip Force During Brushing.", in: CGRect(x: pageMargin, y: currentY + 20, width: contentWidth, height: 30), attributes: attributes(font: .systemFont(ofSize: 10), color: .secondaryLabel))
        currentY += 56
        currentY = drawMaximumGripGraph(readings: readings, y: currentY)
        currentY += 22

        if currentY + 90 > pageBounds.maxY - pageMargin {
            context.beginPage()
            currentY = pageMargin
        }

        drawMaximumGripWeeklyTable(readings: readings, context: context, y: currentY)
    }

    @discardableResult
    private static func drawMaximumGripGraph(readings: [MaxGripStrengthReading], y: Double) -> Double {
        draw("Maximum Grip Strength Trend", in: CGRect(x: pageMargin, y: y, width: contentWidth, height: 16), attributes: attributes(font: .boldSystemFont(ofSize: 12), color: .label))
        draw("Weekly daily-best averages with a 3-week linear projection.", in: CGRect(x: pageMargin, y: y + 18, width: contentWidth, height: 14), attributes: attributes(font: .systemFont(ofSize: 10), color: .secondaryLabel))

        let chartRect = CGRect(x: pageMargin, y: y + 40, width: contentWidth, height: 204)
        UIColor.secondarySystemGroupedBackground.setFill()
        UIBezierPath(roundedRect: chartRect, cornerRadius: 8).fill()

        let actualPoints = weeklyMaximumGripPoints(for: readings)
        guard !actualPoints.isEmpty else {
            draw("No maximum grip strength readings available.", in: chartRect.insetBy(dx: 16, dy: 78), attributes: attributes(font: .systemFont(ofSize: 11), color: .secondaryLabel))
            return y + 256
        }

        let predictedPoints = predictedGripPoints(from: actualPoints, count: predictionMonthCount, component: .weekOfYear)
        let graphPoints = actualPoints + predictedPoints
        let plotRect = chartRect.insetBy(dx: 46, dy: 38)
            .offsetBy(dx: 0, dy: -10)
        let maxForce = max((graphPoints.map(\.forceKilograms).max() ?? 0) * 1.15, 0.01)

        drawAxes(in: plotRect, maxForce: maxForce)
        drawLine(points: actualPoints, allPoints: graphPoints, plotRect: plotRect, maxForce: maxForce, color: .systemBlue, dashed: false)
        if let lastActualPoint = actualPoints.last {
            drawLine(points: [lastActualPoint] + predictedPoints, allPoints: graphPoints, plotRect: plotRect, maxForce: maxForce, color: .systemOrange, dashed: true)
        }
        drawPointLabels(points: graphPoints, plotRect: plotRect, maxForce: maxForce)
        drawLegend(y: chartRect.maxY - 18, actualLabel: "Weekly", actualColor: .systemBlue)

        return y + 256
    }

    private static func drawMaximumGripWeeklyTable(readings: [MaxGripStrengthReading], context: UIGraphicsPDFRendererContext, y: Double) {
        var currentY = y
        draw("Weekly Summary", in: CGRect(x: pageMargin, y: currentY, width: contentWidth, height: 16), attributes: attributes(font: .boldSystemFont(ofSize: 12), color: .label))
        currentY += 24
        drawMaximumGripTableHeader(y: currentY)
        currentY += rowHeight

        let summaries = weeklyMaximumGripSummaries(for: readings)
        if summaries.isEmpty {
            draw("No maximum grip strength readings available.", in: CGRect(x: pageMargin + 8, y: currentY + 7, width: contentWidth - 16, height: 14), attributes: tableBodyAttributes)
            return
        }

        for summary in summaries {
            if currentY + rowHeight > pageBounds.maxY - pageMargin {
                context.beginPage()
                currentY = pageMargin
                draw("Maximum Grip Strength Weekly Summary Continued", in: CGRect(x: pageMargin, y: currentY, width: contentWidth, height: 16), attributes: attributes(font: .boldSystemFont(ofSize: 12), color: .label))
                currentY += 24
                drawMaximumGripTableHeader(y: currentY)
                currentY += rowHeight
            }

            drawMaximumGripTableRow(summary: summary, y: currentY)
            currentY += rowHeight
        }
    }

    private static func drawAxes(in rect: CGRect, maxForce: Double) {
        UIColor.systemGray3.setStroke()
        let gridPath = UIBezierPath()
        for index in 0...4 {
            let y = rect.maxY - rect.height * Double(index) / 4
            gridPath.move(to: CGPoint(x: rect.minX, y: y))
            gridPath.addLine(to: CGPoint(x: rect.maxX, y: y))
            let value = maxForce * Double(index) / 4
            draw(formattedKilograms(value), in: CGRect(x: pageMargin + 4, y: y - 7, width: 38, height: 14), attributes: attributes(font: .systemFont(ofSize: 8), color: .secondaryLabel), alignment: .right)
        }
        gridPath.lineWidth = 0.5
        gridPath.stroke()
    }

    private static func drawLine(points: [MonthlyGripPoint], allPoints: [MonthlyGripPoint], plotRect: CGRect, maxForce: Double, color: UIColor, dashed: Bool) {
        guard !points.isEmpty else { return }

        color.setStroke()
        color.setFill()
        let path = UIBezierPath()
        if dashed {
            path.setLineDash([5, 4], count: 2, phase: 0)
        }

        for (index, point) in points.enumerated() {
            let location = chartLocation(for: point, allPoints: allPoints, plotRect: plotRect, maxForce: maxForce)
            if index == 0 {
                path.move(to: location)
            } else {
                path.addLine(to: location)
            }

            UIBezierPath(ovalIn: CGRect(x: location.x - 3, y: location.y - 3, width: 6, height: 6)).fill()
        }

        path.lineWidth = 2.0
        path.stroke()
    }

    private static func drawPointLabels(points: [MonthlyGripPoint], plotRect: CGRect, maxForce: Double) {
        for point in points {
            let location = chartLocation(for: point, allPoints: points, plotRect: plotRect, maxForce: maxForce)
            draw(point.month.formatted(.dateTime.month(.abbreviated)), in: CGRect(x: location.x - 18, y: plotRect.maxY + 4, width: 36, height: 12), attributes: attributes(font: .systemFont(ofSize: 8), color: .secondaryLabel), alignment: .center)
        }
    }

    private static func drawLegend(y: Double) {
        drawLegend(y: y, actualLabel: "Actual", actualColor: .systemGreen)
    }

    private static func drawLegend(y: Double, actualLabel: String, actualColor: UIColor) {
        drawLegendItem(label: actualLabel, color: actualColor, dashed: false, x: pageMargin + 16, y: y)
        drawLegendItem(label: "Predicted", color: .systemOrange, dashed: true, x: pageMargin + 90, y: y)
    }

    private static func drawLegendItem(label: String, color: UIColor, dashed: Bool, x: Double, y: Double) {
        color.setStroke()
        let path = UIBezierPath()
        if dashed {
            path.setLineDash([5, 4], count: 2, phase: 0)
        }
        path.move(to: CGPoint(x: x, y: y + 6))
        path.addLine(to: CGPoint(x: x + 24, y: y + 6))
        path.lineWidth = 2
        path.stroke()
        draw(label, in: CGRect(x: x + 30, y: y, width: 60, height: 12), attributes: attributes(font: .systemFont(ofSize: 9), color: .secondaryLabel))
    }

    private static func drawTableHeader(y: Double) {
        UIColor.systemGray5.setFill()
        UIRectFill(CGRect(x: pageMargin, y: y, width: contentWidth, height: rowHeight))
        draw("Date/Time", in: CGRect(x: pageMargin + 8, y: y + 7, width: 170, height: 12), attributes: tableHeaderAttributes)
        draw("Duration", in: CGRect(x: pageMargin + 188, y: y + 7, width: 70, height: 12), attributes: tableHeaderAttributes)
        draw("Grip Force During Brushing", in: CGRect(x: pageMargin + 270, y: y + 7, width: 150, height: 12), attributes: tableHeaderAttributes)
        draw("Range", in: CGRect(x: pageMargin + 430, y: y + 7, width: 90, height: 12), attributes: tableHeaderAttributes)
    }

    private static func drawTableRow(session: GripSessionAverage, y: Double) {
        UIColor.systemGray6.setStroke()
        UIBezierPath(rect: CGRect(x: pageMargin, y: y, width: contentWidth, height: rowHeight)).stroke()
        draw(session.startedAt.formatted(date: .abbreviated, time: .shortened), in: CGRect(x: pageMargin + 8, y: y + 7, width: 170, height: 12), attributes: tableBodyAttributes)
        draw("\(session.durationSeconds)s", in: CGRect(x: pageMargin + 188, y: y + 7, width: 70, height: 12), attributes: tableBodyAttributes)
        draw(formattedGripForceKilograms(fromRaw: session.averageValue), in: CGRect(x: pageMargin + 270, y: y + 7, width: 150, height: 12), attributes: tableBodyAttributes)
        draw(session.state.title, in: CGRect(x: pageMargin + 430, y: y + 7, width: 90, height: 12), attributes: tableBodyAttributes)
    }

    private static func drawMaximumGripTableHeader(y: Double) {
        UIColor.systemGray5.setFill()
        UIRectFill(CGRect(x: pageMargin, y: y, width: contentWidth, height: rowHeight))
        draw("Week", in: CGRect(x: pageMargin + 8, y: y + 7, width: 190, height: 12), attributes: tableHeaderAttributes)
        draw("Average Daily Best", in: CGRect(x: pageMargin + 220, y: y + 7, width: 140, height: 12), attributes: tableHeaderAttributes)
        draw("Highest Reading", in: CGRect(x: pageMargin + 390, y: y + 7, width: 120, height: 12), attributes: tableHeaderAttributes)
    }

    private static func drawMaximumGripTableRow(summary: MaximumGripWeeklySummary, y: Double) {
        UIColor.systemGray6.setStroke()
        UIBezierPath(rect: CGRect(x: pageMargin, y: y, width: contentWidth, height: rowHeight)).stroke()
        let weekText = "\(summary.weekStart.formatted(.dateTime.month(.abbreviated).day()))-\(summary.weekEnd.formatted(.dateTime.month(.abbreviated).day().year()))"
        draw(weekText, in: CGRect(x: pageMargin + 8, y: y + 7, width: 190, height: 12), attributes: tableBodyAttributes)
        draw(formattedKilograms(summary.averageDailyBestKilograms), in: CGRect(x: pageMargin + 220, y: y + 7, width: 140, height: 12), attributes: tableBodyAttributes)
        draw(formattedKilograms(summary.highestReadingKilograms), in: CGRect(x: pageMargin + 390, y: y + 7, width: 120, height: 12), attributes: tableBodyAttributes)
    }

    private static func chartLocation(for point: MonthlyGripPoint, allPoints: [MonthlyGripPoint], plotRect: CGRect, maxForce: Double) -> CGPoint {
        let pointIndex = allPoints.firstIndex { $0.id == point.id } ?? 0
        let denominator = max(allPoints.count - 1, 1)
        let x = plotRect.minX + plotRect.width * Double(pointIndex) / Double(denominator)
        let y = plotRect.maxY - plotRect.height * min(point.forceKilograms / maxForce, 1)
        return CGPoint(x: x, y: y)
    }

    private static var contentWidth: Double {
        pageBounds.width - pageMargin * 2
    }

    private static var tableHeaderAttributes: [NSAttributedString.Key: Any] {
        attributes(font: .boldSystemFont(ofSize: 9), color: .label)
    }

    private static var tableBodyAttributes: [NSAttributedString.Key: Any] {
        attributes(font: .systemFont(ofSize: 9), color: .label)
    }

    private static func drawSectionTitle(_ title: String, y: Double) {
        draw(title, in: CGRect(x: pageMargin, y: y, width: contentWidth, height: 18), attributes: attributes(font: .boldSystemFont(ofSize: 14), color: .label))
    }

    private static func draw(_ text: String, in rect: CGRect, attributes: [NSAttributedString.Key: Any], alignment: NSTextAlignment = .left) {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = alignment
        paragraphStyle.lineBreakMode = .byWordWrapping

        var drawingAttributes = attributes
        drawingAttributes[.paragraphStyle] = paragraphStyle
        text.draw(in: rect, withAttributes: drawingAttributes)
    }

    private static func attributes(font: UIFont, color: UIColor) -> [NSAttributedString.Key: Any] {
        [
            .font: font,
            .foregroundColor: color
        ]
    }
}

private struct MonthlyGripPoint {
    var id: String {
        "\(month.timeIntervalSince1970)-\(isPredicted)"
    }

    let month: Date
    let forceKilograms: Double
    let isPredicted: Bool
}

private struct MaximumGripWeeklySummary {
    let weekStart: Date
    let weekEnd: Date
    let averageDailyBestKilograms: Double
    let highestReadingKilograms: Double
}

private enum GripBLEMessage {
    case brushing(Double)
    case squeezeTestStarted
    case maximumGrip(Double)
}

@Observable
private final class BLEGripReader: NSObject {
    var gripStrength: Double?
    var maxGripPeakRawValue: Double?
    var latestReadingID = UUID()
    var latestSqueezeTestID = UUID()
    var latestMaxGripReadingID = UUID()
    var connectionState: BLEConnectionState = .idle
    var statusMessage = "Connect to SmartToothbrush to read grip strength."

    @ObservationIgnored private let toothbrushName = "SmartToothbrush"
    @ObservationIgnored private let serviceUUID = CBUUID(string: "180A")
    @ObservationIgnored private let dataUUID = CBUUID(string: "2A57")
    @ObservationIgnored private var centralManager: CBCentralManager?
    @ObservationIgnored private var connectedPeripheral: CBPeripheral?
    @ObservationIgnored private var gripCharacteristic: CBCharacteristic?
    @ObservationIgnored private var scanAttemptID = UUID()

    var canScan: Bool {
        connectionState != .scanning && connectionState != .connected
    }

    var canDisconnect: Bool {
        connectedPeripheral != nil
    }

    func startScanning() {
        if centralManager == nil {
            centralManager = CBCentralManager(delegate: self, queue: nil)
            connectionState = .scanning
            statusMessage = "Starting Bluetooth..."
            return
        }

        guard centralManager?.state == .poweredOn else {
            connectionState = .bluetoothUnavailable
            statusMessage = "Bluetooth is not available yet. Turn on Bluetooth and try again."
            return
        }

        connectionState = .scanning
        statusMessage = "Scanning for SmartToothbrush..."
        let currentScanID = UUID()
        scanAttemptID = currentScanID
        centralManager?.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])

        Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                return
            }

            guard scanAttemptID == currentScanID, connectionState == .scanning else { return }
            centralManager?.stopScan()
            connectionState = .idle
            statusMessage = "No SmartToothbrush found. Make sure it is powered on, nearby, and advertising over BLE."
        }
    }

    func disconnect() {
        if let connectedPeripheral {
            centralManager?.cancelPeripheralConnection(connectedPeripheral)
        }

        centralManager?.stopScan()
        connectedPeripheral = nil
        gripCharacteristic = nil
        gripStrength = nil
        maxGripPeakRawValue = nil
        connectionState = .idle
        statusMessage = "Disconnected. Scan again when the toothbrush is powered on."
    }

    private func handleGripData(_ data: Data) {
        let message = Self.parseGripMessage(from: data)
        switch message {
        case .brushing(let parsedValue):
            gripStrength = max(parsedValue, 0)
            latestReadingID = UUID()
            statusMessage = "Receiving grip data from \(connectedPeripheral?.name ?? toothbrushName)."
        case .squeezeTestStarted:
            latestSqueezeTestID = UUID()
            statusMessage = "Squeeze test starting on \(connectedPeripheral?.name ?? toothbrushName)."
        case .maximumGrip(let parsedValue):
            maxGripPeakRawValue = max(parsedValue, 0)
            latestMaxGripReadingID = UUID()
            statusMessage = "Received maximum grip strength from \(connectedPeripheral?.name ?? toothbrushName)."
        case nil:
            return
        }
    }

    private static func parseGripMessage(from data: Data) -> GripBLEMessage? {
        if let text = String(data: data, encoding: .utf8) {
            let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if isSqueezeTestStartMessage(trimmedText) {
                return .squeezeTestStarted
            }

            if let maxGripValue = parseMaximumGripStrength(from: trimmedText) {
                return .maximumGrip(maxGripValue)
            }

            let labeledValues = numbersAfterSensorSeparators(in: trimmedText)
            if labeledValues.count >= 4 {
                let sensorValues = labeledValues.suffix(4)
                return .brushing(sensorValues.reduce(0, +) / Double(sensorValues.count))
            }

            let values = trimmedText
                .split(whereSeparator: { !$0.isNumber && $0 != "." })
                .compactMap { Double($0) }

            guard values.count >= 4 else {
                guard let value = values.last else { return nil }
                return .brushing(value)
            }

            let sensorValues = values.suffix(4)
            return .brushing(sensorValues.reduce(0, +) / Double(sensorValues.count))
        }

        if data.count >= 8, data.count.isMultiple(of: 2) {
            let values = stride(from: 0, to: data.count, by: 2).map { index in
                UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
            }
            let sensorValues = values.suffix(4)
            return .brushing(Double(sensorValues.reduce(0, +)) / Double(sensorValues.count))
        }

        return nil
    }

    private static func isSqueezeTestStartMessage(_ text: String) -> Bool {
        let lowercasedText = text.lowercased()
        let hasSqueezeMarker = lowercasedText.contains("squeeze") || lowercasedText.contains("griptest") || lowercasedText.contains("grip_test")
        let hasNumericValue = text
            .split(whereSeparator: { !$0.isNumber && $0 != "." })
            .contains { Double($0) != nil }
        let hasStartMarker = lowercasedText.contains("start")
            || lowercasedText.contains("ready")
            || lowercasedText.contains("begin")
            || lowercasedText.contains("window")
            || lowercasedText.contains("test")
        return hasSqueezeMarker && (hasStartMarker || !hasNumericValue)
    }

    private static func parseMaximumGripStrength(from text: String) -> Double? {
        let lowercasedText = text.lowercased()
        let messageMarkers = ["max", "maximum", "squeeze", "peak"]
        guard messageMarkers.contains(where: { lowercasedText.contains($0) }) else {
            return nil
        }

        return text
            .split(whereSeparator: { !$0.isNumber && $0 != "." })
            .compactMap { Double($0) }
            .last
    }

    private static func numbersAfterSensorSeparators(in text: String) -> [Double] {
        let pattern = "[:=]\\s*([0-9]+(?:\\.[0-9]+)?)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let valueRange = Range(match.range(at: 1), in: text) else { return nil }
            return Double(text[valueRange])
        }
    }
}

extension BLEGripReader: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            startScanning()
        case .poweredOff:
            connectionState = .bluetoothUnavailable
            statusMessage = "Bluetooth is turned off. Turn it on to connect the toothbrush."
        case .unauthorized:
            connectionState = .bluetoothUnavailable
            statusMessage = "Bluetooth permission is required to read grip strength."
        case .unsupported:
            connectionState = .bluetoothUnavailable
            statusMessage = "This device does not support Bluetooth Low Energy."
        default:
            connectionState = .bluetoothUnavailable
            statusMessage = "Bluetooth is not ready yet."
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = advertisedName ?? peripheral.name ?? ""
        guard name.localizedCaseInsensitiveContains(toothbrushName) else {
            return
        }

        scanAttemptID = UUID()
        connectedPeripheral = peripheral
        connectionState = .connecting
        statusMessage = "Connecting to \(name)..."
        central.stopScan()
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectionState = .discovering
        statusMessage = "Connected. Looking for grip data characteristic..."
        peripheral.delegate = self
        peripheral.discoverServices([serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        connectedPeripheral = nil
        connectionState = .idle
        statusMessage = "Could not connect. \(error?.localizedDescription ?? "Try scanning again.")"
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        connectedPeripheral = nil
        gripCharacteristic = nil
        gripStrength = nil
        maxGripPeakRawValue = nil
        connectionState = .idle
        statusMessage = "Toothbrush disconnected. Scan again to reconnect."
    }
}

extension BLEGripReader: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            connectionState = .idle
            statusMessage = "Could not read Arduino services. \(error.localizedDescription)"
            return
        }

        peripheral.services?.forEach { service in
            peripheral.discoverCharacteristics([dataUUID], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            statusMessage = "Could not read a BLE characteristic. \(error.localizedDescription)"
            return
        }

        guard gripCharacteristic == nil else { return }

        guard let gripDataCharacteristic = service.characteristics?.first(where: { $0.uuid == dataUUID }) else {
            return
        }

        gripCharacteristic = gripDataCharacteristic
        connectionState = .connected
        statusMessage = "Connected to \(peripheral.name ?? toothbrushName). Waiting for grip values..."

        if gripDataCharacteristic.properties.contains(.notify) {
            peripheral.setNotifyValue(true, for: gripDataCharacteristic)
        }

        if gripDataCharacteristic.properties.contains(.read) {
            peripheral.readValue(for: gripDataCharacteristic)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            statusMessage = "Could not read grip data. \(error.localizedDescription)"
            return
        }

        guard characteristic.uuid == gripCharacteristic?.uuid, let data = characteristic.value else {
            return
        }

        handleGripData(data)
    }
}

private enum BLEConnectionState: Equatable {
    case idle
    case scanning
    case connecting
    case discovering
    case connected
    case bluetoothUnavailable

    var title: String {
        switch self {
        case .idle:
            "SmartToothbrush"
        case .scanning:
            "Scanning"
        case .connecting:
            "Connecting"
        case .discovering:
            "Finding Data"
        case .connected:
            "Connected"
        case .bluetoothUnavailable:
            "Bluetooth Unavailable"
        }
    }

    var symbolName: String {
        switch self {
        case .idle:
            "dot.radiowaves.left.and.right"
        case .scanning:
            "antenna.radiowaves.left.and.right"
        case .connecting, .discovering:
            "arrow.triangle.2.circlepath"
        case .connected:
            "checkmark.circle.fill"
        case .bluetoothUnavailable:
            "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .idle:
            .secondary
        case .scanning, .connecting, .discovering:
            .blue
        case .connected:
            .green
        case .bluetoothUnavailable:
            .red
        }
    }
}

private enum GripState: String {
    case weak
    case comfortable
    case excessive

    init(strength: Double) {
        if strength < weakGripRawThreshold {
            self = .weak
        } else if strength <= excessiveGripRawThreshold {
            self = .comfortable
        } else {
            self = .excessive
        }
    }

    var title: String {
        switch self {
        case .weak:
            "Weak"
        case .comfortable:
            "Comfortable"
        case .excessive:
            "Excessive"
        }
    }

    var message: String {
        switch self {
        case .weak:
            "Grip is below the comfortable range. Hold the brush a little more firmly."
        case .comfortable:
            "Grip is in the comfortable brushing range. Keep this steady pressure."
        case .excessive:
            "Grip is above the comfortable range. Loosen your hand to avoid strain."
        }
    }

    var symbolName: String {
        switch self {
        case .weak:
            "hand.raised"
        case .comfortable:
            "checkmark.circle.fill"
        case .excessive:
            "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .weak:
            .orange
        case .comfortable:
            .green
        case .excessive:
            .red
        }
    }
}

private enum SqueezePromptPhase {
    case getReady
    case squeezeNow

    var title: String {
        switch self {
        case .getReady:
            "Get ready"
        case .squeezeNow:
            "Squeeze now"
        }
    }

    var symbolName: String {
        switch self {
        case .getReady:
            "timer"
        case .squeezeNow:
            "hand.raised.fill"
        }
    }

    var color: Color {
        switch self {
        case .getReady:
            .orange
        case .squeezeNow:
            .red
        }
    }
}

extension GripState: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)

        switch rawValue {
        case Self.weak.rawValue, "notHolding":
            self = .weak
        case Self.comfortable.rawValue:
            self = .comfortable
        case Self.excessive.rawValue, "tight":
            self = .excessive
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown grip state: \(rawValue)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

private struct GripTrendInsight {
    private static let minimumValidDuration = 20
    private static let baselineSessionCount = 7
    private static let recentSessionCount = 5

    let title: String
    let message: String
    let comparisonText: String?
    let symbolName: String
    let color: Color
    let needsCareAlert: Bool
    let careMessage: String

    init(history: [GripSessionAverage]) {
        let validSessions = history.filter { $0.durationSeconds >= Self.minimumValidDuration }
        let oldestFirst = validSessions.reversed()
        let baselineSessions = Array(oldestFirst.prefix(Self.baselineSessionCount))
        let recentSessions = Array(validSessions.prefix(Self.recentSessionCount))

        guard baselineSessions.count == Self.baselineSessionCount else {
            title = "Building Baseline"
            message = "Complete \(Self.baselineSessionCount - baselineSessions.count) more valid sessions to learn your normal brushing grip. Sessions under \(Self.minimumValidDuration) seconds are ignored."
            comparisonText = "Valid sessions: \(baselineSessions.count)/\(Self.baselineSessionCount)"
            symbolName = "chart.line.uptrend.xyaxis"
            color = .blue
            needsCareAlert = false
            careMessage = ""
            return
        }

        guard recentSessions.count == Self.recentSessionCount else {
            title = "Watching Trend"
            message = "Baseline is ready. Complete \(Self.recentSessionCount - recentSessions.count) more valid sessions to compare your recent grip pattern."
            comparisonText = nil
            symbolName = "chart.line.uptrend.xyaxis"
            color = .blue
            needsCareAlert = false
            careMessage = ""
            return
        }

        let baselineAverage = Self.averageValue(for: baselineSessions)
        let recentAverage = Self.averageValue(for: recentSessions)
        let baselineDistance = Self.distanceFromComfortableRange(baselineAverage)
        let recentDistance = Self.distanceFromComfortableRange(recentAverage)
        let weakRecentCount = recentSessions.filter { $0.averageValue < weakGripRawThreshold }.count
        let excessiveRecentCount = recentSessions.filter { $0.averageValue > excessiveGripRawThreshold }.count
        let percentDrop = baselineAverage == 0 ? 0 : ((baselineAverage - recentAverage) / baselineAverage) * 100
        comparisonText = "Recent avg \(Int(recentAverage.rounded())) vs baseline \(Int(baselineAverage.rounded()))"

        if excessiveRecentCount >= 3 && recentAverage > excessiveGripRawThreshold {
            title = "Grip Excessive"
            message = "At least 3 recent valid sessions were above the comfortable range. Try relaxing your hand."
            symbolName = "exclamationmark.triangle.fill"
            color = .red
            needsCareAlert = true
            careMessage = "Your toothbrush grip has been excessive. This can mean you may be over-gripping, bracing your hand, or using extra force because of discomfort or reduced control. Over time, excessive grip may contribute to hand, wrist, or forearm strain. Try relaxing your hand during brushing, and consider talking with a doctor or therapist if excessive gripping keeps happening or comes with pain, stiffness, numbness, or tingling."
        } else if weakRecentCount >= 3 && percentDrop >= 20 && recentAverage < weakGripRawThreshold {
            title = "Grip Getting Weaker"
            message = "Recent valid sessions are at least 20% below your baseline and often below the comfortable range."
            symbolName = "exclamationmark.triangle.fill"
            color = .orange
            needsCareAlert = true
            careMessage = "Your recent average grip strength is lower than your earlier sessions. This app cannot diagnose a condition, but worsening grip can be related to fatigue, pain, nerve compression such as carpal tunnel, injury, arthritis, or other medical issues. Consider talking with a doctor, especially if weakness is sudden, keeps worsening, or comes with pain, numbness, or tingling."
        } else if recentDistance + 25 < baselineDistance {
            title = "Grip Improving"
            message = "Recent valid sessions moved closer to the comfortable brushing range."
            symbolName = "arrow.up.right.circle.fill"
            color = .green
            needsCareAlert = false
            careMessage = ""
        } else {
            title = "Grip Stable"
            message = "Recent valid sessions are close to your baseline and target range."
            symbolName = "checkmark.circle.fill"
            color = .green
            needsCareAlert = false
            careMessage = ""
        }
    }

    private static func averageValue(for sessions: [GripSessionAverage]) -> Double {
        sessions.map(\.averageValue).reduce(0, +) / Double(sessions.count)
    }

    private static func distanceFromComfortableRange(_ value: Double) -> Double {
        if value < weakGripRawThreshold {
            return weakGripRawThreshold - value
        }

        if value > excessiveGripRawThreshold {
            return value - excessiveGripRawThreshold
        }

        return 0
    }
}

private struct MaxGripTrendInsight {
    private static let baselineReadingCount = 7
    private static let recentReadingCount = 5

    let title: String
    let message: String
    let comparisonText: String?
    let symbolName: String
    let color: Color

    init(readings: [MaxGripStrengthReading]) {
        let sortedReadings = readings.sorted { $0.measuredAt < $1.measuredAt }
        let baselineReadings = Array(sortedReadings.prefix(Self.baselineReadingCount))
        let recentReadings = Array(sortedReadings.suffix(Self.recentReadingCount))

        guard baselineReadings.count == Self.baselineReadingCount else {
            title = "Building Baseline"
            message = "Complete \(Self.baselineReadingCount - baselineReadings.count) more squeeze tests to learn your usual maximum grip strength."
            comparisonText = "Squeeze tests: \(baselineReadings.count)/\(Self.baselineReadingCount)"
            symbolName = "chart.line.uptrend.xyaxis"
            color = .blue
            return
        }

        guard recentReadings.count == Self.recentReadingCount else {
            title = "Watching Trend"
            message = "Baseline is ready. Complete \(Self.recentReadingCount - recentReadings.count) more squeeze tests to compare recent maximum grip strength."
            comparisonText = nil
            symbolName = "chart.line.uptrend.xyaxis"
            color = .blue
            return
        }

        let baselineAverage = Self.averageForce(for: baselineReadings)
        let recentAverage = Self.averageForce(for: recentReadings)
        let percentChange = baselineAverage == 0 ? 0 : ((recentAverage - baselineAverage) / baselineAverage) * 100
        comparisonText = "Recent avg \(Self.formattedGripKilograms(recentAverage)) vs baseline \(Self.formattedGripKilograms(baselineAverage))"

        if percentChange >= 10 {
            title = "Squeeze Improving"
            message = "Recent maximum grip strength is trending higher than your baseline."
            symbolName = "arrow.up.right.circle.fill"
            color = .green
        } else if percentChange <= -10 {
            title = "Squeeze Decreasing"
            message = "Recent maximum grip strength is trending lower than your baseline."
            symbolName = "arrow.down.right.circle.fill"
            color = .orange
        } else {
            title = "Squeeze Stable"
            message = "Recent maximum grip strength is close to your baseline."
            symbolName = "checkmark.circle.fill"
            color = .green
        }
    }

    private static func averageForce(for readings: [MaxGripStrengthReading]) -> Double {
        readings.map(\.forceKilograms).reduce(0, +) / Double(readings.count)
    }

    private static func formattedGripKilograms(_ value: Double) -> String {
        String(format: "%.2f kg", value)
    }
}

private struct GripHistoryPage: View {
    let sessions: [GripSessionAverage]
    let deleteSession: (UUID) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                if sessions.isEmpty {
                    Text("Older sessions will appear here after the latest 14.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20)
                } else {
                    ForEach(sessions) { session in
                        GripHistoryRow(session: session) {
                            deleteSession(session.id)
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Grip History")
    }
}

private struct GripHistoryRow: View {
    let session: GripSessionAverage
    let deleteSession: (() -> Void)?

    init(session: GripSessionAverage, deleteSession: (() -> Void)? = nil) {
        self.session = session
        self.deleteSession = deleteSession
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: session.state.symbolName)
                .font(.headline)
                .foregroundStyle(session.state.color)
                .frame(width: 30, height: 30)
                .background(session.state.color.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 3) {
                Text(session.state.title)
                    .font(.subheadline.weight(.semibold))
                Text(session.startedAt, format: .dateTime.month().day().year().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Off at \(session.endedAt.formatted(date: .omitted, time: .shortened)) · \(session.durationSeconds)s")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text("\(Int(session.averageValue.rounded()))")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(session.state.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("avg")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let deleteSession {
                Button(role: .destructive) {
                    deleteSession()
                } label: {
                    Image(systemName: "trash")
                        .accessibilityLabel("Delete session")
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct MaxGripHistoryRow: View {
    let reading: MaxGripStrengthReading
    let deleteReading: (() -> Void)?

    init(reading: MaxGripStrengthReading, deleteReading: (() -> Void)? = nil) {
        self.reading = reading
        self.deleteReading = deleteReading
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "hand.raised.fill")
                .font(.headline)
                .foregroundStyle(.blue)
                .frame(width: 30, height: 30)
                .background(Color.blue.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 3) {
                Text("Maximum Grip Strength")
                    .font(.subheadline.weight(.semibold))
                Text(reading.measuredAt, format: .dateTime.month().day().year().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Squeeze test")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(String(format: "%.2f", reading.forceKilograms))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.blue)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("kg")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let deleteReading {
                Button(role: .destructive) {
                    deleteReading()
                } label: {
                    Image(systemName: "trash")
                        .accessibilityLabel("Delete squeeze test")
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct MetricTile: View {
    let title: String
    let value: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.bold())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct GripRangeRow: View {
    let state: GripState
    let range: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: state.symbolName)
                .font(.title3)
                .foregroundStyle(state.color)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(state.title)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(range)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(state.color)
                }

                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

#Preview {
    ContentView()
}
