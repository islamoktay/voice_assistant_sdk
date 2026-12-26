import 'dart:typed_data';

/// Pure-Dart signed 16-bit PCM sample-rate converter and channel downmixer.
///
/// Normalizes audio captured from wireless Bluetooth headphones (e.g., 8 kHz HFP
/// CVSD, 16 kHz mSBC, 24 kHz AirPods wideband, or 48 kHz BLE Audio / LC3) into
/// the 16 kHz mono 16-bit PCM format required by offline VAD and STT engines.
final class PcmResampler {
  const PcmResampler._();

  /// Canonical sample rate expected by offline VAD and STT engines.
  static const int targetSampleRateHz = 16000;

  /// Resamples mono signed 16-bit [samples] from [fromSampleRateHz] to
  /// [toSampleRateHz] (defaults to `16000 Hz`).
  ///
  /// - When rates match or [samples] is empty, returns [samples] directly.
  /// - When downsampling, applies box-average anti-aliasing per output window.
  /// - When upsampling (e.g., 8 kHz Bluetooth HFP → 16 kHz), applies linear
  ///   interpolation between adjacent samples.
  static Int16List resample(
    Int16List samples, {
    required int fromSampleRateHz,
    int toSampleRateHz = targetSampleRateHz,
  }) {
    if (fromSampleRateHz <= 0) {
      throw ArgumentError.value(
        fromSampleRateHz,
        'fromSampleRateHz',
        'Must be positive.',
      );
    }
    if (toSampleRateHz <= 0) {
      throw ArgumentError.value(
        toSampleRateHz,
        'toSampleRateHz',
        'Must be positive.',
      );
    }
    if (samples.isEmpty || fromSampleRateHz == toSampleRateHz) {
      return samples;
    }

    final ratio = fromSampleRateHz / toSampleRateHz;
    final rawLength =
        ((samples.length * toSampleRateHz) / fromSampleRateHz).round();
    final outputLength = rawLength < 1 ? 1 : rawLength;
    final out = Int16List(outputLength);

    if (fromSampleRateHz > toSampleRateHz) {
      // Downsampling: box-average anti-aliasing over each source window.
      for (var i = 0; i < outputLength; i++) {
        final srcStart = (i * ratio).floor();
        var srcEnd = ((i + 1) * ratio).ceil();
        if (srcEnd <= srcStart) {
          srcEnd = srcStart + 1;
        }
        if (srcEnd > samples.length) {
          srcEnd = samples.length;
        }
        var sum = 0.0;
        var count = 0;
        for (var j = srcStart; j < srcEnd; j++) {
          sum += samples[j];
          count++;
        }
        out[i] = _clampInt16(count == 0 ? 0 : (sum / count).round());
      }
      return out;
    }

    // Upsampling: linear interpolation across adjacent source samples.
    final lastIndex = samples.length - 1;
    for (var i = 0; i < outputLength; i++) {
      final srcPos = i * ratio;
      final idx0 = srcPos.floor().clamp(0, lastIndex);
      final idx1 = (idx0 + 1).clamp(0, lastIndex);
      final frac = srcPos - idx0;
      final interpolated =
          samples[idx0] + (samples[idx1] - samples[idx0]) * frac;
      out[i] = _clampInt16(interpolated.round());
    }
    return out;
  }

  /// Downmixes [interleaved] multi-channel signed 16-bit PCM into mono.
  static Int16List downmixToMono(
    Int16List interleaved, {
    required int channels,
  }) {
    if (channels <= 0) {
      throw ArgumentError.value(channels, 'channels', 'Must be positive.');
    }
    if (interleaved.isEmpty || channels == 1) {
      return interleaved;
    }

    final frameCount = interleaved.length ~/ channels;
    final out = Int16List(frameCount);
    for (var frame = 0; frame < frameCount; frame++) {
      final base = frame * channels;
      var sum = 0;
      for (var ch = 0; ch < channels; ch++) {
        sum += interleaved[base + ch];
      }
      out[frame] = _clampInt16((sum / channels).round());
    }
    return out;
  }

  static int _clampInt16(int value) {
    if (value > 32767) {
      return 32767;
    }
    if (value < -32768) {
      return -32768;
    }
    return value;
  }
}
