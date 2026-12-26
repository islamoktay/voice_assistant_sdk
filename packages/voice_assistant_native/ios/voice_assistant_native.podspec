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
  s.license          = { :file => '../../../LICENSE' }
  s.author           = { 'voice_assistant_sdk' => 'maintainers@example.com' }

  s.source           = { :path => '.' }
  s.source_files     = '../src/page_size_check.c'
  s.public_header_files = []
  s.platform         = :ios, '15.0'

  # Auto-discover prebuilt xcframeworks dropped into ios/Frameworks/ (gitignored)
  # by scripts/build_native_libs.sh for zero-MDM self-contained builds, or
  # supplied via VOICE_ASSISTANT_LLAMA_CPP_DIR / VOICE_ASSISTANT_WHISPER_CPP_DIR.
  # Zero custom asset-loader forks are used; weights load from filesystem paths.
  # NOTE: To prevent duplicate ggml_* symbol collisions when both llama and
  # whisper are linked into a single iOS binary, build them as dynamic
  # frameworks or isolate whisper's embedded ggml symbols via
  # scripts/build_native_libs.sh --platform ios.
  vendored = []

  local_frameworks_dir = File.join(__dir__, 'Frameworks')
  %w[llama.xcframework whisper.xcframework].each do |fw_name|
    local_fw = File.join(local_frameworks_dir, fw_name)
    vendored << File.join('Frameworks', fw_name) if File.directory?(local_fw)
  end

  llama_dir = ENV['VOICE_ASSISTANT_LLAMA_CPP_DIR']
  if llama_dir && File.directory?(llama_dir)
    llama_xcframework = File.join(llama_dir, 'build-apple', 'llama.xcframework')
    vendored << llama_xcframework if File.directory?(llama_xcframework)
  end

  whisper_dir = ENV['VOICE_ASSISTANT_WHISPER_CPP_DIR']
  if whisper_dir && File.directory?(whisper_dir)
    whisper_xcframework = File.join(whisper_dir, 'build-apple', 'whisper.xcframework')
    vendored << whisper_xcframework if File.directory?(whisper_xcframework)
  end

  vendored.uniq!
  s.vendored_frameworks = vendored unless vendored.empty?

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'GCC_C_LANGUAGE_STANDARD' => 'c11',
    'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) GGML_USE_ACCELERATE=1',
  }

  s.frameworks = 'Accelerate', 'Metal', 'Foundation'
end
