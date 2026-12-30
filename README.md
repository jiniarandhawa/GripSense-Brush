# GripSense Brush

An assistive toothbrush prototype that collects grip-pressure readings during brushing and a separate squeeze test. The accompanying iOS app records trends and generates a report that the user can choose to share.

## Project overview

The hardware uses four force-sensitive resistors (FSRs) integrated into a 3D-printed handle. An Arduino Nano 33 BLE Sense Rev2 samples the sensors and sends messages over Bluetooth Low Energy (BLE). The app displays readings, saves session history and summarizes changes over time.

| Component | Implementation |
| --- | --- |
| Firmware | Arduino C++ and ArduinoBLE |
| Sensors | Four FSR inputs (A0, A1, A2, A4) |
| Controls | Button (D2), LED (D6), buzzer (D9) |
| App | SwiftUI, CoreBluetooth, Observation, UIKit and CryptoKit |
| Data | Local profiles, brushing history, squeeze-test history, report export |

## Source files

- [Primary toothbrush firmware](firmware/finalcodefortb/finalcodefortb.ino) — two-minute brushing timer, periodic sensor reads, BLE messages and a seven-second squeeze-test window.
- [Earlier BLE firmware](firmware/earlier-versions/brushwithbluetooth/brushwithbluetooth.ino) — brushing timer and sensor logging before the squeeze-test feature was added.
- [Main iOS source](ios/GripSense%20Brush/ContentView.swift) — UI, BLE reader, sustained-grip calculation, profile management, trend analysis and PDF report generation.
- [App entry point](ios/GripSense%20Brush/GripSense_BrushApp.swift) and [Xcode project](ios/GripSense%20Brush.xcodeproj/project.pbxproj).

## How the software works

1. The firmware reads four analog sensor channels and transmits values over BLE under the name `SmartToothbrush`.
2. The app parses the sensor messages and displays the mean of four labeled values for brushing.
3. Brushing analysis groups samples into ten-second windows. It calculates window medians and interquartile ranges, then averages medians from the most consistent 60% of eligible windows.
4. The firmware includes a seven-second squeeze-test period and tracks peaks on each sensor. The app separately handles squeeze-related messages and stores maximum-grip estimates.
5. Session and squeeze-test summaries are stored locally; reports include historical trends and experimental extrapolations.

The source uses a fitted log-based conversion to estimate force from raw sensor readings. These estimates, categories and trend extrapolations are experimental; they are not clinically validated diagnostic measurements.

## Opening the source

- Arduino: open `firmware/finalcodefortb/finalcodefortb.ino` in Arduino IDE, select the Nano 33 BLE Sense Rev2 board and install ArduinoBLE. Earlier sketches are kept in separate folders and are not compiled together.
- iOS: open `ios/GripSense Brush.xcodeproj` in Xcode with an SDK supporting the original iOS 26.5 deployment target. The project uses a generic bundle identifier; select your own development team for device signing. A physical Bluetooth-capable iPhone is needed for a hardware demonstration.

## Portfolio copy and limitations

This is a prepared copy of the supplied source for code review. The Arduino sketches and app entry point are unchanged. To protect private information, the legacy preconfigured account and its migration routine were removed from the main Swift file. Fresh users can use the app's ordinary account creation flow. Account-specific Xcode settings and local IDE files were omitted. The missing custom Info.plist reference was removed because the project already enables generated Info.plist settings, including its Bluetooth usage description. No participant records are included.

The supplied hardware and iOS code were inspected but not compiled or run in the preparation environment. The compatibility of this exact firmware/app pair, including handling of squeeze-result messages, should be confirmed on the actual prototype. The prototype is not a substitute for clinical evaluation. Local profile authentication and storage are prototype implementations, not an audited security system.

## Demonstration

Working demonstration videos and build documentation are intended to accompany the MIT Maker Portfolio submission separately.

No open-source license file has been added.
