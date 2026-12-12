import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quiz_arena/core/theme.dart';
import 'package:quiz_arena/shared/arena_panel.dart';
import 'package:quiz_arena/features/matchmaking/data/daily_match_chances.dart';
import 'package:quiz_arena/features/matchmaking/presentation/daily_match_entry.dart';

DailyMatchChances packet(int coins, {int resetSeconds = 86400}) {
  // Deliberately unrelated to device time: scheduling must use server duration.
  final now = DateTime.utc(2026, 12, 4, 18, 29, 59);
  return DailyMatchChances(
    coins: coins,
    serverNow: now,
    resetsAt: now.add(Duration(seconds: resetSeconds)),
  );
}

String total(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('coin-total'))).data!;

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

  testWidgets('server coins render and under 20 disables matchmaking', (
    tester,
  ) async {
    var coins = 100;
    final controller = DailyMatchChancesController(
      load: () async => packet(coins),
    )..bindAccount('a');
    await show(tester, controller);
    expect(total(tester), '100');
    expect(find.byType(Image), findsNWidgets(5));
    expect(find.byType(ColorFiltered), findsNothing);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
    coins = 20;
    await controller.refresh();
    await tester.pump();
    expect(total(tester), '20');
    expect(find.byType(ColorFiltered), findsNWidgets(4));
    expect(controller.canPlay, true);
    coins = 0;
    await controller.refresh();
    await tester.pump();
    expect(total(tester), '0');
    expect(find.text(dailyMatchLimitMessage), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });
  testWidgets('midnight refetches server without granting local coins', (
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
    expect(total(tester), '0');
    await tester.pump(const Duration(seconds: 1));
    expect(calls, 2);
    expect(total(tester), isNot('100'));
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    reset.complete(packet(100));
    await controller.refresh();
    await tester.pump();
    expect(total(tester), '100');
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
      old.complete(packet(100));
      await tester.pump();
      expect(calls, 2);
      fresh.complete(packet(80));
      await controller.refresh();
      await tester.pump();
      expect(total(tester), '80');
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
          return packet(60);
        },
      )..bindAccount('a');
      await show(tester, controller);
      expect(controller.canPlay, false);
      expect(find.text('Couldn’t load coins. Retry'), findsOneWidget);
      fail = false;
      await tester.tap(find.text('Couldn’t load coins. Retry'));
      await tester.pump();
      expect(total(tester), '60');
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );
  testWidgets(
    'late previous account result cannot leak coins or duplicate requests',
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
      a.complete(packet(100));
      await tester.pump();
      expect(controller.value, isNull);
      final pending = controller.refresh();
      expect(calls, 2);
      b.complete(packet(40));
      await pending;
      await tester.pump();
      expect(total(tester), '40');
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );
  testWidgets(
    'foreground resume refreshes after midnight while background stops polling',
    (tester) async {
      var coins = 0, calls = 0;
      final controller = DailyMatchChancesController(
        load: () async {
          calls++;
          return packet(coins);
        },
      )..bindAccount('a');
      await show(tester, controller);
      controller.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(minutes: 2));
      expect(calls, 1);
      coins = 100;
      controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      expect(total(tester), '100');
      expect(calls, 2);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );
}
