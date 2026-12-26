Pod::Spec.new do |s|
  s.name             = 'voice_assistant_sqlcipher'
  s.version          = '0.1.0'
  s.summary          = 'Optional SQLCipher adapter plugin for voice_assistant_flutter.'
  s.description      = <<-DESC
Implements EncryptedTelemetryDatabase using SQLCipher on iOS.
  DESC
  s.homepage         = 'https://github.com/islamoktay/voice_assistant_sdk'
  s.license          = { :type => 'Apache-2.0', :text => 'Apache License 2.0' }
  s.author           = { 'voice_assistant_sdk' => 'maintainers@example.com' }

  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.dependency 'SQLCipher', '~> 4.6'
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.0'
  s.resource_bundles = {
    'voice_assistant_sqlcipher_privacy' => ['Resources/PrivacyInfo.xcprivacy'],
  }

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) SQLITE_HAS_CODEC=1',
    'OTHER_CFLAGS' => '$(inherited) -DSQLITE_HAS_CODEC',
    'OTHER_SWIFT_FLAGS' => '$(inherited) -DSQLITE_HAS_CODEC',
  }
end
