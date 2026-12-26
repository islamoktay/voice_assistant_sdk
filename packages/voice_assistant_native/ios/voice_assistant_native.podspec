Pod::Spec.new do |s|
  s.name             = 'voice_assistant_native'
  s.version          = '0.1.0'
  s.summary          = 'Stock llama.cpp Dart FFI build configuration for voice_assistant_native.'
  s.description      = <<-DESC
Provides the runtime sysconf(_SC_PAGESIZE) check helper and build configuration
for linking stock upstream llama.cpp on iOS without bundling model weights or
precompiled binaries in git.
  DESC
  s.homepage         = 'https://github.com/islamoktay/voice_assistant_sdk'
  s.license          = { :type => 'Apache-2.0', :text => 'Apache License 2.0' }
  s.author           = { 'voice_assistant_sdk' => 'maintainers@example.com' }

  s.source           = { :path => '.' }
  # Mirrored from ../src/page_size_check.c (enforced byte-identical by
  # scripts/verify_workspace.sh) because CocoaPods rejects parent-directory
  # traversal ('../') in s.source_files.
  s.source_files     = 'Classes/page_size_check.c'
  s.public_header_files = []
  s.platform         = :ios, '15.0'
  s.resource_bundles = {
    'voice_assistant_native_privacy' => ['Resources/PrivacyInfo.xcprivacy'],
  }

  # Auto-discover prebuilt dynamic xcframeworks dropped into ios/Frameworks/
  # (gitignored) by scripts/build_native_libs.sh --platform ios for zero-MDM
  # self-contained builds. CocoaPods rejects absolute/external paths outside
  # the pod root, so all vendored frameworks must live under Frameworks/.
  vendored = []

  local_frameworks_dir = File.join(__dir__, 'Frameworks')
  %w[llama.xcframework whisper.xcframework].each do |fw_name|
    local_fw = File.join(local_frameworks_dir, fw_name)
    vendored << File.join('Frameworks', fw_name) if File.directory?(local_fw)
  end

  s.vendored_frameworks = vendored unless vendored.empty?

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'GCC_C_LANGUAGE_STANDARD' => 'c11',
    'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) GGML_USE_ACCELERATE=1',
  }

  s.frameworks = 'Accelerate', 'Metal', 'Foundation'
end
