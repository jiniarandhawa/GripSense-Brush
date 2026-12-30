// Smart Toothbrush Timer + Sensor Logger + BLE
// Arduino Nano 33 BLE Sense Rev2
// External LED on D6, buzzer on D9, button on D2
// FSR sensors on A0, A1, A2, A4

#include <ArduinoBLE.h>

const int BUTTON_PIN = 2;
const int LED_PIN = 6;
const int BUZZER_PIN = 9;

const int S0 = A0;
const int S1 = A1;
const int S2 = A2;
const int S3 = A4;

const unsigned long TOTAL_TIME = 120000;
const unsigned long PHASE_TIME = 30000;
const unsigned long LOG_INTERVAL = 200;

const unsigned long SQUEEZE_TEST_TIME = 7000;   // 7 seconds (2s ready + 5s squeeze)
const unsigned long SQUEEZE_LOG_INTERVAL = 50;  // faster sampling to catch the true peak

bool running = false;
bool brushOnPhase = true;
bool squeezeTestActive = false;

unsigned long startTime = 0;
unsigned long lastPhaseSwitch = 0;
unsigned long lastLog = 0;
unsigned long squeezeTestStart = 0;
unsigned long lastSqueezeLog = 0;

int peakS0 = 0;
int peakS1 = 0;
int peakS2 = 0;
int peakS3 = 0;

int lastReading = HIGH;
int buttonState = HIGH;
unsigned long lastDebounceTime = 0;
const unsigned long debounceDelay = 50;

// BLE setup
BLEService toothbrushService("180A");

BLEStringCharacteristic sensorDataChar(
  "2A57",
  BLERead | BLENotify,
  100
);

void setup() {
  Serial.begin(9600);

  pinMode(BUTTON_PIN, INPUT_PULLUP);
  pinMode(LED_PIN, OUTPUT);
  pinMode(BUZZER_PIN, OUTPUT);

  digitalWrite(LED_PIN, LOW);
  noTone(BUZZER_PIN);
  digitalWrite(BUZZER_PIN, LOW);

  if (!BLE.begin()) {
    Serial.println("Starting BLE failed!");
    while (1);
  }

  BLE.setLocalName("SmartToothbrush");
  BLE.setDeviceName("SmartToothbrush");

  toothbrushService.addCharacteristic(sensorDataChar);
  BLE.addService(toothbrushService);

  sensorDataChar.writeValue("Ready");

  BLE.advertise();

  Serial.println("Ready. Press button to start.");
  Serial.println("BLE active. Search for: SmartToothbrush");
}

void loop() {
  BLE.poll();

  checkButton();

  if (running) {
    if (squeezeTestActive) {
      runSqueezeTest();
    } else {
      runTimer();
      logSensors();
    }
  }
}

void checkButton() {
  int reading = digitalRead(BUTTON_PIN);

  if (reading != lastReading) {
    lastDebounceTime = millis();
  }

  if ((millis() - lastDebounceTime) > debounceDelay) {
    if (reading != buttonState) {
      buttonState = reading;

      if (buttonState == LOW) {
        toggleSystem();
      }
    }
  }

  lastReading = reading;
}

void toggleSystem() {
  if (!running) {
    running = true;
    brushOnPhase = true;
    squeezeTestActive = false;

    startTime = millis();
    lastPhaseSwitch = millis();
    lastLog = millis();

    digitalWrite(LED_PIN, HIGH);
    beep(150);

    Serial.println("Timer started");
    sensorDataChar.writeValue("Timer started");
  } else {
    stopSystem();
    Serial.println("Timer stopped manually");
    sensorDataChar.writeValue("Timer stopped manually");
  }
}

void runTimer() {
  unsigned long elapsed = millis() - startTime;

  if (elapsed >= TOTAL_TIME) {
    startSqueezeTest();
    return;
  }

  if (millis() - lastPhaseSwitch >= PHASE_TIME) {
    brushOnPhase = !brushOnPhase;
    lastPhaseSwitch = millis();

    beep(120);
    Serial.println("Switch brushing area");
    sensorDataChar.writeValue("Switch brushing area");
  }
}

void startSqueezeTest() {
  Serial.println("Brushing complete. Squeeze test starting.");
  sensorDataChar.writeValue("Squeeze test started");

  beep(150);
  delay(150);
  beep(150);
  delay(150);
  beep(150);

  peakS0 = 0;
  peakS1 = 0;
  peakS2 = 0;
  peakS3 = 0;

  squeezeTestActive = true;
  squeezeTestStart = millis();
  lastSqueezeLog = millis();
}

void runSqueezeTest() {
  unsigned long squeezeElapsed = millis() - squeezeTestStart;

  if (squeezeElapsed >= SQUEEZE_TEST_TIME) {
    finishSqueezeTest();
    return;
  }

  if (millis() - lastSqueezeLog >= SQUEEZE_LOG_INTERVAL) {
    lastSqueezeLog = millis();
    logSqueezeSensors(squeezeElapsed);
  }
}

void logSqueezeSensors(unsigned long elapsed) {
  int s0 = analogRead(S0);
  int s1 = analogRead(S1);
  int s2 = analogRead(S2);
  int s3 = analogRead(S3);

  if (s0 > peakS0) peakS0 = s0;
  if (s1 > peakS1) peakS1 = s1;
  if (s2 > peakS2) peakS2 = s2;
  if (s3 > peakS3) peakS3 = s3;

  String data = "SqueezeLog,Time:" + String(elapsed / 1000.0, 2) +
                "s,S0:" + String(s0) +
                ",S1:" + String(s1) +
                ",S2:" + String(s2) +
                ",S3:" + String(s3);

  Serial.println(data);
  sensorDataChar.writeValue(data);
}

void finishSqueezeTest() {
  squeezeTestActive = false;

  String result = "SqueezeResult,PeakS0:" + String(peakS0) +
                   ",PeakS1:" + String(peakS1) +
                   ",PeakS2:" + String(peakS2) +
                   ",PeakS3:" + String(peakS3);

  Serial.println(result);
  sensorDataChar.writeValue(result);

  stopSystem();
}

void stopSystem() {
  running = false;
  digitalWrite(LED_PIN, LOW);

  beep(200);
  delay(150);
  beep(200);
  delay(150);
  beep(200);

  noTone(BUZZER_PIN);
  digitalWrite(BUZZER_PIN, LOW);
}

void logSensors() {
  if (millis() - lastLog >= LOG_INTERVAL) {
    lastLog = millis();

    int s0 = analogRead(S0);
    int s1 = analogRead(S1);
    int s2 = analogRead(S2);
    int s3 = analogRead(S3);

    unsigned long elapsedSeconds = (millis() - startTime) / 1000;

    String phaseText;

    if (brushOnPhase) {
      phaseText = "ON";
    } else {
      phaseText = "SWITCH";
    }

    String data = "Time:" + String(elapsedSeconds) +
                  "s,Phase:" + phaseText +
                  ",S0:" + String(s0) +
                  ",S1:" + String(s1) +
                  ",S2:" + String(s2) +
                  ",S3:" + String(s3);

    Serial.println(data);
    sensorDataChar.writeValue(data);
  }
}

void beep(int durationMs) {
  pinMode(BUZZER_PIN, OUTPUT);
  tone(BUZZER_PIN, 2500);
  delay(durationMs);
  noTone(BUZZER_PIN);
  digitalWrite(BUZZER_PIN, LOW);
}
