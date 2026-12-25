import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quiz_arena/core/audio/audio_controller.dart';
import 'package:quiz_arena/core/router.dart';
import 'package:quiz_arena/core/theme.dart';
import 'package:quiz_arena/features/auth/data/session.dart';
import 'package:quiz_arena/features/home/presentation/home_screen.dart';
import 'package:quiz_arena/features/practice/data/quiz_repository.dart';
import 'package:quiz_arena/features/topic_tests/data/topic_test_repository.dart';
import 'package:quiz_arena/features/topic_tests/presentation/topic_test_screen.dart';
import 'package:quiz_arena/features/topic_tests/presentation/topic_tests_screen.dart';
import 'support/fake_audio.dart';
import 'support/load_fonts.dart';

/// Set SHOTS to a folder to save pictures of the real screens.
final shots = Platform.environment['SHOTS'];

void main() {
  setUpAll(loadAppFonts);

  Future<void> pump(
    WidgetTester tester, {
    Widget home = const TopicTestsScreen(),
    Size size = const Size(375, 780),
    double scale = 1,
    Brightness brightness = Brightness.light,
    TopicTestRepository? repository,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = SessionController(null)..enterPreview();
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => home),
        GoRoute(
          path: '/topic-tests',
          builder: (_, _) => const TopicTestsScreen(),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
        child: ProviderScope(
          overrides: [
            sessionProvider.overrideWith((ref) => session),
            audioBackendProvider.overrideWith((ref) => FakeAudioBackend()),
            if (repository != null)
              topicTestProvider.overrideWithValue(repository),
          ],
          child: MaterialApp.router(
            debugShowCheckedModeBanner: false,
            theme: arenaTheme(brightness),
            routerConfig: router,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                disableAnimations: true,
              ),
              child: child!,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (shots == null) return;
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot')),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$shots/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> startTest(WidgetTester tester) async {
    await tap(tester, find.text('Profit and Loss'));
    expect(find.text('10 questions · 7 minutes'), findsOneWidget);
    await shot(tester, '2-start');
    await tap(tester, find.text('Start test'));
  }

  String correct(int i) {
    final q = previewQuestions[i % previewQuestions.length];
    return (q['options'] as List).firstWhere(
          (o) => o['id'] == q['correct_option_id'],
        )['option_text']
        as String;
  }

  test('The page has its own route', () {
    final session = SessionController(null)..enterPreview();
    final router = createRouter(session);
    expect(
      router.configuration.routes.whereType<GoRoute>().map((r) => r.path),
      contains('/topic-tests'),
    );
    router.dispose();
    session.dispose();
  });

  test('Test lengths read naturally', () {
    expect(testLength(420), '7 minutes');
    expect(testLength(200), '3 min 20 sec');
  });

  for (final (size, scale, brightness) in [
    (const Size(375, 780), 1.0, Brightness.light),
    (const Size(320, 568), 1.3, Brightness.dark),
  ]) {
    testWidgets(
      'A learner skips, changes an answer, submits and reviews (${size.width.toInt()} wide, ${brightness.name})',
      (tester) async {
        await pump(tester, size: size, scale: scale, brightness: brightness);
        final small = size.width < 375;
        expect(find.text('Maths'), findsOneWidget);
        expect(find.text('Best 8/10'), findsOneWidget);
        // How many questions a topic holds is never shown to learners.
        expect(find.textContaining('84'), findsNothing);
        if (!small) await shot(tester, '1-topics');
        await startTest(tester);

        Future<void> pick(String text) async {
          await tester.ensureVisible(find.text(text));
          await tester.pumpAndSettle();
          await tap(tester, find.text(text));
        }

        // Next needs an answer; Skip does not.
        expect(
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, 'Next'))
              .onPressed,
          isNull,
        );
        await tap(tester, find.text('Skip'));
        expect(find.bySemanticsLabel('Question 1, skipped'), findsOneWidget);
        // A chosen answer can still be changed or cleared.
        await pick('Fragile');
        await tap(tester, find.text('Clear'));
        await pick('Fragile');
        await pick(correct(1));
        await tap(tester, find.text('Next'));
        if (!small) {
          await pick('40');
          await shot(tester, '3-test');
        }
        await pick(correct(2));
        await tap(tester, find.text('Next'));
        for (var i = 3; i < 9; i++) {
          await pick(
            i == 8
                ? (previewQuestions[3]['options'] as List)[0]['option_text']
                : correct(i),
          );
          await tap(tester, find.text('Next'));
        }
        expect(find.text('Submit'), findsOneWidget);
        await pick(correct(9));
        await tap(tester, find.text('Submit'));
        expect(find.text('1 question has no answer.'), findsOneWidget);
        if (!small) await shot(tester, '4-submit');
        await tap(tester, find.widgetWithText(FilledButton, 'Submit').last);

        expect(find.text('8/10'), findsOneWidget);
        expect(find.text('New best score'), findsOneWidget);
        expect(find.textContaining('84'), findsNothing);
        // One test a day: the result leads back to the list, not to a new test.
        expect(find.text('Next 10 questions'), findsNothing);
        expect(find.text('Back to topics'), findsOneWidget);
        if (!small) await shot(tester, '5-result');
        await tap(tester, find.text('See answers'));
        expect(find.text('Answer review'), findsOneWidget);
        expect(find.text('Unanswered'), findsWidgets);
        expect(find.textContaining('points'), findsNothing);
        if (!small) await shot(tester, '6-answers');
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Time running out sends the answers, and a failed send can retry',
    (tester) async {
      var now = DateTime(2027);
      TopicTestScreen.now = () => now;
      addTearDown(() => TopicTestScreen.now = DateTime.now);
      final repository = _Flaky(SessionController(null)..enterPreview());
      await pump(tester, repository: repository);
      await startTest(tester);
      expect(find.text('7:00'), findsOneWidget);
      await tap(tester, find.text(correct(0)));
      now = now.add(const Duration(minutes: 6, seconds: 45));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('0:15'), findsOneWidget);
      now = now.add(const Duration(seconds: 16));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('Not sent yet'), findsOneWidget);
      expect(find.text('Next'), findsNothing);
      repository.online = true;
      await tap(tester, find.text('Try again'));
      expect(find.text('1/10'), findsOneWidget);
      expect(repository.sent, 2);
    },
  );

  testWidgets('Answers are saved when the app goes to the background', (
    tester,
  ) async {
    final repository = _Flaky(SessionController(null)..enterPreview());
    await pump(tester, repository: repository);
    await startTest(tester);
    await tap(tester, find.text(correct(0)));
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
    expect(repository.saved?.first, previewQuestions[0]['correct_option_id']);
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(find.text('Next'), findsOneWidget);
  });

  testWidgets('Going back asks first, and leaving returns to the topics', (
    tester,
  ) async {
    await pump(tester);
    await startTest(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Leave the test?'), findsOneWidget);
    await tap(tester, find.text('Keep going'));
    expect(find.text('Skip'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Leave'));
    expect(find.text('Topic tests'), findsOneWidget);
  });

  testWidgets('Small topics stay locked, a running test continues', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('Coming soon'), findsNWidgets(2));
    await tap(tester, find.text('Averages'));
    expect(find.text('Start test'), findsNothing);
    await tap(tester, find.text('Time and Distance'));
    expect(find.text('Start test'), findsNothing);
    expect(find.text('Skip'), findsOneWidget);
  });

  testWidgets('A topic done today is locked and keeps its best score', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('Done today'), findsOneWidget);
    expect(find.text('Best 7/10 · New test at 12 am'), findsOneWidget);
    await tap(tester, find.text('Percentages'));
    expect(find.text('Start test'), findsNothing);
    expect(find.byType(TopicTestScreen), findsNothing);
    await tap(tester, find.text('Ratio and Proportion'));
    expect(find.textContaining('one test a day'), findsOneWidget);
    await shot(tester, '2-start');
  });

  testWidgets('A test already used on another phone says so', (tester) async {
    final repository = _UsedElsewhere(SessionController(null)..enterPreview());
    await pump(tester, repository: repository);
    await startTest(tester);
    expect(find.text('Done for today'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    final before = repository.loads;
    await tap(tester, find.text('Back to topics'));
    expect(find.text('Topic tests'), findsOneWidget);
    expect(repository.loads, before + 1);
  });

  testWidgets('Coming back to the app after midnight reloads the topics', (
    tester,
  ) async {
    final repository = _UsedElsewhere(SessionController(null)..enterPreview());
    await pump(tester, repository: repository);
    expect(repository.loads, 1);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(repository.loads, 2);
    await tester.drag(find.text('Profit and Loss'), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(repository.loads, 3);
  });

  testWidgets('Each subject has its own tab', (tester) async {
    await pump(tester);
    await tap(tester, find.text('GK'));
    await tap(tester, find.text('Indian Constitution'));
    expect(find.text('10 questions · 3 min 20 sec'), findsOneWidget);
  });

  testWidgets('Home opens the topic tests', (tester) async {
    await pump(tester, home: const HomeScreen());
    await tester.scrollUntilVisible(
      find.text('Topic tests'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await shot(tester, '0-home');
    await tap(tester, find.text('Topic tests'));
    expect(find.text('Profit and Loss'), findsOneWidget);
  });

  test('Subjects keep the exam order and short names', () {
    expect(previewTestSubjects.map((s) => s.shortName), [
      'Maths',
      'Reasoning',
      'GK',
      'English',
    ]);
    expect(previewTestSubjects.map((s) => s.position), [0, 1, 2, 3]);
  });
}

class _UsedElsewhere extends TopicTestRepository {
  _UsedElsewhere(super.session);
  int loads = 0;
  @override
  Future<List<TestSubject>> subjects() {
    loads++;
    return super.subjects();
  }

  @override
  Future<TopicTest> start(String topicId) async =>
      throw StateError('TOPIC_TEST_DONE_TODAY');
}

/// Sends fail until [online] is set.
class _Flaky extends TopicTestRepository {
  _Flaky(super.session);
  bool online = false;
  int sent = 0;
  List<String?>? saved;
  @override
  Future<void> save(String attemptId, List<String?> answers) async =>
      saved = answers;
  @override
  Future<TopicTestResult> submit(String attemptId, List<String?> answers) {
    sent++;
    if (!online) throw StateError('offline');
    return super.submit(attemptId, answers);
  }
}
