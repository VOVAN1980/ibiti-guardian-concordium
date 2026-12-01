import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/voice/mic_recorder_service.dart';
import 'package:record/record.dart';

/// A recorder whose start() finishes only when the test lets it, like a real
/// microphone that takes a moment to open.
class _SlowRecorder implements AudioRecorder {
  _SlowRecorder(this.dir);

  final Directory dir;
  final opening = Completer<void>();
  bool open = false;
  int starts = 0;
  String? path;

  @override
  Future<bool> hasPermission({bool request = true}) async => true;

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    starts++;
    this.path = path;
    await opening.future;
    File(path).writeAsBytesSync([1, 2, 3]);
    open = true;
  }

  @override
  Future<String?> stop() async {
    open = false;
    return path;
  }

  @override
  Future<void> cancel() async {
    open = false;
  }

  @override
  Future<Amplitude> getAmplitude() async => Amplitude(current: -60, max: -60);

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory dir;
  late _SlowRecorder recorder;
  late MicRecorderService mic;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mic_test');
    recorder = _SlowRecorder(dir);
    mic = MicRecorderService(recorder: recorder, tempDirPath: () async => dir.path);
  });

  tearDown(() {
    mic.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('a stop that comes while the mic is still opening closes it', () async {
    final starting = mic.start();
    await Future<void>.delayed(Duration.zero);
    final stopping = mic.stop(); // released before the mic finished opening
    recorder.opening.complete();
    await starting;
    final bytes = await stopping;

    expect(recorder.open, isFalse, reason: 'the mic must not stay on');
    expect(mic.isRecording, isFalse);
    expect(bytes, isNull, reason: 'a tap is not speech');
  });

  test('a cancel that comes while the mic is still opening closes it', () async {
    final starting = mic.start();
    await Future<void>.delayed(Duration.zero);
    final cancelling = mic.cancel();
    recorder.opening.complete();
    await starting;
    await cancelling;

    expect(recorder.open, isFalse);
    expect(mic.isRecording, isFalse);
  });

  test('a second start while the first is opening does not open it twice',
      () async {
    final first = mic.start();
    await Future<void>.delayed(Duration.zero);
    final second = mic.start();
    recorder.opening.complete();
    await Future.wait([first, second]);

    expect(recorder.starts, 1);
    expect(mic.isRecording, isTrue);
    await mic.stop();
    expect(recorder.open, isFalse);
  });

  test('a hold of at least the minimum returns the audio', () async {
    final quick = MicRecorderService(
      recorder: recorder,
      tempDirPath: () async => dir.path,
      minRecording: const Duration(milliseconds: 40),
    );
    recorder.opening.complete();
    await quick.start();
    expect(recorder.open, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final bytes = await quick.stop();
    expect(bytes, [1, 2, 3]);
    expect(recorder.open, isFalse);
  });

  test('a release right after the mic opened gives no audio', () async {
    recorder.opening.complete();
    await mic.start();
    final bytes = await mic.stop();
    expect(bytes, isNull);
    expect(recorder.open, isFalse);
    expect(File(recorder.path!).existsSync(), isFalse,
        reason: 'the clip is deleted');
  });
}
