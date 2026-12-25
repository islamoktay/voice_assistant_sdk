import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voice_assistant_core/voice_assistant_core.dart';

ActionRegistry _createTestActionRegistry() => InMemoryActionRegistry()
  ..registerGlobalActions(const <ActionSchema>[
    ActionSchema(
      name: 'open_item',
      description: 'Opens an item by id.',
      parametersSchema: <String, Object?>{
        'type': 'object',
        'required': <String>['item_id'],
        'properties': <String, Object?>{
          'item_id': <String, Object?>{'type': 'string'},
        },
        'additionalProperties': false,
      },
    ),
  ]);

class _FakeAudioAdapter implements AudioInputAdapter {
  int startCalls = 0;
  final StreamController<AudioCaptureEvent> _controller =
      StreamController<AudioCaptureEvent>.broadcast();

  @override
  Stream<AudioCaptureEvent> get captureEvents => _controller.stream;

  @override
  Future<void> startCapture() async {
    startCalls++;
  }

  @override
  Future<Int16List> stopCapture() async => Int16List(8000);

  @override
  Future<void> abortCapture() async {}

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}

class _FakeSttEngine implements SttEngine {
  int transcribeCalls = 0;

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
    transcribeCalls++;
    return const SttTranscription(
      text: 'open item alpha',
      duration: Duration(milliseconds: 20),
    );
  }

  @override
  Future<void> dispose() async {}
}

class _FileReadingLlmEngine implements LlmEngine {
  bool _loaded = false;
  int loadCalls = 0;
  int unloadCalls = 0;
  String? lastLoadedContent;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load(ModelBundlePaths paths, VoiceRuntimeConfig config) async {
    loadCalls++;
    final content = await File(paths.llmModelPath).readAsString();
    if (content.contains('CORRUPT')) {
      throw const FormatException('Simulated corrupt GGUF header');
    }
    lastLoadedContent = content;
    _loaded = true;
  }

  @override
  Future<void> preWarm() async {}

  @override
  Future<LlmGenerationResult> generate(LlmGenerationRequest request) async {
    return const LlmGenerationResult(
      text: '{"tool":"open_item","args":{"item_id":"alpha"}}',
      duration: Duration(milliseconds: 10),
      tokensGenerated: 8,
    );
  }

  @override
  Future<void> unload() async {
    unloadCalls++;
    _loaded = false;
  }

  @override
  Future<void> dispose() async {
    _loaded = false;
  }
}

void main() {
  group('Sha256 (FIPS 180-4 test vectors)', () {
    test('matches standard NIST SHA-256 vectors', () {
      expect(
        Sha256.digestString(''),
        equals(
          'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
        ),
      );
      expect(
        Sha256.digestString('abc'),
        equals(
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
        ),
      );
      expect(
        Sha256.digestString(
          'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq',
        ),
        equals(
          '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
        ),
      );
      expect(
        Sha256.digestString(
          'abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmno'
          'ijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu',
        ),
        equals(
          'cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1',
        ),
      );
    });

    test('matches 1,000,000 "a" vector across incremental chunks', () {
      final hasher = Sha256();
      final chunk = Uint8List.fromList(List<int>.filled(1000, 0x61)); // 'a'
      for (var i = 0; i < 1000; i++) {
        hasher.add(chunk);
      }
      expect(
        hasher.close(),
        equals(
          'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0',
        ),
      );
    });

    test('handles odd chunk boundaries and matches digestFile', () async {
      final payload =
          'Offline voice assistant model integrity check — türkçe ğşıİöüç!';
      final tempDir = await Directory.systemTemp.createTemp('sha256_test_');
      addTearDown(() => tempDir.delete(recursive: true));

      final file = File('${tempDir.path}/sample.bin');
      await file.writeAsString(payload);

      final bytes = utf8.encode(payload);
      final incremental = Sha256();
      for (var i = 0; i < bytes.length; i += 7) {
        final end = (i + 7 < bytes.length) ? i + 7 : bytes.length;
        incremental.add(bytes.sublist(i, end));
      }
      final expected = Sha256.digestBytes(bytes);

      expect(incremental.close(), equals(expected));
      expect(await Sha256.digestFile(file), equals(expected));
    });

    test('throws StateError when used after close', () {
      final hasher = Sha256()..add(<int>[1, 2, 3]);
      hasher.close();
      expect(() => hasher.add(<int>[4]), throwsStateError);
      expect(hasher.close, throwsStateError);
    });
  });

  group('OtaModelUpdater', () {
    late Directory tempDir;
    late Directory installDir;
    late Directory downloadDir;
    late OtaModelUpdater updater;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ota_updater_test_');
      installDir = Directory('${tempDir.path}/models');
      downloadDir = Directory('${tempDir.path}/downloads');
      await installDir.create(recursive: true);
      await downloadDir.create(recursive: true);
      updater = OtaModelUpdater(
        installDir: installDir,
        installedBaseModelVersion: 'qwen3-0.6b-q4km-v1',
      );
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('stages and atomically swaps valid LoRA adapter over existing file',
        () async {
      final activeFile = updater.activeFileFor('crew_adapter.gguf');
      await activeFile.writeAsString('LORA_V1_GOOD');

      final incomingFile = File('${downloadDir.path}/crew_adapter_v2.gguf');
      const v2Content = 'LORA_V2_VERIFIED';
      await incomingFile.writeAsString(v2Content);
      final v2Digest = Sha256.digestString(v2Content).toUpperCase();

      final result = await updater.applyUpdate(
        sourceFile: incomingFile,
        manifest: OtaUpdateManifest(
          version: '2.0.0',
          sha256: v2Digest,
          baseModelVersion: 'qwen3-0.6b-q4km-v1',
          kind: OtaArtifactKind.loraAdapter,
          targetFileName: 'crew_adapter.gguf',
        ),
      );

      expect(result.isSuccess, isTrue);
      expect(result.status, equals(OtaUpdateStatus.applied));
      expect(result.activePath, equals(activeFile.path));
      expect(result.backupPath, equals('${activeFile.path}.bak'));
      expect(result.computedSha256, equals(v2Digest.toLowerCase()));
      expect(await activeFile.readAsString(), equals(v2Content));
      expect(await File(result.backupPath!).readAsString(),
          equals('LORA_V1_GOOD'));

      final remainingNames =
          await installDir.list().map((e) => e.uri.pathSegments.last).toList();
      expect(
        remainingNames
            .where((n) => n.contains('.staging') || n.endsWith('.tmp')),
        isEmpty,
      );
    });

    test('rejects bad SHA-256 checksum and leaves active file untouched',
        () async {
      final activeFile = updater.activeFileFor('model.gguf');
      await activeFile.writeAsString('GOOD_ACTIVE_V1');

      final incomingFile = File('${downloadDir.path}/tampered.gguf');
      await incomingFile.writeAsString('TAMPERED_BYTES');

      final result = await updater.applyUpdate(
        sourceFile: incomingFile,
        manifest: OtaUpdateManifest(
          version: '1.1.0',
          sha256: '0' * 64,
          baseModelVersion: 'qwen3-0.6b-q4km-v1',
          kind: OtaArtifactKind.fullModel,
          targetFileName: 'model.gguf',
        ),
      );

      expect(result.isSuccess, isFalse);
      expect(result.status, equals(OtaUpdateStatus.checksumMismatch));
      expect(
        result.computedSha256,
        equals(Sha256.digestString('TAMPERED_BYTES')),
      );
      expect(await activeFile.readAsString(), equals('GOOD_ACTIVE_V1'));
      expect(await updater.backupFileFor('model.gguf').exists(), isFalse);

      final leftovers = await installDir.list().toList();
      expect(leftovers.length, equals(1)); // only original model.gguf
    });

    test('rejects incompatible base_model_version without modifying disk',
        () async {
      final activeFile = updater.activeFileFor('adapter.gguf');
      await activeFile.writeAsString('GOOD_V1');

      final incomingFile = File('${downloadDir.path}/incompatible.gguf');
      const content = 'V2_FOR_DIFFERENT_BASE';
      await incomingFile.writeAsString(content);

      final result = await updater.applyUpdate(
        sourceFile: incomingFile,
        manifest: OtaUpdateManifest(
          version: '2.0.0',
          sha256: Sha256.digestString(content),
          baseModelVersion: 'qwen3-0.6b-q4km-v99',
          kind: OtaArtifactKind.loraAdapter,
          targetFileName: 'adapter.gguf',
        ),
      );

      expect(result.isSuccess, isFalse);
      expect(result.status, equals(OtaUpdateStatus.versionMismatch));
      expect(await activeFile.readAsString(), equals('GOOD_V1'));
    });

    test('rejects bsdiff patches, path traversal, and missing/empty source',
        () async {
      final validFile = File('${downloadDir.path}/ok.gguf');
      await validFile.writeAsString('PAYLOAD');
      final digest = Sha256.digestString('PAYLOAD');

      final bsdiffResult = await updater.applyUpdate(
        sourceFile: validFile,
        manifest: OtaUpdateManifest(
          version: '1.1.0',
          sha256: digest,
          baseModelVersion: 'qwen3-0.6b-q4km-v1',
          kind: OtaArtifactKind.fullModel,
          targetFileName: 'model.gguf.bsdiff',
        ),
      );
      expect(bsdiffResult.status, equals(OtaUpdateStatus.invalidManifest));

      final traversalResult = await updater.applyUpdate(
        sourceFile: validFile,
        manifest: OtaUpdateManifest(
          version: '1.1.0',
          sha256: digest,
          baseModelVersion: 'qwen3-0.6b-q4km-v1',
          kind: OtaArtifactKind.fullModel,
          targetFileName: '../escape.gguf',
        ),
      );
      expect(traversalResult.status, equals(OtaUpdateStatus.invalidManifest));

      final missingResult = await updater.applyUpdate(
        sourceFile: File('${downloadDir.path}/missing.gguf'),
        manifest: OtaUpdateManifest(
          version: '1.1.0',
          sha256: digest,
          baseModelVersion: 'qwen3-0.6b-q4km-v1',
          kind: OtaArtifactKind.fullModel,
          targetFileName: 'model.gguf',
        ),
      );
      expect(missingResult.status, equals(OtaUpdateStatus.sourceMissing));

      final emptyFile = File('${downloadDir.path}/empty.gguf')
        ..writeAsBytesSync(const <int>[]);
      final emptyResult = await updater.applyUpdate(
        sourceFile: emptyFile,
        manifest: OtaUpdateManifest(
          version: '1.1.0',
          sha256: digest,
          baseModelVersion: 'qwen3-0.6b-q4km-v1',
          kind: OtaArtifactKind.fullModel,
          targetFileName: 'model.gguf',
        ),
      );
      expect(emptyResult.status, equals(OtaUpdateStatus.sourceMissing));
    });

    test('rollback atomically restores backup and returns false if absent',
        () async {
      final activeFile = updater.activeFileFor('adapter.gguf');
      await activeFile.writeAsString('OLD_GOOD');

      final incomingFile = File('${downloadDir.path}/new.gguf');
      await incomingFile.writeAsString('NEW_BAD');
      final update = await updater.applyUpdate(
        sourceFile: incomingFile,
        manifest: OtaUpdateManifest(
          version: '2.0.0',
          sha256: Sha256.digestString('NEW_BAD'),
          baseModelVersion: 'qwen3-0.6b-q4km-v1',
          kind: OtaArtifactKind.loraAdapter,
          targetFileName: 'adapter.gguf',
        ),
      );
      expect(update.isSuccess, isTrue);
      expect(await activeFile.readAsString(), equals('NEW_BAD'));

      final rolledBack = await updater.rollback(targetFileName: 'adapter.gguf');
      expect(rolledBack, isTrue);
      expect(await activeFile.readAsString(), equals('OLD_GOOD'));
      expect(await updater.rollback(targetFileName: 'adapter.gguf'), isFalse);
    });
  });

  group('RollbackWatchdog', () {
    late Directory tempDir;
    late File activeFile;
    late File backupFile;

    setUp(() async {
      tempDir =
          await Directory.systemTemp.createTemp('rollback_watchdog_test_');
      activeFile = File('${tempDir.path}/model.gguf');
      backupFile = File('${tempDir.path}/model.gguf.bak');
      await activeFile.writeAsString('NEW_ARTIFACT');
      await backupFile.writeAsString('LAST_KNOWN_GOOD');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('reverts artifact to last-known-good on load failure', () async {
      final watchdog = RollbackWatchdog(
        activeArtifactPath: activeFile.path,
        lastKnownGoodPath: backupFile.path,
      );
      addTearDown(watchdog.dispose);

      final events = <RollbackEvent>[];
      final sub = watchdog.onRollback.listen(events.add);
      addTearDown(sub.cancel);

      final event = await watchdog.recordLoadFailure(
        cause: const FormatException('bad magic'),
      );
      await Future<void>.delayed(Duration.zero);

      expect(event, isNotNull);
      expect(event!.reason, equals(RollbackReason.loadFailure));
      expect(event.reverted, isTrue);
      expect(await activeFile.readAsString(), equals('LAST_KNOWN_GOOD'));
      expect(await backupFile.exists(), isFalse);
      expect(watchdog.hasLastKnownGood, isFalse);
      expect(events, hasLength(1));
    });

    test('reverts when rolling Voice Edit Rate exceeds 15%', () async {
      final watchdog = RollbackWatchdog(
        maxEditRate: 0.15,
        rollingWindowSize: 20,
        minSamplesBeforeRollback: 5,
        activeArtifactPath: activeFile.path,
        lastKnownGoodPath: backupFile.path,
      );
      addTearDown(watchdog.dispose);

      // 3 edits out of 20 = exactly 15.0% -> must NOT roll back.
      for (var i = 0; i < 17; i++) {
        final ev = await watchdog.recordDeltaType('ACCEPTED');
        expect(ev, isNull);
      }
      for (var i = 0; i < 3; i++) {
        final ev = await watchdog.recordDeltaType('VALUE_CORRECTION');
        expect(ev, isNull);
      }
      expect(watchdog.currentEditRate, closeTo(0.15, 1e-9));
      expect(await activeFile.readAsString(), equals('NEW_ARTIFACT'));

      // Push out an ACCEPTED with a 4th edit -> 4/20 = 20.0% > 15% -> rollback!
      final rollback = await watchdog.recordDeltaType('VALUE_CORRECTION');
      expect(rollback, isNotNull);
      expect(rollback!.reason, equals(RollbackReason.editRateExceeded));
      expect(rollback.reverted, isTrue);
      expect(rollback.observedEditRate, closeTo(0.20, 1e-9));
      expect(await activeFile.readAsString(), equals('LAST_KNOWN_GOOD'));
      expect(watchdog.sampleCount, equals(0));
      expect(watchdog.hasLastKnownGood, isFalse);
    });

    test('waits for minSamplesBeforeRollback before triggering rollback',
        () async {
      final watchdog = RollbackWatchdog(
        maxEditRate: 0.15,
        rollingWindowSize: 10,
        minSamplesBeforeRollback: 5,
        activeArtifactPath: activeFile.path,
        lastKnownGoodPath: backupFile.path,
      );
      addTearDown(watchdog.dispose);

      for (var i = 0; i < 4; i++) {
        expect(await watchdog.recordDeltaType('VALUE_CORRECTION'), isNull);
      }
      expect(await activeFile.readAsString(), equals('NEW_ARTIFACT'));

      final rollback = await watchdog.recordDeltaType('accepted');
      expect(rollback, isNotNull);
      expect(rollback!.reverted, isTrue);
      expect(rollback.observedEditRate, closeTo(0.80, 1e-9));
      expect(await activeFile.readAsString(), equals('LAST_KNOWN_GOOD'));
    });

    test('emits reverted: false when no backup exists or revert throws',
        () async {
      final noBackupWatchdog = RollbackWatchdog(
        activeArtifactPath: activeFile.path,
      );
      addTearDown(noBackupWatchdog.dispose);

      final missingEvent = await noBackupWatchdog.recordLoadFailure();
      expect(missingEvent, isNotNull);
      expect(missingEvent!.reverted, isFalse);

      final failingWatchdog = RollbackWatchdog(
        activeArtifactPath: activeFile.path,
        lastKnownGoodPath: backupFile.path,
        rollbackAction: (_, __) async {
          throw const FileSystemException('Disk read-only');
        },
      );
      addTearDown(failingWatchdog.dispose);

      final failedEvent = await failingWatchdog.recordLoadFailure();
      expect(failedEvent, isNotNull);
      expect(failedEvent!.reverted, isFalse);
      expect(failedEvent.cause, isA<FileSystemException>());
    });
  });

  group('VoiceAssistantSdk OTA rollback & kill-switch integration', () {
    late Directory tempDir;
    late File activeModel;
    late File backupModel;
    late File sttModel;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('sdk_ota_test_');
      activeModel = File('${tempDir.path}/llm.gguf');
      backupModel = File('${tempDir.path}/llm.gguf.bak');
      sttModel = File('${tempDir.path}/stt.bin');
      await activeModel.writeAsString('GOOD_V2');
      await backupModel.writeAsString('GOOD_V1');
      await sttModel.writeAsString('STT_OK');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('kill-switch rejects startPtt and feedPcm gracefully', () async {
      final audio = _FakeAudioAdapter();
      final stt = _FakeSttEngine();
      final llm = _FileReadingLlmEngine();
      final watchdog = RollbackWatchdog(killSwitchEnabled: true);
      addTearDown(watchdog.dispose);

      final sdk = VoiceAssistantSdk(
        modelProvider: FileSystemModelProvider(
          paths: ModelBundlePaths(
            sttModelPath: sttModel.path,
            llmModelPath: activeModel.path,
          ),
        ),
        actionRegistry: _createTestActionRegistry(),
        audioInputAdapter: audio,
        sttEngine: stt,
        llmEngine: llm,
        rollbackWatchdog: watchdog,
      );
      addTearDown(sdk.dispose);

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);
      addTearDown(sub.cancel);

      await sdk.initialize();
      expect(sdk.killSwitchEnabled, isTrue);

      await sdk.startPtt();
      await sdk.feedPcm(Int16List(8000));
      await Future<void>.delayed(Duration.zero);

      final rejections = events.whereType<VoiceRejected>().toList();
      expect(rejections, hasLength(2));
      expect(rejections.first.message, contains('kill-switch'));
      expect(audio.startCalls, equals(0));
      expect(stt.transcribeCalls, equals(0));
      expect(llm.loadCalls, equals(0));
      expect(sdk.state, equals(VoiceSessionState.ready));

      // Disabling kill-switch restores normal operation.
      sdk.setKillSwitch(false);
      expect(watchdog.killSwitchEnabled, isFalse);
      await sdk.feedPcm(Int16List(8000));
      await Future<void>.delayed(Duration.zero);

      expect(events.whereType<VoiceActionDraft>(), hasLength(1));
      expect(stt.transcribeCalls, equals(1));
    });

    test('lazy LLM load failure triggers rollback and retries restored model',
        () async {
      await activeModel.writeAsString('CORRUPT_V2');
      await backupModel.writeAsString('GOOD_V1');

      final stt = _FakeSttEngine();
      final llm = _FileReadingLlmEngine();
      final watchdog = RollbackWatchdog(
        activeArtifactPath: activeModel.path,
        lastKnownGoodPath: backupModel.path,
      );
      addTearDown(watchdog.dispose);

      final sdk = VoiceAssistantSdk(
        modelProvider: FileSystemModelProvider(
          paths: ModelBundlePaths(
            sttModelPath: sttModel.path,
            llmModelPath: activeModel.path,
          ),
        ),
        actionRegistry: _createTestActionRegistry(),
        sttEngine: stt,
        llmEngine: llm,
        rollbackWatchdog: watchdog,
      );
      addTearDown(sdk.dispose);

      final events = <VoiceEvent>[];
      final sub = sdk.events.listen(events.add);
      addTearDown(sub.cancel);

      await sdk.initialize();
      await sdk.feedPcm(Int16List(8000));
      await Future<void>.delayed(Duration.zero);

      expect(llm.loadCalls, equals(2));
      expect(llm.lastLoadedContent, equals('GOOD_V1'));
      expect(await activeModel.readAsString(), equals('GOOD_V1'));
      expect(events.whereType<VoiceActionDraft>(), hasLength(1));
    });

    test('lazy LLM load failure rethrows when no backup exists', () async {
      await activeModel.writeAsString('CORRUPT_V2');
      await backupModel.delete();

      final stt = _FakeSttEngine();
      final llm = _FileReadingLlmEngine();
      final watchdog = RollbackWatchdog(activeArtifactPath: activeModel.path);
      addTearDown(watchdog.dispose);

      final sdk = VoiceAssistantSdk(
        modelProvider: FileSystemModelProvider(
          paths: ModelBundlePaths(
            sttModelPath: sttModel.path,
            llmModelPath: activeModel.path,
          ),
        ),
        actionRegistry: _createTestActionRegistry(),
        sttEngine: stt,
        llmEngine: llm,
        rollbackWatchdog: watchdog,
      );
      addTearDown(sdk.dispose);

      await sdk.initialize();
      await expectLater(
        () => sdk.feedPcm(Int16List(8000)),
        throwsA(isA<FormatException>()),
      );
      expect(llm.loadCalls, equals(1));
      expect(sdk.state, equals(VoiceSessionState.ready));
    });

    test('recordConfirmedDelta feeds edit rate and unloads on rollback',
        () async {
      final stt = _FakeSttEngine();
      final llm = _FileReadingLlmEngine();
      final watchdog = RollbackWatchdog(
        maxEditRate: 0.15,
        rollingWindowSize: 10,
        minSamplesBeforeRollback: 5,
        activeArtifactPath: activeModel.path,
        lastKnownGoodPath: backupModel.path,
      );
      addTearDown(watchdog.dispose);

      final sdk = VoiceAssistantSdk(
        modelProvider: FileSystemModelProvider(
          paths: ModelBundlePaths(
            sttModelPath: sttModel.path,
            llmModelPath: activeModel.path,
          ),
        ),
        actionRegistry: _createTestActionRegistry(),
        sttEngine: stt,
        llmEngine: llm,
        rollbackWatchdog: watchdog,
      );
      addTearDown(sdk.dispose);

      await sdk.initialize();
      await sdk.feedPcm(Int16List(8000));
      expect(llm.isLoaded, isTrue);

      for (var i = 0; i < 4; i++) {
        await sdk.recordConfirmedDelta(
          module: 'test',
          rawTranscript: 'open item alpha',
          predictedAction: const <String, Object?>{'item_id': 'alpha'},
          actualAction: const <String, Object?>{'item_id': 'alpha'},
          deltaType: 'ACCEPTED',
        );
      }
      expect(llm.isLoaded, isTrue);

      // 1 edit in 5 samples = 20% > 15% -> triggers rollback + unload.
      await sdk.recordConfirmedDelta(
        module: 'test',
        rawTranscript: 'open item alpha',
        predictedAction: const <String, Object?>{'item_id': 'alpha'},
        actualAction: const <String, Object?>{'item_id': 'beta'},
        deltaType: 'VALUE_CORRECTION',
      );

      expect(await activeModel.readAsString(), equals('GOOD_V1'));
      expect(llm.isLoaded, isFalse);
      expect(llm.unloadCalls, equals(1));
    });
  });
}
