import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/nextgen/data/voice_note.dart';

import 'support/fake_voice_recorder.dart';

/// A dashboard client that never connects: [NgVoiceNoteController] only
/// hands it to the injectable transcription hook, so no socket is opened.
DashboardClient _unusedDashboard() => DashboardClient.fromConnection(
  SavedConnection(
    id: 'voice-note-test',
    label: 'Voice note test',
    host: 'voice-note.invalid',
    port: 8642,
    apiKey: 'test',
  ),
);

void main() {
  late FakeRecorder recorder;
  late List<String> transcribed;
  late int transcribeCalls;
  late bool fails;

  NgVoiceNoteController build() {
    transcribed = [];
    transcribeCalls = 0;
    return NgVoiceNoteController(
      dashboard: _unusedDashboard(),
      recorder: recorder,
      identity: 'test-composer',
      transcribe: (dashboard, path) async {
        transcribeCalls++;
        if (fails) throw StateError('transcription failed');
        return 'hola que tal';
      },
    );
  }

  setUp(() {
    recorder = FakeRecorder();
    fails = false;
  });

  group('voice note gestures', () {
    test('holding records without sending anything yet', () async {
      final note = build();
      await note.begin();

      expect(note.recording, isTrue);
      expect(recorder.live, isTrue);
      expect(transcribeCalls, 0);
      note.dispose();
    });

    test('the note keeps recording past a pause in speech', () async {
      final note = build();
      await note.begin();
      // Nothing in this path listens for silence: the clock just runs.
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(note.recording, isTrue);
      expect(recorder.live, isTrue);
      note.dispose();
    });

    test('a quick tap locks the note instead of sending it', () async {
      final note = build();
      await note.begin();
      await note.release(tapped: true, onText: transcribed.add);

      expect(note.recording, isTrue);
      expect(note.locked, isTrue);
      expect(transcribeCalls, 0);
      note.dispose();
    });

    test('dragging up locks the note', () async {
      final note = build();
      await note.begin();
      note.drag(-30, 0);
      expect(note.locked, isFalse);
      note.drag(-NgVoiceNoteController.lockThreshold, 0);
      expect(note.locked, isTrue);
      // A locked note ignores the finger leaving the button.
      await note.release(tapped: false, onText: transcribed.add);
      expect(note.recording, isTrue);
      expect(transcribeCalls, 0);
      note.dispose();
    });

    test('release after holding sends through the server STT', () async {
      final note = build();
      await note.begin();
      await note.release(tapped: false, onText: transcribed.add);

      expect(transcribeCalls, 1);
      expect(transcribed, ['hola que tal']);
      expect(note.recording, isFalse);
      expect(note.sending, isFalse);
      expect(recorder.draft, isFalse, reason: 'the clip is cleaned up');
      note.dispose();
    });

    test('sending a locked note goes through the same path', () async {
      final note = build();
      await note.begin();
      note.drag(-NgVoiceNoteController.lockThreshold, 0);
      await note.send(onText: transcribed.add);

      expect(transcribeCalls, 1);
      expect(transcribed, ['hola que tal']);
      note.dispose();
    });

    test('dragging left cancels without transcribing', () async {
      final note = build();
      await note.begin();
      note.drag(0, -NgVoiceNoteController.cancelThreshold);
      expect(note.willCancel, isTrue);

      await note.release(tapped: false, onText: transcribed.add);
      expect(transcribeCalls, 0);
      expect(transcribed, isEmpty);
      expect(note.recording, isFalse);
      expect(recorder.live, isFalse, reason: 'the mic is released');
      note.dispose();
    });

    test('cancel discards the clip and stops the microphone', () async {
      final note = build();
      await note.begin();
      await note.cancel();

      expect(note.recording, isFalse);
      expect(recorder.live, isFalse);
      expect(transcribeCalls, 0);
      note.dispose();
    });

    test('a refused microphone surfaces an error and never records', () async {
      recorder.permissionGate = Completer<bool>()..complete(false);
      final note = build();
      await note.begin();

      expect(note.recording, isFalse);
      expect(note.error, isNotNull);
      expect(recorder.live, isFalse);
      note.clearError();
      expect(note.error, isNull);
      note.dispose();
    });

    test('a transcription failure keeps the bar and reports it', () async {
      fails = true;
      final note = build();
      await note.begin();
      await note.release(tapped: false, onText: transcribed.add);

      expect(transcribed, isEmpty);
      expect(note.error, isNotNull);
      expect(note.sending, isFalse);
      expect(note.recording, isFalse);
      note.dispose();
    });

    test('begin clears a stale draft so a new note can start', () async {
      recorder
        ..draft = true
        ..live = false;
      final note = build();
      await note.begin();

      expect(note.recording, isTrue);
      expect(recorder.deleted, greaterThan(0));
      note.dispose();
    });

    test('the clock renders minutes and padded seconds', () {
      expect(ngVoiceNoteClock(const Duration(seconds: 7)), '0:07');
      expect(ngVoiceNoteClock(const Duration(seconds: 75)), '1:15');
      expect(ngVoiceNoteClock(Duration.zero), '0:00');
    });
  });
}
