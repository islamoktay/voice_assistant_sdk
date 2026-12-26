import 'package:meta/meta.dart';

/// Severity levels for structured SDK diagnostic log entries.
enum VoiceLogLevel {
  /// Fine-grained diagnostic traces (cache hits, abort flags, timings).
  debug,

  /// High-level lifecycle and pipeline transition milestones.
  info,

  /// Recoverable anomalies (fallback paths, retries, non-fatal failures).
  warning,

  /// Fatal or unrecoverable operation errors.
  error,
}

/// Immutable structured diagnostic log record emitted by SDK components.
@immutable
final class VoiceLogEntry {
  /// Creates a [VoiceLogEntry].
  VoiceLogEntry({
    required this.timestamp,
    required this.level,
    required this.component,
    required this.message,
    Map<String, Object?> fields = const <String, Object?>{},
    this.error,
    this.stackTrace,
  }) : fields = Map<String, Object?>.unmodifiable(fields);

  /// UTC timestamp when the log event was recorded.
  final DateTime timestamp;

  /// Severity level of the entry.
  final VoiceLogLevel level;

  /// Logical SDK component name (e.g., `VoiceAssistantSdk`, `NativeWorker`).
  final String component;

  /// Short human-readable event summary.
  final String message;

  /// Structured key-value metadata attached to the entry.
  final Map<String, Object?> fields;

  /// Optional associated error object.
  final Object? error;

  /// Optional associated stack trace.
  final StackTrace? stackTrace;

  /// Formats this log record as a single compact diagnostic line.
  String toFormattedLine() {
    final ts = timestamp.toUtc().toIso8601String();
    final lvl = level.name.toUpperCase().padRight(7);
    final buffer = StringBuffer('[$ts] $lvl [$component] $message');
    if (fields.isNotEmpty) {
      final pairs = fields.entries
          .map((MapEntry<String, Object?> e) => '${e.key}=${e.value}')
          .join(' ');
      buffer.write(' | $pairs');
    }
    if (error != null) {
      buffer.write(' | error=$error');
    }
    return buffer.toString();
  }

  @override
  String toString() => toFormattedLine();
}

/// Callback receiving structured [VoiceLogEntry] diagnostics from the SDK.
typedef VoiceLogger = void Function(VoiceLogEntry entry);

/// Bounded in-memory ring buffer collecting [VoiceLogEntry] records for tests,
/// field diagnostics, and crash reports.
class VoiceLogBuffer {
  /// Creates a [VoiceLogBuffer].
  VoiceLogBuffer({
    this.maxEntries = 200,
    this.mirrorToStdout = false,
    this.minLevel = VoiceLogLevel.debug,
  }) : assert(maxEntries > 0, 'maxEntries must be positive');

  /// Maximum number of entries retained in memory before dropping oldest.
  final int maxEntries;

  /// Whether matching entries are also printed immediately to stdout.
  final bool mirrorToStdout;

  /// Minimum severity level recorded by this buffer.
  final VoiceLogLevel minLevel;

  final List<VoiceLogEntry> _entries = <VoiceLogEntry>[];

  /// Unmodifiable snapshot of currently buffered log entries.
  List<VoiceLogEntry> get entries => List<VoiceLogEntry>.unmodifiable(_entries);

  /// Records [entry] if its level meets or exceeds [minLevel].
  void call(VoiceLogEntry entry) {
    if (entry.level.index < minLevel.index) {
      return;
    }
    if (_entries.length >= maxEntries) {
      _entries.removeAt(0);
    }
    _entries.add(entry);
    if (mirrorToStdout) {
      // ignore: avoid_print
      print(entry.toFormattedLine());
    }
  }

  /// Clears all retained log entries.
  void clear() {
    _entries.clear();
  }

  /// Formats all buffered entries as a multi-line diagnostic dump.
  String dump({String? header}) {
    final buffer = StringBuffer();
    if (header != null && header.isNotEmpty) {
      buffer.writeln('=== $header (${_entries.length} log entries) ===');
    }
    for (final entry in _entries) {
      buffer.writeln(entry.toFormattedLine());
      if (entry.stackTrace != null) {
        buffer.writeln(entry.stackTrace);
      }
    }
    return buffer.toString().trimRight();
  }
}

/// Safely emits a structured log event to [logger], swallowing any exception
/// thrown by user-supplied log handlers so diagnostics never disrupt runtime
/// inference or audio capture.
void emitVoiceLog(
  VoiceLogger? logger, {
  required VoiceLogLevel level,
  required String component,
  required String message,
  Map<String, Object?> fields = const <String, Object?>{},
  Object? error,
  StackTrace? stackTrace,
}) {
  if (logger == null) {
    return;
  }
  try {
    logger(
      VoiceLogEntry(
        timestamp: DateTime.now().toUtc(),
        level: level,
        component: component,
        message: message,
        fields: fields,
        error: error,
        stackTrace: stackTrace,
      ),
    );
  } catch (_) {
    // Logging must never break production or test execution paths.
  }
}
