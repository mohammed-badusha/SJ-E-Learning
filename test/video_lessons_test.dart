import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quiz_arena/core/audio/audio_controller.dart';
import 'package:quiz_arena/core/theme.dart';
import 'package:quiz_arena/features/auth/data/session.dart';
import 'package:quiz_arena/features/auth/domain/models.dart';
import 'package:quiz_arena/features/home/presentation/home_screen.dart';
import 'package:quiz_arena/features/videos/data/video_repository.dart';
import 'package:quiz_arena/features/videos/domain/youtube_link.dart';
import 'package:quiz_arena/features/videos/presentation/video_screens.dart';
import 'package:quiz_arena/shared/widgets.dart';
import 'support/fake_audio.dart';
import 'support/load_fonts.dart';

void main() {
  setUpAll(loadAppFonts);

  test('Every common YouTube link shape gives the video id', () {
    for (final link in [
      'https://www.youtube.com/watch?v=aqz-KE-bpKQ',
      'https://youtube.com/watch?v=aqz-KE-bpKQ&t=42s',
      'https://m.youtube.com/watch?feature=shared&v=aqz-KE-bpKQ',
      'https://youtu.be/aqz-KE-bpKQ?si=abc123',
      'youtu.be/aqz-KE-bpKQ',
      '  https://www.youtube.com/shorts/aqz-KE-bpKQ  ',
      'https://www.youtube.com/live/aqz-KE-bpKQ?feature=share',
      'https://www.youtube.com/embed/aqz-KE-bpKQ',
    ]) {
      expect(youtubeId(link), 'aqz-KE-bpKQ', reason: link);
    }
  });

  test('Anything that is not one YouTube video is refused', () {
    for (final text in [
      '',
      'hello',
      'aqz-KE-bpKQ',
      'https://example.com/watch?v=aqz-KE-bpKQ',
      'https://youtube.com.example.com/watch?v=aqz-KE-bpKQ',
      'https://www.youtube.com/@somechannel',
      'https://www.youtube.com/playlist?list=PL123',
      'https://youtu.be/short',
      'javascript://youtu.be/aqz-KE-bpKQ',
    ]) {
      expect(youtubeId(text), isNull, reason: text);
    }
  });

  test('Subject totals add up their topics', () {
    final counts = VideoCounts([
      {'category_id': 'a', 'subtopic_id': 't1', 'videos': 2},
      {'category_id': 'a', 'subtopic_id': 't2', 'videos': 3},
      {'category_id': 'b', 'subtopic_id': 't3', 'videos': 1},
    ]);
    expect(counts.subject('a'), 5);
    expect(counts.topic('t2'), 3);
    expect(counts.subject('missing'), 0);
  });

  Future<SessionController> pump(
    WidgetTester tester,
    Widget home, {
    AdminRole role = AdminRole.student,
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize = const Size(375, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = SessionController(null)
      ..enterPreview()
      ..role = role;
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, state) => home),
        GoRoute(
          path: '/videos',
          builder: (_, state) => const VideoSubjectsScreen(),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sessionProvider.overrideWith((ref) => session),
          audioBackendProvider.overrideWith((ref) => FakeAudioBackend()),
        ],
        child: MaterialApp.router(
          theme: arenaTheme(brightness),
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.3),
              disableAnimations: true,
            ),
            child: child!,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return session;
  }

  for (final brightness in Brightness.values) {
    testWidgets(
      'A student goes from Home to subject, topic and lessons (${brightness.name})',
      (tester) async {
        await pump(tester, const HomeScreen(), brightness: brightness);
        await tester.scrollUntilVisible(
          find.text('Video lessons'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Video lessons'));
        await tester.pumpAndSettle();
        expect(find.text('Choose a subject'), findsOneWidget);
        expect(find.text('Add video'), findsNothing);

        await tester.tap(find.text('Quantitative Aptitude'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('All exam topics'));
        await tester.pumpAndSettle();

        expect(find.text(previewLessons.first.title), findsOneWidget);
        expect(find.text(previewLessons.last.title), findsOneWidget);
        expect(find.byTooltip('Remove video'), findsNothing);
        expect(find.text('Add video'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('An editor can remove, and add needs link, topic and title', (
    tester,
  ) async {
    await pump(
      tester,
      const VideoListScreen(
        subjectId: 'quant',
        topicId: 'sample',
        topic: 'All exam topics',
      ),
      role: AdminRole.editor,
    );
    expect(find.byTooltip('Remove video'), findsNWidgets(2));
    await tester.tap(find.byTooltip('Remove video').first);
    await tester.pumpAndSettle();
    expect(find.text('Remove this video?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add video'));
    await tester.pumpAndSettle();
    VoidCallback? submit() =>
        tester.widget<PrimaryButton>(find.byType(PrimaryButton)).onPressed;
    final link = find.widgetWithText(TextField, 'YouTube link');
    await tester.enterText(link, 'not a link');
    await tester.pumpAndSettle();
    expect(find.text('Paste the link of a single YouTube video.'), findsOne);

    await tester.enterText(link, 'https://youtu.be/aqz-KE-bpKQ');
    await tester.pumpAndSettle();
    final title = find.widgetWithText(TextField, 'Video title');
    await tester.scrollUntilVisible(
      find.byType(PrimaryButton),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(submit(), isNull, reason: 'title still empty');
    await tester.enterText(title, 'Percentage basics');
    await tester.pumpAndSettle();
    expect(submit(), isNotNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
