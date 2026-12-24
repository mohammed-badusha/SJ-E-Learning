import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quiz_arena/core/audio/audio_controller.dart';
import 'package:quiz_arena/core/router.dart';
import 'package:quiz_arena/core/theme.dart';
import 'package:quiz_arena/features/auth/data/session.dart';
import 'support/fake_audio.dart';
import 'support/load_fonts.dart';

void main() {
  setUpAll(loadAppFonts);

  late GoRouter router;
  late bool appClosed;
  // What Android was last told: true means the app handles the back gesture,
  // false means the phone closes the app itself without asking.
  bool? appHandlesBack;

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(375, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    appClosed = false;
    appHandlesBack = null;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') appClosed = true;
      if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
        appHandlesBack = call.arguments as bool;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final session = SessionController(null)..enterPreview();
    router = createRouter(session);
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sessionProvider.overrideWith((ref) => session),
          audioBackendProvider.overrideWith((ref) => FakeAudioBackend()),
        ],
        child: MaterialApp.router(
          theme: arenaTheme(Brightness.light),
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  String path() => router.state.uri.path;

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Future<void> go(WidgetTester tester, String to) async {
    router.go(to);
    await tester.pumpAndSettle();
    expect(path(), to);
  }

  testWidgets('Back on every tab returns to Home, and only Home closes', (
    tester,
  ) async {
    await pump(tester);
    for (final tab in ['/chat', '/leaderboard', '/profile']) {
      await go(tester, tab);
      expect(appHandlesBack, isTrue, reason: '$tab would close the app');
      await back(tester);
      expect(path(), '/', reason: tab);
      expect(appClosed, isFalse, reason: tab);
    }
    expect(appHandlesBack, isFalse);
    await back(tester);
    expect(appClosed, isTrue);
  });

  testWidgets('Moving across tabs still leaves one step to Home', (
    tester,
  ) async {
    await pump(tester);
    for (final tab in ['/chat', '/leaderboard', '/profile', '/chat']) {
      await go(tester, tab);
      expect(appHandlesBack, isTrue, reason: tab);
    }
    await back(tester);
    expect(path(), '/');
    expect(appClosed, isFalse);
  });

  testWidgets('History goes back to Progress, then Home', (tester) async {
    await pump(tester);
    await go(tester, '/profile');
    await go(tester, '/history');
    expect(appHandlesBack, isTrue);
    await back(tester);
    expect(path(), '/profile');
    expect(appHandlesBack, isTrue);
    await back(tester);
    expect(path(), '/');
    expect(appClosed, isFalse);
  });

  testWidgets('A page opened from a tab returns to that tab first', (
    tester,
  ) async {
    await pump(tester);
    await go(tester, '/profile');
    router.push('/settings');
    await tester.pumpAndSettle();
    expect(path(), '/settings');
    await back(tester);
    expect(path(), '/profile');
    expect(appHandlesBack, isTrue);
    await back(tester);
    expect(path(), '/');
    expect(appClosed, isFalse);
  });

  testWidgets('Pages opened from Home return to Home', (tester) async {
    await pump(tester);
    for (final page in ['/topic-tests', '/videos', '/daily', '/settings']) {
      router.push(page);
      await tester.pumpAndSettle();
      expect(path(), page);
      expect(appHandlesBack, isTrue, reason: page);
      await back(tester);
      expect(path(), '/', reason: page);
      expect(appClosed, isFalse, reason: page);
    }
  });
}
