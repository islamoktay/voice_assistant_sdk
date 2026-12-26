import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

class _FakeSttEngine implements SttEngine {
  _FakeSttEngine(this.responses);

  final List<String> responses;
  int transcribeCalls = 0;
  int disposeCalls = 0;
  String? lastForcedLanguage;

  @override
  Future<void> load(
    String modelPath, {
    VoiceRuntimeConfig config = VoiceRuntimeConfig.defaults,
  }) async {}

  @override
  Future<SttTranscription> transcribe(
    Int16List pcm, {
    int sampleRateHz = 16000,
    String? forcedLanguage,
  }) async {
    lastForcedLanguage = forcedLanguage;
    final idx = transcribeCalls < responses.length
        ? transcribeCalls
        : responses.length - 1;
    transcribeCalls++;
    return SttTranscription(
      text: responses.isEmpty ? '' : responses[idx],
      language: forcedLanguage ?? 'en',
      averageConfidence: 0.95,
      duration: const Duration(milliseconds: 50),
    );
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
  }
}

class _FakeLlmEngine implements LlmEngine {
  _FakeLlmEngine({required this.output});

  final String output;
  bool _loaded = false;
  int preWarmCalls = 0;
  int generateCalls = 0;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load(ModelBundlePaths paths, VoiceRuntimeConfig config) async {
    _loaded = true;
  }

  @override
  Future<void> preWarm() async {
    preWarmCalls++;
  }

  @override
  Future<LlmGenerationResult> generate(LlmGenerationRequest request) async {
    generateCalls++;
    return LlmGenerationResult(
      text: output,
      duration: const Duration(milliseconds: 10),
      tokensGenerated: 12,
    );
  }

  @override
  Future<void> unload() async {
    _loaded = false;
  }

  @override
  Future<void> dispose() async {
    _loaded = false;
  }
}

Int16List _toneFrame({int length = 8000, int amplitude = 4000}) {
  final out = Int16List(length);
  for (var i = 0; i < length; i++) {
    out[i] = i.isEven ? amplitude : -amplitude;
  }
  return out;
}

Int16List _silenceFrame({int length = 8000}) => Int16List(length);

void main() {
  group('SttWakeWordEngine', () {
    test('skips STT completely on silent frames', () async {
      final stt = _FakeSttEngine(<String>['hey assistant']);
      final engine = SttWakeWordEngine(sttEngine: stt);
      await engine.load(WakeWordConfig(wakePhrases: <String>['hey assistant']));

      final result = await engine.processFrame(_silenceFrame());
      expect(result, isNull);
      expect(stt.transcribeCalls, equals(0));
    });

    test(
        'detects exact wake phrase, extracts trailing transcript, and enforces cooldown',
        () async {
      var now = DateTime.utc(2026, 12, 26, 10, 0, 0);
      final stt = _FakeSttEngine(<String>[
        'Hey Assistant, add two coffees for seat 14A',
        'Hey Assistant, open inventory',
      ]);
      final engine = SttWakeWordEngine(
        sttEngine: stt,
        checkInterval: const Duration(milliseconds: 500),
        clock: () => now,
      );
      await engine.load(
        WakeWordConfig(
          wakePhrases: <String>['hey assistant'],
          cooldown: const Duration(seconds: 3),
        ),
      );

      final first = await engine.processFrame(_toneFrame(length: 8000));
      expect(first, isNotNull);
      expect(first!.wakePhrase, equals('hey assistant'));
      expect(first.confidence, equals(1.0));
      expect(
        first.trailingTranscript,
        equals('add two coffees for seat 14A'),
      );

      // Within cooldown: ignored without calling STT.
      now = now.add(const Duration(seconds: 1));
      final blocked = await engine.processFrame(_toneFrame(length: 8000));
      expect(blocked, isNull);
      expect(stt.transcribeCalls, equals(1));

      // After cooldown: detects again.
      now = now.add(const Duration(seconds: 3));
      final second = await engine.processFrame(_toneFrame(length: 8000));
      expect(second, isNotNull);
      expect(second!.trailingTranscript, equals('open inventory'));

      // Disposing wake detector does not dispose borrowed STT engine.
      await engine.dispose();
      expect(stt.disposeCalls, equals(0));
    });

    test('supports fuzzy typo tolerance controlled by sensitivity', () async {
      final stt = _FakeSttEngine(<String>['Hey Asistant']);
      final loose = SttWakeWordEngine(sttEngine: stt);
      await loose.load(
        WakeWordConfig(
          wakePhrases: <String>['hey assistant'],
          sensitivity: 0.75,
        ),
      );

      final match = await loose.processFrame(_toneFrame(length: 8000));
      expect(match, isNotNull);
      expect(match!.confidence, greaterThanOrEqualTo(0.775));

      final strictStt = _FakeSttEngine(<String>['Hey Asistant']);
      final strict = SttWakeWordEngine(sttEngine: strictStt);
      await strict.load(
        WakeWordConfig(
          wakePhrases: <String>['hey assistant'],
          sensitivity: 0.1,
        ),
      );
      expect(await strict.processFrame(_toneFrame(length: 8000)), isNull);
    });

    test('matches Turkish Unicode wake phrases', () async {
      final stt = _FakeSttEngine(<String>['Hey İstanbul, stok ekranını aç']);
      final engine = SttWakeWordEngine(
        sttEngine: stt,
        forcedLanguage: 'tr',
      );
      await engine.load(
        WakeWordConfig(wakePhrases: <String>['hey istanbul']),
      );

      final match = await engine.processFrame(_toneFrame(length: 8000));
      expect(match, isNotNull);
      expect(match!.trailingTranscript, equals('stok ekranını aç'));
      expect(stt.lastForcedLanguage, equals('tr'));
    });
  });

  group('VoiceAssistantSdk.processTranscript & preWarmLlm', () {
    late ActionRegistry registry;

    setUp(() {
      registry = InMemoryActionRegistry()
        ..registerGlobalActions(const <ActionSchema>[
          ActionSchema(
            name: 'navigate',
            description: 'Navigate to screen.',
            parametersSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'target': <String, Object?>{'type': 'string'},
              },
              'required': <String>['target'],
            },
            fastPathPatterns: <String>[r'^open (?<target>[a-z_]+)$'],
          ),
        ])
        ..registerScreenActions(
          'inventory',
          const <ActionSchema>[
            ActionSchema(
              name: 'add_item',
              description: 'Add stock item.',
              parametersSchema: <String, Object?>{
                'type': 'object',
                'properties': <String, Object?>{
                  'item_name': <String, Object?>{'type': 'string'},
                  'quantity': <String, Object?>{
                    'type': 'integer',
                    'minimum': 1
                  },
                },
                'required': <String>['item_name', 'quantity'],
              },
              entityFields: <String>['item_name'],
            ),
          ],
        );
    });

    test('routes Tier-1 fast path with zero LLM calls', () async {
      final llm = _FakeLlmEngine(output: '{}');
      final sdk = VoiceAssistantSdk(
        modelProvider: const FileSystemModelProvider(
          paths: ModelBundlePaths(sttModelPath: '/s', llmModelPath: '/l'),
        ),
        actionRegistry: registry,
        llmEngine: llm,
        validateModelFiles: false,
      );
      await sdk.initialize();
      sdk.setActiveContext(const ScreenContext(screenId: 'inventory'));

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);

      await sdk.processTranscript('open inventory');
      await Future<void>.delayed(Duration.zero);

      expect(llm.generateCalls, equals(0));
      final draft = events.whereType<VoiceActionDraft>().single;
      expect(draft.tool, equals('navigate'));
      expect(draft.args['target'], equals('inventory'));

      await sub.cancel();
      await sdk.dispose();
    });

    test('runs Tier-2 LLM, entity resolution, and host validator', () async {
      final llm = _FakeLlmEngine(
        output: jsonEncode(<String, Object?>{
          'tool': 'add_item',
          'args': <String, Object?>{'item_name': 'water', 'quantity': 25},
        }),
      );
      final resolver = FuzzyCatalogEntityResolver(
        entries: const <CatalogEntry>[
          CatalogEntry(
            id: 'SKU_WATER',
            displayLabel: 'Water',
            field: 'item_name',
            aliases: <String>['water', 'su'],
          ),
        ],
      );
      final sdk = VoiceAssistantSdk(
        modelProvider: const FileSystemModelProvider(
          paths: ModelBundlePaths(sttModelPath: '/s', llmModelPath: '/l'),
        ),
        actionRegistry: registry,
        entityResolver: resolver,
        llmEngine: llm,
        validateModelFiles: false,
        actionValidator: ({
          required String tool,
          required Map<String, Object?> args,
          required String rawTranscript,
          ScreenContext? context,
        }) =>
            const ActionValidationResult.allow(
          warnings: <String>['High quantity'],
        ),
      );
      await sdk.initialize();
      sdk.setActiveContext(const ScreenContext(screenId: 'inventory'));

      // preWarmLlm is safe before and after load.
      await sdk.preWarmLlm();
      expect(llm.preWarmCalls, equals(0));

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);

      await sdk.processTranscript('add 25 waters');
      await Future<void>.delayed(Duration.zero);

      expect(llm.generateCalls, equals(1));
      final draft = events.whereType<VoiceActionDraft>().single;
      expect(draft.args['item_name'], equals('SKU_WATER'));
      expect(draft.args['quantity'], equals(25));
      expect(draft.warnings, equals(<String>['High quantity']));

      await sdk.preWarmLlm();
      expect(llm.preWarmCalls, equals(1));

      await sub.cancel();
      await sdk.dispose();
    });

    test('rejects empty transcript and respects kill switch', () async {
      final sdk = VoiceAssistantSdk(
        modelProvider: const FileSystemModelProvider(
          paths: ModelBundlePaths(sttModelPath: '/s', llmModelPath: '/l'),
        ),
        actionRegistry: registry,
        validateModelFiles: false,
      );
      await sdk.initialize();

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);

      await sdk.processTranscript('   ');
      await Future<void>.delayed(Duration.zero);
      expect(events.whereType<VoiceRejected>().last.reason,
          VoiceRejectionReason.unrecognized);

      sdk.setKillSwitch(true);
      await sdk.processTranscript('open inventory');
      await Future<void>.delayed(Duration.zero);
      expect(events.whereType<VoiceRejected>().last.reason,
          VoiceRejectionReason.outOfDomain);

      await sub.cancel();
      await sdk.dispose();
    });
  });
}
