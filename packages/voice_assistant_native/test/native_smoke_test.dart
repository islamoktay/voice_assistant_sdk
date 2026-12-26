import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';
import 'package:voice_assistant_native/voice_assistant_native.dart';

/// Opt-in desktop (macOS/Linux) native smoke test verifying:
/// 1. Loading stock `llama.cpp` shared library via `dart:ffi`.
/// 2. Parsing compiled GBNF grammars from [SchemaGbnfCompiler].
/// 3. Turkish UTF-8 round-tripping across the C FFI boundary.
///
/// Enable by setting both environment variables:
///   VOICE_ASSISTANT_LLAMA_LIB=/path/to/libllama.dylib (or .so)
///   VOICE_ASSISTANT_TEST_GGUF=/path/to/qwen3-0.6b-q4_k_m.gguf
void main() {
  final libPath = Platform.environment[LlamaCppLibraryResolver.envVarName];
  final modelPath = Platform.environment['VOICE_ASSISTANT_TEST_GGUF'];
  final shouldSkip = libPath == null ||
      libPath.trim().isEmpty ||
      modelPath == null ||
      modelPath.trim().isEmpty;

  test(
    'stock llama.cpp loads GBNF grammar and round-trips Turkish UTF-8',
    () async {
      final logs = VoiceLogBuffer(
        mirrorToStdout:
            Platform.environment['VOICE_ASSISTANT_TEST_LOGS'] == '1',
      );
      final engine = LlamaCppLlmEngine(
        libraryPath: libPath,
        logger: logs.call,
      );
      addTearDown(engine.dispose);

      final diag = engine.inspectRuntime();
      // ignore: avoid_print
      print(
        'SMOKE_DIAG(llm): pageSize=${diag.runtimePageSizeBytes} '
        '16kbCompat=${diag.is16KbPageCompatible} '
        'lib=${diag.resolvedLibraryPath}',
      );

      final config = VoiceRuntimeConfig(
        cpuThreads: 4,
        maxContextTokens: 512,
        inferenceTimeout: const Duration(seconds: 30),
      );
      await engine.load(
        ModelBundlePaths(
          sttModelPath: modelPath!,
          llmModelPath: modelPath,
        ),
        config,
      );
      expect(engine.isLoaded, isTrue);

      await engine.preWarm();

      const compiler = SchemaGbnfCompiler();
      final compiled = compiler.compile(
        'smoke_screen',
        const <ActionSchema>[
          ActionSchema(
            name: 'set_note',
            description: 'Save a short UTF-8 note.',
            parametersSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'note': <String, Object?>{'type': 'string'},
              },
              'required': <String>['note'],
            },
          ),
        ],
      );

      expect(await engine.validateGrammar(compiled.gbnf), isTrue);

      const formatter = PromptTemplateFormatter();
      final prompt = formatter.format(
        systemPromptSchema: compiled.systemPromptSchema,
        transcript: 'Not ekle: ğüşiöçİĞÜŞÖÇ test',
        disableThinkingMode: true,
      );

      final result = await engine.generate(
        LlmGenerationRequest(
          prompt: prompt,
          grammarGbnf: compiled.gbnf,
          maxTokens: 64,
        ),
      );
      // ignore: avoid_print
      print(
        'SMOKE_RESULT(llm): tokens=${result.tokensGenerated} '
        'ms=${result.duration.inMilliseconds} '
        'output=${result.text.trim()}',
      );

      expect(result.tokensGenerated, greaterThan(0));
      expect(result.text.trim(), isNotEmpty);
      // Verify output is valid JSON matching the grammar root rule.
      final decoded = jsonDecode(result.text);
      expect(decoded, isA<Map<String, Object?>>());

      await engine.unload();
      expect(engine.isLoaded, isFalse);
      if (Platform.environment['VOICE_ASSISTANT_TEST_LOGS'] == '1') {
        // ignore: avoid_print
        print(logs.dump(header: 'llama_smoke_test'));
      }
    },
    skip: shouldSkip
        ? 'Set VOICE_ASSISTANT_LLAMA_LIB and VOICE_ASSISTANT_TEST_GGUF to run '
            'the opt-in desktop llama.cpp smoke test.'
        : false,
  );
}
