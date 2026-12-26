Pod::Spec.new do |s|
  s.name             = 'voice_assistant_flutter'
  s.version          = '0.1.0'
  s.summary          = 'Flutter platform plugin for voice_assistant_flutter.'
  s.description      = <<-DESC
Provides AVAudioEngine 16 kHz PCM capture, AVAudioSession routing and
interruptions, hardware headset PTT events, streaming asset extraction, and
iOS Keychain-backed telemetry encryption keys.
  DESC
  s.homepage         = 'https://github.com/islamoktay/voice_assistant_sdk'
  s.license          = { :type => 'Apache-2.0', :text => 'Apache License 2.0' }
  s.author           = { 'voice_assistant_sdk' => 'maintainers@example.com' }

  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.0'
  s.frameworks       = 'AVFoundation', 'MediaPlayer', 'Security', 'CryptoKit'
  s.resource_bundles = {
    'voice_assistant_flutter_privacy' => ['Resources/PrivacyInfo.xcprivacy'],
  }

  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
