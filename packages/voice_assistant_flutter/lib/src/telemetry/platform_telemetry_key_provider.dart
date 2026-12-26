import 'package:flutter/services.dart';

import '../audio/method_channel_audio_backend.dart';
import 'sqlcipher_telemetry_store.dart';

/// Concrete [TelemetryKeyProvider] backed by hardware-protected OS storage:
/// - **Android:** Android Keystore AES-GCM key wrapping a persisted CSPRNG
///   256-bit passphrase in app-private storage.
/// - **iOS:** Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
class PlatformTelemetryKeyProvider implements TelemetryKeyProvider {
  /// Creates a [PlatformTelemetryKeyProvider].
  PlatformTelemetryKeyProvider({
    this.keyAlias = defaultKeyAlias,
    MethodChannel? methodChannel,
  })  : assert(keyAlias != '', 'keyAlias must not be empty'),
        _methodChannel = methodChannel ??
            const MethodChannel(
              MethodChannelAudioInputBackend.defaultMethodChannelName,
            );

  /// Default Keystore / Keychain key alias.
  static const String defaultKeyAlias = 'voice_assistant_telemetry_key_v1';

  /// Alias identifying the stored encryption key.
  final String keyAlias;

  final MethodChannel _methodChannel;

  @override
  Future<String> getOrCreateKey() async {
    final key = await _methodChannel.invokeMethod<String>(
      'getOrCreateTelemetryKey',
      <String, Object?>{'alias': keyAlias},
    );
    if (key == null || key.trim().isEmpty) {
      throw StateError(
        'PlatformTelemetryKeyProvider returned an empty key for "$keyAlias".',
      );
    }
    return key;
  }
}
