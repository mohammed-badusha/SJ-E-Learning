import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../shared/broadcast.dart';
import '../../auth/data/session.dart';

/// Longest message the database accepts, counted in code points.
const chatMaxLength = 300;

/// The database returns at most this many messages at a time.
const chatPageSize = 100;

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.userId,
    required this.name,
    required this.body,
    required this.createdAt,
    this.avatarUrl,
    this.pending = false,
  });

  static ChatMessage? tryParse(Object? json) {
    if (json
        case {
          'id': final String id,
          'user_id': final String userId,
          'body': final String body,
          'created_at': final String createdAt,
        }
        when DateTime.tryParse(createdAt) != null) {
      return ChatMessage(
        id: id,
        userId: userId,
        name: (json as Map)['name'] as String? ?? '',
        avatarUrl: json['avatar_url'] as String?,
        body: body,
        createdAt: createdAt,
      );
    }
    return null;
  }

  final String id, userId, name, body;
  final String? avatarUrl;

  /// Kept exactly as sent, so paging never loses microseconds.
  final String createdAt;

  /// Shown at once while the database is still storing it.
  final bool pending;

  DateTime get time => DateTime.parse(createdAt);
}

class ChatSnapshot {
  const ChatSnapshot({
    this.rulesAccepted = false,
    this.banned = false,
    this.mutedUntil,
    this.canModerate = false,
    this.blocked = const {},
    this.messages = const [],
  });

  factory ChatSnapshot.fromJson(Map<String, dynamic> json) => ChatSnapshot(
    rulesAccepted: json['rules_accepted'] == true,
    banned: json['banned'] == true,
    mutedUntil: DateTime.tryParse(json['muted_until'] as String? ?? ''),
    canModerate: json['can_moderate'] == true,
    blocked: {
      for (final row in json['blocked'] as List? ?? const [])
        (row as Map)['user_id'] as String: row['name'] as String? ?? '',
    },
    messages: [
      for (final row in json['messages'] as List? ?? const [])
        ?ChatMessage.tryParse(row),
    ],
  );

  final bool rulesAccepted, banned, canModerate;
  final DateTime? mutedUntil;

  /// People this player blocked, as id to name.
  final Map<String, String> blocked;

  /// Oldest first.
  final List<ChatMessage> messages;
}

class ChatReport {
  const ChatReport({
    required this.messageId,
    required this.userId,
    required this.name,
    required this.body,
    required this.reports,
    required this.stillVisible,
    required this.restricted,
  });

  factory ChatReport.fromJson(Map<String, dynamic> json) => ChatReport(
    messageId: json['message_id'] as String,
    userId: json['user_id'] as String,
    name: json['name'] as String? ?? '',
    body: json['body'] as String? ?? '',
    reports: (json['reports'] as num?)?.toInt() ?? 1,
    stillVisible: json['still_visible'] == true,
    restricted: json['restricted'] == true,
  );

  final String messageId, userId, name, body;
  final int reports;
  final bool stillVisible, restricted;
}

/// Someone who can't post. [mutedUntil] is null for a chat ban.
class ChatRestriction {
  const ChatRestriction({
    required this.userId,
    required this.name,
    this.mutedUntil,
  });
  final String userId, name;
  final DateTime? mutedUntil;
}

String newChatId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// The database names each refusal; this turns it into plain words.
String chatErrorMessage(Object error) {
  final code = error is PostgrestException ? error.message : '$error';
  if (code.contains('CHAT_NO_LINKS')) return 'Links are not allowed in chat.';
  if (code.contains('CHAT_NO_PHONES')) {
    return 'Phone numbers are not allowed in chat.';
  }
  if (code.contains('CHAT_MUTED')) return 'You can’t post in chat right now.';
  if (code.contains('CHAT_RULES_REQUIRED')) {
    return 'Please agree to the chat rules first.';
  }
  if (code.contains('CHAT_INVALID')) {
    return 'That message can’t be sent. Use up to $chatMaxLength characters.';
  }
  if (code.contains('CHAT_MESSAGE_GONE')) return 'That message is already gone.';
  if (code.contains('ADMIN_REQUIRED')) return 'Only an admin can do that.';
  return 'Couldn’t reach chat. Check your connection and try again.';
}

final chatRepositoryProvider = Provider(
  (ref) => ChatRepository(ref.read(sessionProvider)),
);

/// Nothing is stored on the phone. Messages arrive live and live for one day.
class ChatRepository {
  ChatRepository(this.session);
  final SessionController session;

  bool get _local => session.preview || session.client == null;

  Future<ChatSnapshot> load({ChatMessage? before}) async {
    if (_local) {
      return ChatSnapshot(
        rulesAccepted: true,
        messages: before == null ? previewChat() : const [],
      );
    }
    final json = await session.client!.rpc(
      'get_chat',
      params: {'before_at': before?.createdAt, 'before_id': before?.id},
    );
    return ChatSnapshot.fromJson(Map<String, dynamic>.from(json as Map));
  }

  Future<void> acceptRules() => _call('accept_chat_rules');

  Future<ChatMessage> send(String body, String id) async {
    if (_local) {
      return ChatMessage(
        id: id,
        userId: session.profile?.id ?? 'preview',
        name: session.profile?.fullName ?? 'Alex Learner',
        body: body,
        createdAt: DateTime.now().toUtc().toIso8601String(),
      );
    }
    final json = await session.client!.rpc(
      'send_chat_message',
      params: {'message': body, 'client_id': id},
    );
    return ChatMessage.tryParse(json)!;
  }

  Future<void> report(String messageId) =>
      _call('report_chat_message', {'message': messageId});
  Future<void> block(String userId) =>
      _call('block_chat_user', {'target': userId});
  Future<void> unblock(String userId) =>
      _call('unblock_chat_user', {'target': userId});
  Future<void> delete(String messageId) =>
      _call('admin_delete_chat_message', {'message': messageId});

  /// [hours] null bans from chat, 0 lifts a mute or ban, otherwise mutes.
  Future<void> restrict(String userId, int? hours) =>
      _call('admin_restrict_chat_user', {'target': userId, 'hours': hours});
  Future<void> resolve(String messageId) =>
      _call('admin_resolve_chat_report', {'message': messageId});

  Future<List<ChatReport>> reports() async {
    if (_local) return const [];
    final rows = await session.client!.rpc('admin_chat_reports') as List;
    return [
      for (final row in rows)
        ChatReport.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  Future<List<ChatRestriction>> restricted() async {
    if (_local) return const [];
    final rows = await session.client!.rpc('admin_chat_restricted') as List;
    return [
      for (final row in rows)
        ChatRestriction(
          userId: (row as Map)['user_id'] as String,
          name: row['name'] as String? ?? '',
          mutedUntil: DateTime.tryParse(row['muted_until'] as String? ?? ''),
        ),
    ];
  }

  Future<void> _call(String function, [Map<String, dynamic>? params]) async {
    if (_local) return;
    await session.client!.rpc(function, params: params);
  }

  /// Listens while the chat tab is open. [onReady] runs on every join and
  /// rejoin, so anything sent while disconnected can be fetched again.
  VoidCallback listen({
    required ValueChanged<ChatMessage> onMessage,
    required ValueChanged<String> onDeleted,
    required VoidCallback onReady,
  }) {
    if (_local) return () {};
    final client = session.client!;
    final channel = client.channel(
      'chat:global',
      opts: const RealtimeChannelConfig(private: true),
    );
    channel
        .onBroadcast(
          event: 'message',
          callback: (received) {
            final message = ChatMessage.tryParse(broadcastData(received));
            if (message != null) onMessage(message);
          },
        )
        .onBroadcast(
          event: 'deleted',
          callback: (received) {
            final id = broadcastData(received)['id'];
            if (id is String) onDeleted(id);
          },
        )
        .subscribe((status, _) {
          if (status == RealtimeSubscribeStatus.subscribed) onReady();
        });
    return () => client.removeChannel(channel);
  }
}

/// Sample conversation shown only in the labelled local preview.
List<ChatMessage> previewChat() {
  final now = DateTime.now().toUtc();
  return [
    for (final (index, (user, name, body, minutes)) in const [
      ('one', 'Ananya Nair', 'Good morning all 👋 Who is doing today’s quiz?', 42),
      ('two', 'Arjun Menon', 'Me. The reasoning set was tough today.', 39),
      ('three', 'Meera Iyer', 'Any tip for percentage questions?', 21),
      ('two', 'Arjun Menon', 'Learn the fraction table first. 12.5% = 1/8', 18),
      ('preview', 'Alex Learner', 'I got 8/10 in maths 🎉', 6),
      ('one', 'Ananya Nair', 'Well done! 1v1 anyone?', 2),
    ].indexed)
      ChatMessage(
        id: 'sample-$index',
        userId: user,
        name: name,
        body: body,
        createdAt: now.subtract(Duration(minutes: minutes)).toIso8601String(),
      ),
  ];
}
