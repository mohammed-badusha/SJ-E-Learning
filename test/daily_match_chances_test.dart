import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quiz_arena/core/theme.dart';
import 'package:quiz_arena/shared/arena_panel.dart';
import 'package:quiz_arena/features/matchmaking/data/daily_match_chances.dart';
import 'package:quiz_arena/features/matchmaking/presentation/daily_match_entry.dart';

DailyMatchChances packet(int remaining, {int resetSeconds = 86400}) {
  // Deliberately unrelated to device time: scheduling must use server duration.
  final now = DateTime.utc(2026, 12, 4, 18, 29, 59);
  return DailyMatchChances(
    remaining: remaining,
    serverNow: now,
    resetsAt: now.add(Duration(seconds: resetSeconds)),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<void> show(
    WidgetTester tester,
    DailyMatchChancesController controller,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [dailyMatchChancesProvider.overrideWithValue(controller)],
        child: MaterialApp(
          theme: arenaTheme(Brightness.light),
          home: const Scaffold(
            body: ColoredBox(color: arenaInk, child: DailyMatchEntry()),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('server remaining hearts render and zero disables matchmaking', (
    tester,
  ) async {
    var remaining = 5;
    final controller = DailyMatchChancesController(
      load: () async => packet(remaining),
    )..bindAccount('a');
    await show(tester, controller);
    expect(find.text('5/5'), findsOneWidget);
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
    remaining = 4;
    await controller.refresh();
    await tester.pump();
    expect(find.text('4/5'), findsOneWidget);
    remaining = 0;
    await controller.refresh();
    await tester.pump();
    expect(find.text('0/5'), findsOneWidget);
    expect(find.text(dailyMatchLimitMessage), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });
  testWidgets('midnight refetches server without granting local hearts', (
    tester,
  ) async {
    final reset = Completer<DailyMatchChances>();
    var calls = 0;
    final controller = DailyMatchChancesController(
      load: () {
        calls++;
        return calls == 1
            ? Future.value(packet(0, resetSeconds: 1))
            : reset.future;
      },
    )..bindAccount('a');
    await show(tester, controller);
    expect(find.text('0/5'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(calls, 2);
    expect(find.text('5/5'), findsNothing);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    reset.complete(packet(5));
    await controller.refresh();
    await tester.pump();
    expect(find.text('5/5'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });
  testWidgets(
    'match-start invalidation during a request queues one fresh read',
    (tester) async {
      final old = Completer<DailyMatchChances>(),
          fresh = Completer<DailyMatchChances>();
      var calls = 0;
      final controller = DailyMatchChancesController(
        load: () => ++calls == 1 ? old.future : fresh.future,
      )..bindAccount('a');
      await show(tester, controller);
      unawaited(controller.refresh(afterChange: true));
      unawaited(controller.refresh(afterChange: true));
      old.complete(packet(5));
      await tester.pump();
      expect(calls, 2);
      fresh.complete(packet(4));
      await controller.refresh();
      await tester.pump();
      expect(find.text('4/5'), findsOneWidget);
      expect(calls, 2);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );
  testWidgets(
    'failed fetch cannot enable play and retries without changing dependencies',
    (tester) async {
      var fail = true;
      final controller = DailyMatchChancesController(
        load: () async {
          if (fail) throw StateError('offline');
          return packet(3);
        },
      )..bindAccount('a');
      await show(tester, controller);
      expect(controller.canPlay, false);
      expect(find.text('Couldn’t load chances. Retry'), findsOneWidget);
      fail = false;
      await tester.tap(find.text('Couldn’t load chances. Retry'));
      await tester.pump();
      expect(find.text('3/5'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );
  testWidgets(
    'late previous account result cannot leak hearts or duplicate requests',
    (tester) async {
      final a = Completer<DailyMatchChances>(),
          b = Completer<DailyMatchChances>();
      var calls = 0;
      final controller =
          DailyMatchChancesController(
              load: () => ++calls == 1 ? a.future : b.future,
            )
            ..bindAccount('a')
            ..bindAccount('b');
      await show(tester, controller);
      a.complete(packet(5));
      await tester.pump();
      expect(controller.value, isNull);
      final pending = controller.refresh();
      expect(calls, 2);
      b.complete(packet(1));
      await pending;
      await tester.pump();
      expect(find.text('1/5'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );
  testWidgets(
    'foreground resume refreshes after midnight while background stops polling',
    (tester) async {
      var remaining = 0, calls = 0;
      final controller = DailyMatchChancesController(
        load: () async {
          calls++;
          return packet(remaining);
        },
      )..bindAccount('a');
      await show(tester, controller);
      controller.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(minutes: 2));
      expect(calls, 1);
      remaining = 5;
      controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('5/5'), findsOneWidget);
      expect(calls, 2);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );
}
