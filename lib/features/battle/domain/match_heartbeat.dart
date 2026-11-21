import 'dart:math';

/// How often a player pings the server during a battle. Realtime broadcasts
/// drive normal play; this only keeps the presence lease alive and recovers a
/// missed event. The server treats a player as connected for 10 seconds and
/// forfeits after 40, so a backgrounded or briefly offline phone keeps its seat.
const matchHeartbeatInterval = Duration(seconds: 4);

/// Identifies this app launch to the server so a second device cannot take
/// over a live seat. It carries no personal data.
final String matchDeviceId = _newDeviceId();

String _newDeviceId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

/// Estimates the server clock offset once, then keeps the most trustworthy
/// sample: the one with the shortest round trip, where network delay distorts
/// the estimate least. A slow phone therefore cannot drift the countdown.
class ClockSync {
  ClockSync({this.maxAge = const Duration(seconds: 60)});
  final Duration maxAge;
  Duration offset = Duration.zero;
  Duration? _bestRoundTrip;
  DateTime? _sampledAt;

  /// [sentAt] and [receivedAt] are local times around the request;
  /// [serverNow] is the timestamp the server returned.
  void sample(DateTime sentAt, DateTime receivedAt, DateTime serverNow) {
    final roundTrip = receivedAt.difference(sentAt);
    final stale =
        _sampledAt == null || receivedAt.difference(_sampledAt!) > maxAge;
    if (!stale && roundTrip >= _bestRoundTrip!) return;
    _bestRoundTrip = roundTrip;
    _sampledAt = receivedAt;
    offset = serverNow.difference(
      sentAt.add(Duration(microseconds: roundTrip.inMicroseconds ~/ 2)),
    );
  }
}

/// An answer the player already tapped that the server has not confirmed yet.
/// It is resent until the server accepts it or the round moves on, and the
/// server treats repeats as idempotent, so a flaky network never loses it.
class PendingAnswer {
  const PendingAnswer(this.questionIndex, this.optionId);
  final int questionIndex;
  final String optionId;
}

/// Server error codes that mean an answer can never be accepted.
bool answerIsFinal(Object error) {
  final text = error.toString();
  return text.contains('TIME_UP') ||
      text.contains('INVALID_OPTION') ||
      text.contains('MATCH_NOT_FOUND');
}

bool isDeviceConflict(Object error) =>
    error.toString().contains('DEVICE_CONFLICT');

/// Whether a lightweight heartbeat revealed state that a missed broadcast
/// would otherwise leave stale on screen.
bool matchHeartbeatNeedsRefresh(
  Map<String, dynamic> heartbeat,
  Map<String, dynamic>? state,
  String ownPlayerId,
) {
  if (state == null) return true;
  if (heartbeat['status'] != state['status'] ||
      heartbeat['phase'] != state['phase'] ||
      heartbeat['question_index'] != state['question_index'] ||
      heartbeat['answered_count'] != (state['answered'] as List?)?.length) {
    return true;
  }
  final players = state['players'];
  if (players is! List) return true;
  for (final player in players) {
    if (player is Map && player['id'] != ownPlayerId) {
      return heartbeat['opponent_connected'] != player['connected'];
    }
  }
  return true;
}
