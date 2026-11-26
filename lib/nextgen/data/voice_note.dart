import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/services/connection_manager.dart';
import '../../core/services/local_voice_recorder.dart';
import '../../core/services/voice_transcription.dart';

/// Where a NextGen voice note starts and stops.
///
/// Telegram/WhatsApp semantics, driven by explicit gestures instead of a
/// recognizer's silence detection:
///
/// * press and hold the mic, release to send the note;
/// * drag up past [lockThreshold] while holding to lock, so the finger can
///   leave the button, then send or cancel from the recording bar;
/// * slide left past [cancelThreshold] while holding to cancel.
///
/// Either way the clip is recorded locally and sent to the configured Hermes
/// server's STT route (the same `/api/audio/transcribe` path the classic
/// voice message uses). The server decides how long the clip is; nothing here
/// stops listening on a pause.
class NgVoiceNoteController extends ChangeNotifier {
  NgVoiceNoteController({
    required this.dashboard,
    VoiceRecorder? recorder,
    @visibleForTesting this.transcribe = transcribeVoiceRecording,
    this.identity = 'nextgen-composer',
  }) : recorder = recorder ?? LocalVoiceRecorder(identity);

  /// The dashboard the note is transcribed with.
  final DashboardClient dashboard;

  /// Overridable so widget tests never touch the platform or the network.
  final Future<String> Function(DashboardClient, String) transcribe;

  final VoiceRecorder recorder;
  final String identity;

  /// Distance the finger must travel up from the mic to lock the note.
  static const double lockThreshold = 56;

  /// Horizontal distance left of the mic that cancels the note.
  static const double cancelThreshold = 110;

  bool _recording = false;
  bool _locked = false;
  bool _sending = false;
  bool _dragCancel = false;
  String? _error;

  /// Monotonic token so a slow permission prompt or start cannot race a
  /// release the user already made.
  int _gesture = 0;

  final Stopwatch _clock = Stopwatch();
  Timer? _ticker;

  bool get recording => _recording;
  bool get locked => _locked;
  bool get sending => _sending;

  /// True while the current drag is on the cancel side of the mic.
  bool get willCancel => _dragCancel;

  String? get error => _error;

  /// How long the note has been running, for the recording bar.
  Duration get elapsed => _clock.elapsed;

  /// Whether the button should behave like a record button (no text typed).
  bool get armed => _recording || _sending;

  /// Pressed: hold-to-record, or the first tap of the two-tap flow after a
  /// failed transcription.
  Future<void> begin() async {
    _error = null;
    if (_recording) return;
    final gesture = ++_gesture;
    try {
      final allowed = await recorder.hasPermission(request: true);
      if (gesture != _gesture) return;
      if (!allowed) {
        _fail('microphone permission is not available');
        return;
      }
      // A leftover draft would make start() refuse: the user pressed to
      // record a new note, so the old clip is not wanted any more.
      await recorder.discard();
      if (gesture != _gesture) return;
      await recorder.start();
      if (gesture != _gesture) {
        await recorder.discard();
        return;
      }
      _recording = true;
      _locked = false;
      _dragCancel = false;
      _clock
        ..reset()
        ..start();
      _ticker?.cancel();
      _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) {
        if (_recording) notifyListeners();
      });
      notifyListeners();
    } catch (_) {
      if (gesture != _gesture) return;
      _fail('the microphone could not start');
    }
  }

  /// The finger moved while holding: up to lock, left to cancel.
  void drag(double dy, double dx) {
    if (!_recording || _locked) return;
    final up = -dy;
    final cancel = up < lockThreshold / 2 && dx <= -cancelThreshold;
    if (cancel != _dragCancel) {
      _dragCancel = cancel;
      notifyListeners();
    }
    if (up >= lockThreshold) {
      _locked = true;
      _dragCancel = false;
      notifyListeners();
    }
  }

  /// Released after holding. A quick tap leaves the note recording so the
  /// bar's Send button can finish it (NextGen is used one-handed a lot).
  Future<void> release({
    required bool tapped,
    void Function(String text)? onText,
  }) async {
    if (!_recording || _locked) return;
    if (_dragCancel) {
      await cancel();
      return;
    }
    if (tapped) {
      _locked = true;
      _dragCancel = false;
      notifyListeners();
      return;
    }
    await send(onText: onText);
  }

  /// Stops and transcribes the clip, then hands the text to [onText].
  /// The recorder's draft is consumed either way.
  Future<void> send({void Function(String text)? onText}) async {
    if (!_recording || _sending) return;
    _sending = true;
    _recording = false;
    _clock.stop();
    _ticker?.cancel();
    _ticker = null;
    notifyListeners();
    String? path;
    try {
      path = await recorder.prepareForSend();
      final text = (await transcribe(dashboard, path)).trim();
      if (text.isEmpty) {
        _fail('nothing was recognized');
        return;
      }
      onText?.call(text);
    } catch (_) {
      _fail('the server could not transcribe the recording');
    } finally {
      try {
        await recorder.discard();
      } catch (_) {
        /* best effort: the note is already transcribed */
      }
      _sending = false;
      _locked = false;
      _dragCancel = false;
      notifyListeners();
    }
  }

  /// Drops the current clip.
  Future<void> cancel() async {
    if (!_recording) return;
    _gesture++;
    _recording = false;
    _locked = false;
    _dragCancel = false;
    _clock
      ..stop()
      ..reset();
    _ticker?.cancel();
    _ticker = null;
    notifyListeners();
    await recorder.stop();
    try {
      await recorder.discard();
    } catch (_) {
      /* the draft is cleared, or gone: nothing to clean */
    }
    notifyListeners();
  }

  void _fail(String message) {
    _recording = false;
    _locked = false;
    _dragCancel = false;
    _clock
      ..stop()
      ..reset();
    _ticker?.cancel();
    _ticker = null;
    _error = message;
    notifyListeners();
  }

  /// Clears the last failure once the UI has shown it.
  void clearError() {
    if (_error == null) return;
    _error = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _gesture++;
    _ticker?.cancel();
    if (_recording) unawaited(recorder.stop());
    unawaited(recorder.close());
    super.dispose();
  }
}

/// `0:07` — the recording bar's clock.
String ngVoiceNoteClock(Duration elapsed) {
  final total = elapsed.inSeconds;
  final minutes = total ~/ 60;
  final seconds = total % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// A stable, human name for the recorded clip, so tests and logs can tell
/// clips apart without exposing the hashed draft path.
String voiceNoteLabel(String path) => File(path).uri.pathSegments.last;
