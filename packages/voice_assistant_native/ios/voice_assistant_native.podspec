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

  # Optional stock llama.cpp and whisper.cpp xcframeworks can be supplied by
  # the host app via VOICE_ASSISTANT_LLAMA_CPP_DIR and
  # VOICE_ASSISTANT_WHISPER_CPP_DIR at pod install time. Zero custom
  # asset-loader forks are used; weights load from filesystem paths (Option B).
  vendored = []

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

  s.vendored_frameworks = vendored unless vendored.empty?

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'GCC_C_LANGUAGE_STANDARD' => 'c11',
    'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) GGML_USE_ACCELERATE=1',
  }

  s.frameworks = 'Accelerate', 'Metal', 'Foundation'
end
