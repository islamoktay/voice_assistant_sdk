/// Optional Flutter UI and platform kit for `voice_assistant_core`.
library;

export 'package:voice_assistant_core/voice_assistant_core.dart';

export 'src/audio/method_channel_audio_backend.dart';
export 'src/audio/platform_audio_input_adapter.dart';
export 'src/hardware/method_channel_wake_word_audio_source.dart';
export 'src/hardware/ptt_hardware_trigger.dart';
export 'src/hardware/wake_word_trigger.dart';
export 'src/models/asset_bundle_model_provider.dart';
export 'src/models/platform_asset_extractor.dart';
export 'src/telemetry/platform_telemetry_key_provider.dart';
export 'src/telemetry/sqlcipher_telemetry_store.dart';
export 'src/voice_assistant_controller.dart';
export 'src/widgets/glance_and_tap_draft_sheet.dart';
export 'src/widgets/low_confidence_quick_pick_chips.dart';
export 'src/widgets/push_to_talk_button.dart';
export 'src/widgets/voice_assistant_strings.dart';
export 'src/widgets/voice_rejected_retry_bar.dart';
