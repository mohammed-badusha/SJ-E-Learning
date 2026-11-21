import 'package:flutter_test/flutter_test.dart';
import 'package:quiz_arena/features/battle/domain/match_heartbeat.dart';

void main() {
  final state = <String, dynamic>{
    'status': 'in_progress',
    'phase': 'question',
    'question_index': 1,
    'answered': ['me'],
    'players': [
      {'id': 'me', 'connected': true},
      {'id': 'rival', 'connected': true},
    ],
  };
  final heartbeat = <String, dynamic>{
    'status': 'in_progress',
    'phase': 'question',
    'question_index': 1,
    'answered_count': 1,
    'opponent_connected': true,
  };

  test('Quiet heartbeat avoids a full match-state download', () {
    expect(matchHeartbeatNeedsRefresh(heartbeat, state, 'me'), isFalse);
  });

  test(
    'Fallback catches missed round, answer, disconnect and finish events',
    () {
      expect(matchHeartbeatNeedsRefresh(heartbeat, null, 'me'), isTrue);
      for (final changed in [
        {...heartbeat, 'phase': 'result'},
        {...heartbeat, 'question_index': 2},
        {...heartbeat, 'answered_count': 2},
        {...heartbeat, 'opponent_connected': false},
        {...heartbeat, 'status': 'completed'},
      ]) {
        expect(matchHeartbeatNeedsRefresh(changed, state, 'me'), isTrue);
      }
    },
  );

  test('Clock sync keeps the sample with the shortest round trip', () {
    final sync = ClockSync();
    final t0 = DateTime.utc(2026, 1, 1, 12);
    // Slow first sample: 800 ms round trip, server clock reads 1 s ahead.
    sync.sample(
      t0,
      t0.add(const Duration(milliseconds: 800)),
      t0.add(const Duration(milliseconds: 1400)),
    );
    // Fast sample: 40 ms round trip, server clock is exactly 1 s ahead.
    final t1 = t0.add(const Duration(seconds: 5));
    sync.sample(
      t1,
      t1.add(const Duration(milliseconds: 40)),
      t1.add(const Duration(milliseconds: 1020)),
    );
    expect(sync.offset, const Duration(seconds: 1));
    // A later, slower sample must not replace the better one.
    final t2 = t0.add(const Duration(seconds: 10));
    sync.sample(
      t2,
      t2.add(const Duration(milliseconds: 600)),
      t2.add(const Duration(milliseconds: 3300)),
    );
    expect(sync.offset, const Duration(seconds: 1));
  });

  test('Clock sync accepts a slower sample once the best one is stale', () {
    final sync = ClockSync(maxAge: const Duration(seconds: 30));
    final t0 = DateTime.utc(2026, 1, 1, 12);
    sync.sample(
      t0,
      t0.add(const Duration(milliseconds: 40)),
      t0.add(const Duration(milliseconds: 1020)),
    );
    final later = t0.add(const Duration(minutes: 2));
    sync.sample(
      later,
      later.add(const Duration(milliseconds: 200)),
      later.add(const Duration(milliseconds: 2100)),
    );
    expect(sync.offset, const Duration(seconds: 2));
  });

  test('Only permanent server errors discard a pending answer', () {
    expect(answerIsFinal(Exception('P0001 TIME_UP')), isTrue);
    expect(answerIsFinal(Exception('INVALID_OPTION')), isTrue);
    expect(answerIsFinal(Exception('SocketException: offline')), isFalse);
    expect(isDeviceConflict(Exception('DEVICE_CONFLICT')), isTrue);
    expect(matchDeviceId.length, 32);
  });
}
