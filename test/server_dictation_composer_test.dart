// Fork regression: the composer microphone records, transcribes through the
// configured Hermes server and leaves the text in the editable composer
// instead of opening Android's recognizer or sending the turn.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/screens/chat_screen.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/hands_free_route_observer.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_voice_composer_adapter.dart';
import 'support/fake_voice_recorder.dart';
import 'support/l10n_test_utils.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'verbose_mode': false});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/image_picker'),
          (_) async => null,
        );
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/image_picker'),
          null,
        ),
  );

  testWidgets('composer mic transcribes on the server into the composer', (
    tester,
  ) async {
    final recorder = FakeRecorder();
    var transcriptions = 0;
    await tester.pumpWidget(
      testAppWithL10n(
        ChatScreen(
          connection: SavedConnection(
            id: 'dictation-fixture',
            label: 'Fixture',
            host: 'fixture.invalid',
            port: 443,
            useHttps: true,
            apiKey: 'fixture-key',
          ),
          session: const Session(
            id: 'dictation-fixture-chat',
            title: 'Fixture',
            model: 'fixture',
            source: 'test',
            messageCount: 0,
            isActive: true,
            preview: '',
            startedAt: 1,
          ),
          testVoiceRecorder: recorder,
          testVoiceComposerAdapter: FakeVoiceComposerAdapter(),
          testVoiceTranscription: (_) async {
            transcriptions++;
            return 'texto transcrito';
          },
        ),
        observers: [handsFreeRouteObserver],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Speak to Hermes'));
    await tester.pump();
    await tester.pump();
    expect(recorder.live, isTrue, reason: 'The mic records a clip locally');
    expect(transcriptions, 0, reason: 'Nothing leaves the phone before Send');

    await tester.tap(find.byKey(const Key('voice-recording-stop')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('voice-recording-send')));
    for (var frame = 0; frame < 20; frame++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();

    expect(transcriptions, 1);
    final composer = tester.widget<TextField>(
      find.byKey(const Key('chat-message-composer')),
    );
    expect(
      composer.controller!.text,
      'texto transcrito',
      reason: 'The editable composer holds the recognized text',
    );
    expect(find.byKey(const Key('voice-recording-send')), findsNothing);

    await tester.enterText(
      find.byKey(const Key('chat-message-composer')),
      'texto transcrito y corregido',
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('chat-message-composer')))
          .controller!
          .text,
      'texto transcrito y corregido',
      reason: 'Editing after dictation is not blocked',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  });
}
