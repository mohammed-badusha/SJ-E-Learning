import 'package:flutter_test/flutter_test.dart';
import 'package:quiz_arena/features/matchmaking/data/match_found.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('A live match notice opens the match straight away', () {
    final client = RealtimeClient('ws://localhost');
    final opened = <String>[];
    final channel = listenForMatch(client.channel('user:abc'), opened.add);
    // What the server's realtime.send arrives as inside the app.
    // ignore: invalid_use_of_internal_member
    channel.trigger('broadcast', <String, dynamic>{
      'type': 'broadcast',
      'event': 'match_found',
      'payload': {'match_id': 'match-1', 'id': 'notice-1'},
    });
    expect(opened, ['match-1']);
  });
}
