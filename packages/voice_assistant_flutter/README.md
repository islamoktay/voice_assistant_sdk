# voice_assistant_flutter

Optional Flutter UI, controller, and platform plugin companion package for
[`voice_assistant_core`](../voice_assistant_core).

## Included Components

- **Controller & PTT UI:** `VoiceAssistantController` (with `WidgetsBindingObserver`
  memory-pressure & background-abort forwarding), accessible `PushToTalkButton`,
  and localized `VoiceAssistantStrings` (`.english()`, `.turkish()`, `copyWith`).
- **HITL Widgets:** `GlanceAndTapDraftSheet`, `LowConfidenceQuickPickChips`,
  and `VoiceRejectedRetryBar`.
- **Audio Capture & Hardware Triggers:** `PlatformAudioInputAdapter`,
  `MethodChannelAudioInputBackend` (Android `AudioRecord` / iOS `AVAudioEngine`),
  `PttHardwareTrigger`, `WakeWordTrigger`, and `MethodChannelWakeWordAudioSource`.
- **Embedded Model Provisioning:** `AssetBundleModelProvider` + native 1 MiB
  streaming `MethodChannelAssetExtractor`.
- **Encrypted Telemetry Store:** `SqlCipherTelemetryStore` + hardware-backed
  `PlatformTelemetryKeyProvider` (Android Keystore / iOS Keychain).

## Platform Setup

### Android

The plugin declares `android.permission.MODIFY_AUDIO_SETTINGS` automatically.
In your host app's `android/app/src/main/AndroidManifest.xml`, add:

```xml
<uses-permission android:name="android.permission.RECORD_AUDIO" />
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
```

To support rugged-device hardware PTT keys (e.g., Samsung Galaxy Tab Active5
Active Key or Bluetooth headset hook), forward `dispatchKeyEvent` in
`MainActivity.kt`:

```kotlin
override fun dispatchKeyEvent(event: KeyEvent): Boolean {
  if (VoiceAssistantFlutterPlugin.dispatchKeyEvent(event)) return true
  return super.dispatchKeyEvent(event)
}
```

### iOS

In your host app's `ios/Runner/Info.plist`, add:

```xml
<key>NSMicrophoneUsageDescription</key>
<string>Microphone access is used for offline voice commands.</string>
```

Set `platform :ios, '15.0'` in `ios/Podfile`.
