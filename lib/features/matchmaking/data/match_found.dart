import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../shared/broadcast.dart';

/// Opens the match as soon as the server announces it, without waiting for the
/// next queue check.
RealtimeChannel listenForMatch(
  RealtimeChannel channel,
  ValueChanged<String> open,
) => channel.onBroadcast(
  event: 'match_found',
  callback: (received) {
    final id = broadcastData(received)['match_id'];
    if (id is String) open(id);
  },
);
