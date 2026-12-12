import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../auth/data/session.dart';

/// Coins each player puts into a 1v1; only the loser does not get them back.
const matchEntryCoins = 20;
const dailyMatchLimitMessage =
    'Not enough coins. You get 100 new coins tomorrow.';

class DailyMatchChances {
  const DailyMatchChances({
    required this.coins,
    required this.serverNow,
    required this.resetsAt,
  });
  final int coins;
  final DateTime serverNow, resetsAt;
  factory DailyMatchChances.fromJson(Map<String, dynamic> json) =>
      DailyMatchChances(
        coins: (json['coins'] as num).toInt(),
        serverNow: DateTime.parse(json['server_now'] as String),
        resetsAt: DateTime.parse(json['resets_at'] as String),
      );
}

final dailyMatchChancesProvider =
    Provider.autoDispose<DailyMatchChancesController>((ref) {
      final session = ref.watch(sessionProvider);
      final controller = DailyMatchChancesController(
        load: () async {
          if (session.preview) {
            final now = DateTime.now().toUtc();
            final ist = now.add(const Duration(hours: 5, minutes: 30));
            return DailyMatchChances(
              coins: 100,
              serverNow: now,
              resetsAt: DateTime.utc(
                ist.year,
                ist.month,
                ist.day + 1,
              ).subtract(const Duration(hours: 5, minutes: 30)),
            );
          }
          return DailyMatchChances.fromJson(
            Map<String, dynamic>.from(
              await session.client!.rpc('get_daily_match_chances'),
            ),
          );
        },
      );
      void accountChanged() => controller.bindAccount(
        session.preview ? 'preview' : session.client?.auth.currentUser?.id,
      );
      void changed() => unawaited(controller.refresh(afterChange: true));
      session.addListener(accountChanged);
      session.dataChanges.addListener(changed);
      accountChanged();
      ref.onDispose(() {
        session.removeListener(accountChanged);
        session.dataChanges.removeListener(changed);
        controller.dispose();
      });
      return controller;
    });

/// Display cache only. The database alone decides eligibility and charges games.
class DailyMatchChancesController extends ChangeNotifier
    with WidgetsBindingObserver {
  DailyMatchChancesController({required this.load}) {
    WidgetsBinding.instance.addObserver(this);
  }
  final Future<DailyMatchChances> Function() load;
  DailyMatchChances? value;
  bool failed = false;
  String? _account;
  bool _disposed = false, _active = true;
  int _generation = 0;
  Future<void>? _request;
  bool _refreshAgain = false;
  Timer? _reset, _retry, _poll;
  bool get canPlay =>
      value != null && value!.coins >= matchEntryCoins && !failed;

  void bindAccount(String? account) {
    if (_account == account) return;
    _account = account;
    _generation++;
    _request = null;
    _refreshAgain = false;
    _cancelTimers();
    value = null;
    failed = false;
    notifyListeners();
    if (account != null) unawaited(refresh());
  }

  Future<void> refresh({bool afterChange = false}) {
    if (_disposed || _account == null || !_active) return Future.value();
    if (_request != null) {
      // A response requested before match start may be stale. Queue one fresh
      // read after it rather than losing the committed match invalidation.
      if (afterChange) _refreshAgain = true;
      return _request!;
    }
    final generation = _generation;
    return _request ??= _fetch(generation).whenComplete(() {
      // An old account's late response must not clear a new account's request.
      if (!_disposed && generation == _generation) {
        _request = null;
        if (_refreshAgain) {
          _refreshAgain = false;
          unawaited(refresh());
        }
      }
    });
  }

  Future<void> _fetch(int generation) async {
    final elapsed = Stopwatch()..start();
    try {
      final next = await load();
      if (_disposed || generation != _generation) return;
      value = next;
      failed = false;
      _reset?.cancel();
      final delay = next.resetsAt.difference(next.serverNow) - elapsed.elapsed;
      if (_active) {
        _reset = Timer(
          delay > const Duration(milliseconds: 250)
              ? delay
              : const Duration(milliseconds: 250),
          () {
            value =
                null; // Never guess 100 locally at midnight: ask the server.
            notifyListeners();
            unawaited(refresh(afterChange: true));
          },
        );
      }
      if (_active) {
        _poll ??= Timer.periodic(
          const Duration(minutes: 1),
          (_) => unawaited(refresh()),
        );
      }
    } catch (_) {
      if (_disposed || generation != _generation) return;
      failed = true;
      _retry?.cancel();
      if (_active) {
        _retry = Timer(const Duration(seconds: 5), () => unawaited(refresh()));
      }
    }
    if (!_disposed && generation == _generation) notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (_active) {
      value = null;
      notifyListeners();
      unawaited(refresh(afterChange: true));
    } else {
      _cancelTimers();
    }
  }

  void _cancelTimers() {
    _reset?.cancel();
    _retry?.cancel();
    _poll?.cancel();
    _poll = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelTimers();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
