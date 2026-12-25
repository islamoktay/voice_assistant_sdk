Pod::Spec.new do |s|
  s.name             = 'voice_assistant_native'
  s.version          = '0.1.0'
  s.summary          = 'Stock llama.cpp Dart FFI build configuration for voice_assistant_native.'
  s.description      = <<-DESC
Provides the runtime sysconf(_SC_PAGESIZE) check helper and build configuration
for linking stock upstream llama.cpp on iOS without bundling model weights or
precompiled binaries in git.
  DESC
  s.homepage         = 'https://github.com/ahmetoktay/voice_assistant_sdk'
  s.license          = { :file => '../../../LICENSE' }
  s.author           = { 'voice_assistant_sdk' => 'maintainers@example.com' }

  s.source           = { :path => '.' }
  s.source_files     = '../src/page_size_check.c'
  s.public_header_files = []
  s.platform         = :ios, '15.0'

  # Optional stock llama.cpp xcframework/source path can be supplied by the host
  # app via VOICE_ASSISTANT_LLAMA_CPP_DIR at pod install time. Zero custom
  # asset-loader forks are used; weights load from filesystem paths (Option B).
  llama_dir = ENV['VOICE_ASSISTANT_LLAMA_CPP_DIR']
  if llama_dir && File.directory?(llama_dir)
    xcframework_path = File.join(llama_dir, 'build-apple', 'llama.xcframework')
    if File.directory?(xcframework_path)
      s.vendored_frameworks = xcframework_path
    end
  end

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'GCC_C_LANGUAGE_STANDARD' => 'c11',
    'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) GGML_USE_ACCELERATE=1',
  }

  s.frameworks = 'Accelerate', 'Metal', 'Foundation'
end
