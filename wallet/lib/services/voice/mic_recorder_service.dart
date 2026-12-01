import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

/// Records audio from the microphone to a temp file,
/// then reads it into memory on stop.
///
/// Usage:
///   await recorder.start();
///   final bytes = await recorder.stop();  // Uint8List (aac/m4a)
///
/// [amplitude] streams 0.0–1.0 normalised level for waveform visualisation.
class MicRecorderService {
  MicRecorderService({
    @visibleForTesting AudioRecorder? recorder,
    @visibleForTesting Future<String> Function()? tempDirPath,
    @visibleForTesting Duration minRecording = const Duration(milliseconds: 300),
  })  : _recorder = recorder ?? AudioRecorder(),
        _tempDirPath = tempDirPath ??
            (() async => (await getTemporaryDirectory()).path),
        _minRecording = minRecording;

  static const _log = GuardianLogger('MicRecorder');

  final AudioRecorder _recorder;
  final Future<String> Function() _tempDirPath;
  final Duration _minRecording;

  /// How long the mic has been open in this recording.
  final Stopwatch _openFor = Stopwatch();
  final StreamController<double> _ampController =
      StreamController<double>.broadcast();
  Timer? _ampTimer;
  String? _tempPath;
  bool _isRecording = false;

  /// Set while [start] is still opening the microphone. A quick tap can
  /// release the button before the mic is open: [stop] and [cancel] wait for
  /// this, so the mic they close is never left running afterwards.
  Future<void>? _starting;

  Stream<double> get amplitude => _ampController.stream;
  bool get isRecording => _isRecording;

  /// Returns true if the app has microphone permission.
  Future<bool> hasPermission() => _recorder.hasPermission();

  /// Start recording. Throws [Exception] if permission denied.
  Future<void> start() async {
    if (_isRecording || _starting != null) return;
    final opened = Completer<void>();
    _starting = opened.future;
    try {
      if (!await _recorder.hasPermission()) {
        throw Exception('Microphone permission denied');
      }

      // Write to a temp file — only approach that works reliably on iOS/Android.
      _tempPath = '${await _tempDirPath()}/guardian_voice_turn.m4a';

      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          bitRate: 64000,
          sampleRate: 16000, // 16 kHz — Whisper's native rate
          numChannels: 1, // mono
        ),
        path: _tempPath!,
      );

      _isRecording = true;
      _openFor
        ..reset()
        ..start();
      _startAmplitudePolling();
      _log.d('Recording started');
    } finally {
      _starting = null;
      opened.complete();
    }
  }

  /// Lets a [start] that is still opening the mic finish first.
  Future<void> _settleStart() async {
    final pending = _starting;
    if (pending != null) await pending;
  }

  /// Stop recording and return the audio bytes.
  /// Returns null if no data was captured, or if the mic was open for less
  /// than [_minRecording] (a tap, not speech: speech-to-text tends to invent
  /// words from such a clip).
  Future<Uint8List?> stop() async {
    await _settleStart();
    if (!_isRecording) return null;
    _stopAmplitudePolling();
    _isRecording = false;
    final heldFor = _openFor.elapsed;
    _openFor.stop();

    try {
      final path = await _recorder.stop();
      if (path == null) return null;

      final file = File(path);
      if (!await file.exists()) return null;

      final bytes = await file.readAsBytes();
      _log.d('Captured ${bytes.length} bytes in ${heldFor.inMilliseconds} ms');

      // Clean up temp file.
      try {
        await file.delete();
      } catch (e) {
        _log.d('temp file cleanup: $e');
      }

      if (heldFor < _minRecording) {
        _log.d('Too short to be speech — discarded');
        return null;
      }
      return bytes;
    } catch (e) {
      _log.e('stop() error', e);
      return null;
    }
  }

  /// Cancel recording and discard any captured audio.
  Future<void> cancel() async {
    await _settleStart();
    if (!_isRecording) return;
    _stopAmplitudePolling();
    _isRecording = false;
    try {
      await _recorder.cancel();
      if (_tempPath != null) {
        final file = File(_tempPath!);
        if (await file.exists()) await file.delete();
      }
    } catch (e) {
      _log.w('cancel cleanup failed', e);
    }
    _log.d('Cancelled');
  }

  void _startAmplitudePolling() {
    _ampTimer?.cancel();
    _ampTimer = Timer.periodic(const Duration(milliseconds: 60), (_) async {
      if (!_isRecording) return;
      try {
        final amp = await _recorder.getAmplitude();
        // amp.current is dBFS: 0 = max, ~-60 = silence.
        final normalised = ((amp.current + 60.0) / 60.0).clamp(0.0, 1.0);
        _ampController.add(normalised);
      } catch (_) {/* amplitude polling — normal if recorder already stopped */}
    });
  }

  void _stopAmplitudePolling() {
    _ampTimer?.cancel();
    _ampTimer = null;
    _ampController.add(0.0);
  }

  void dispose() {
    _stopAmplitudePolling();
    _ampController.close();
    _recorder.dispose();
  }
}
