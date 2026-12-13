import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quiz_arena/core/audio/audio_controller.dart';
import 'package:quiz_arena/features/auth/data/session.dart';
import 'package:quiz_arena/features/auth/domain/models.dart';
import 'package:quiz_arena/features/chat/data/chat_repository.dart';
import 'package:quiz_arena/features/chat/presentation/chat_screen.dart';
import 'package:quiz_arena/main.dart';
import 'package:quiz_arena/shared/broadcast.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/fake_audio.dart';
import 'support/load_fonts.dart';

ChatMessage message(
  String id,
  String userId,
  String name,
  String body, [
  int minutesAgo = 5,
]) => ChatMessage(
  id: id,
  userId: userId,
  name: name,
  body: body,
  createdAt: DateTime.now()
      .toUtc()
      .subtract(Duration(minutes: minutesAgo))
      .toIso8601String(),
);

class FakeChat implements ChatRepository {
  FakeChat(
    this.session, {
    this.accepted = true,
    this.banned = false,
    this.mutedUntil,
    this.canModerate = false,
    List<ChatMessage>? messages,
  }) : stored =
           messages ??
           [
             message('m1', 'ananya', 'Ananya Nair', 'Good morning all', 40),
             message('m2', 'arjun', 'Arjun Menon', 'Reasoning was tough', 30),
             message('m3', 'preview', 'Alex Learner', 'I got 8/10 today', 9),
             message('m4', 'arjun', 'Arjun Menon', 'Well done!', 2),
           ];

  @override
  final SessionController session;
  bool accepted, banned, canModerate;
  DateTime? mutedUntil;
  final List<ChatMessage> stored;
  final blockedPeople = <String, String>{};
  final calls = <String>[];
  final sentIds = <String>[];
  Object? sendFailure;
  Completer<void>? holdSend;
  List<ChatReport> pendingReports = const [];
  List<ChatRestriction> people = const [];
  late ValueChanged<ChatMessage> live;
  late ValueChanged<String> liveDelete;
  late VoidCallback rejoin;
  bool listening = false;

  @override
  Future<ChatSnapshot> load({ChatMessage? before}) async => ChatSnapshot(
    rulesAccepted: accepted,
    banned: banned,
    mutedUntil: mutedUntil,
    canModerate: canModerate,
    blocked: {...blockedPeople},
    messages: [
      for (final m in stored)
        if (!blockedPeople.containsKey(m.userId)) m,
    ],
  );

  @override
  VoidCallback listen({
    required ValueChanged<ChatMessage> onMessage,
    required ValueChanged<String> onDeleted,
    required VoidCallback onReady,
  }) {
    live = onMessage;
    liveDelete = onDeleted;
    rejoin = onReady;
    listening = true;
    return () => listening = false;
  }

  @override
  Future<ChatMessage> send(String body, String id) async {
    sentIds.add(id);
    await holdSend?.future;
    if (sendFailure != null) throw sendFailure!;
    final sent = message(id, 'preview', 'Alex Learner', body, 0);
    stored.add(sent);
    return sent;
  }

  @override
  Future<void> acceptRules() async => accepted = true;
  @override
  Future<void> report(String messageId) async => calls.add('report $messageId');
  @override
  Future<void> block(String userId) async {
    calls.add('block $userId');
    blockedPeople[userId] = 'Arjun Menon';
  }

  @override
  Future<void> unblock(String userId) async {
    calls.add('unblock $userId');
    blockedPeople.remove(userId);
  }

  @override
  Future<void> delete(String messageId) async => calls.add('delete $messageId');
  @override
  Future<void> restrict(String userId, int? hours) async =>
      calls.add('restrict $userId $hours');
  @override
  Future<void> resolve(String messageId) async =>
      calls.add('resolve $messageId');
  @override
  Future<List<ChatReport>> reports() async => pendingReports;
  @override
  Future<List<ChatRestriction>> restricted() async => people;
}

SessionController preview([AdminRole role = AdminRole.student]) =>
    SessionController(null)
      ..enterPreview()
      ..role = role;

void size(WidgetTester tester, [Size value = const Size(390, 844)]) {
  tester.view.physicalSize = value;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

final shotKey = GlobalKey();

/// The whole app, opened on the Chat tab.
Future<void> openChat(
  WidgetTester tester,
  SessionController session,
  FakeChat chat,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWith((ref) => session),
        chatRepositoryProvider.overrideWithValue(chat),
        audioBackendProvider.overrideWith((ref) => FakeAudioBackend()),
      ],
      child: RepaintBoundary(key: shotKey, child: const SJLearningApp()),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(
      of: find.byType(NavigationBar),
      matching: find.text('Chat'),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> close(WidgetTester tester, SessionController session) async {
  await tester.pumpWidget(const SizedBox.shrink());
  session.dispose();
}

Future<void> shot(WidgetTester tester, String name) async {
  await tester.runAsync(() async {
    final image =
        await (shotKey.currentContext!.findRenderObject()
                as RenderRepaintBoundary)
            .toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ImageByteFormat.png);
    final file = File('build/chat-shots/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(data!.buffer.asUint8List());
    image.dispose();
  });
}

Future<void> type(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.pump();
}

void main() {
  setUpAll(loadAppFonts);

  test('A live broadcast is read whether or not it is wrapped', () {
    final row = {
      'id': 'a',
      'user_id': 'b',
      'name': 'C',
      'avatar_url': null,
      'body': 'hi',
      'created_at': '2026-12-13T10:00:00.123456+00:00',
    };
    for (final received in [
      row,
      {'event': 'message', 'type': 'broadcast', 'payload': row},
    ]) {
      final parsed = ChatMessage.tryParse(broadcastData(received))!;
      expect(parsed.body, 'hi');
      // Paging sends this back untouched.
      expect(parsed.createdAt, '2026-12-13T10:00:00.123456+00:00');
    }
    expect(ChatMessage.tryParse(const {'id': 'a'}), isNull);
    expect(
      newChatId(),
      matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab]')),
    );
  });

  testWidgets('The Chat tab shows messages and sends at once', (tester) async {
    size(tester);
    final session = preview();
    final chat = FakeChat(session);
    await openChat(tester, session, chat);
    expect(find.text('Good morning all'), findsOneWidget);
    expect(chat.listening, isTrue);
    chat.holdSend = Completer();
    await type(tester, 'Hello everyone');
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    expect(find.text('Hello everyone'), findsOneWidget);
    expect(find.text('Sending…'), findsOneWidget);
    // The live echo and the reply are the same bubble.
    chat.live(
      message(chat.sentIds.single, 'preview', 'Alex', 'Hello everyone', 0),
    );
    chat.holdSend!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Hello everyone'), findsOneWidget);
    expect(find.text('Sending…'), findsNothing);
    await shot(tester, '1-chat');
    // Leaving the tab stops listening.
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Home'),
      ),
    );
    await tester.pumpAndSettle();
    expect(chat.listening, isFalse);
    expect(tester.takeException(), isNull);
    await close(tester, session);
  });

  testWidgets('Chat in the dark theme', (tester) async {
    size(tester);
    final session = preview()..setTheme(ThemeMode.dark);
    await openChat(tester, session, FakeChat(session));
    await shot(tester, '5-chat-dark');
    expect(tester.takeException(), isNull);
    await close(tester, session);
  });

  testWidgets('A refused message stays in the box and retries with its id', (
    tester,
  ) async {
    size(tester);
    final session = preview();
    final chat = FakeChat(session)
      ..sendFailure = const PostgrestException(message: 'CHAT_NO_PHONES');
    await openChat(tester, session, chat);
    await type(tester, 'call 9876543210');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
    expect(find.text('Phone numbers are not allowed in chat.'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'call 9876543210',
    );
    chat.sendFailure = null;
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
    expect(chat.sentIds.toSet(), hasLength(1));
    await close(tester, session);
  });

  testWidgets('Rules must be accepted before the message box appears', (
    tester,
  ) async {
    size(tester);
    final session = preview();
    final chat = FakeChat(session, accepted: false);
    await openChat(tester, session, chat);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Good morning all'), findsOneWidget);
    await shot(tester, '2-rules');
    await tester.tap(find.text('I agree'));
    await tester.pumpAndSettle();
    expect(chat.accepted, isTrue);
    expect(find.byType(TextField), findsOneWidget);
    await close(tester, session);
  });

  testWidgets('Muted and banned people can read but not post', (tester) async {
    size(tester);
    for (final banned in [false, true]) {
      final session = preview();
      final chat = FakeChat(
        session,
        banned: banned,
        mutedUntil: banned
            ? null
            : DateTime.now().add(const Duration(hours: 1)),
      );
      await openChat(tester, session, chat);
      expect(find.byType(TextField), findsNothing);
      expect(
        find.textContaining(banned ? 'can’t post' : 'muted in chat until'),
        findsOneWidget,
      );
      expect(find.text('Good morning all'), findsOneWidget);
      await close(tester, session);
    }
  });

  testWidgets('Report hides a message and block hides a person, live too', (
    tester,
  ) async {
    size(tester);
    final session = preview();
    final chat = FakeChat(session);
    await openChat(tester, session, chat);
    await tester.longPress(find.text('Good morning all'));
    await tester.pumpAndSettle();
    expect(find.text('Delete message'), findsNothing);
    await tester.tap(find.text('Report message'));
    await tester.pumpAndSettle();
    expect(chat.calls, ['report m1']);
    expect(find.text('Good morning all'), findsNothing);
    // A refetch must not bring it back.
    chat.rejoin();
    await tester.pumpAndSettle();
    expect(find.text('Good morning all'), findsNothing);

    await tester.longPress(find.text('Well done!'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Block Arjun Menon'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Block'));
    await tester.pumpAndSettle();
    expect(find.text('Well done!'), findsNothing);
    expect(find.text('Reasoning was tough'), findsNothing);
    chat.live(message('m9', 'arjun', 'Arjun Menon', 'Still here', 0));
    await tester.pumpAndSettle();
    expect(find.text('Still here'), findsNothing);

    await tester.tap(find.byTooltip('Chat options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Blocked people'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unblock'));
    await tester.pumpAndSettle();
    expect(chat.calls.last, 'unblock arjun');
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('Well done!'), findsOneWidget);
    await close(tester, session);
  });

  testWidgets('New and deleted messages arrive without a refresh', (
    tester,
  ) async {
    size(tester);
    final session = preview();
    final chat = FakeChat(session);
    await openChat(tester, session, chat);
    chat.live(message('m8', 'ananya', 'Ananya Nair', 'Anyone for 1v1?', 0));
    await tester.pump();
    expect(find.text('Anyone for 1v1?'), findsOneWidget);
    chat.liveDelete('m8');
    await tester.pump();
    expect(find.text('Anyone for 1v1?'), findsNothing);
    // Own messages offer nothing to a student.
    await tester.longPress(find.text('I got 8/10 today'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    await close(tester, session);
  });

  testWidgets('An editor can delete, mute and ban from a message', (
    tester,
  ) async {
    size(tester);
    final session = preview(AdminRole.editor);
    final chat = FakeChat(session, canModerate: true);
    await openChat(tester, session, chat);
    expect(tester.takeException(), isNull);
    await tester.longPress(find.text('Good morning all'));
    await tester.pumpAndSettle();
    await shot(tester, '3-admin-menu');
    await tester.tap(find.text('Mute for 1 day'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Good morning all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ban from chat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ban'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Good morning all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete message'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(chat.calls, [
      'restrict ananya 24',
      'restrict ananya null',
      'delete m1',
    ]);
    expect(find.text('Good morning all'), findsNothing);
    await close(tester, session);
  });

  testWidgets('Reports: viewers read, editors act', (tester) async {
    size(tester);
    for (final editor in [false, true]) {
      final session = preview(editor ? AdminRole.editor : AdminRole.viewer);
      final chat = FakeChat(session, canModerate: editor)
        ..pendingReports = const [
          ChatReport(
            messageId: 'm2',
            userId: 'arjun',
            name: 'Arjun Menon',
            body: 'This is a rude message',
            reports: 2,
            stillVisible: true,
            restricted: false,
          ),
        ]
        ..people = const [ChatRestriction(userId: 'devika', name: 'Devika Das')];
      await openChat(tester, session, chat);
      await tester.tap(find.byTooltip('Reported messages'));
      await tester.pumpAndSettle();
      expect(find.text('This is a rude message'), findsOneWidget);
      expect(find.text('2 reports'), findsOneWidget);
      expect(find.text('Ban'), editor ? findsOneWidget : findsNothing);
      expect(find.text('Banned from chat'), findsOneWidget);
      expect(find.text('Lift'), editor ? findsOneWidget : findsNothing);
      if (editor) {
        await shot(tester, '4-reports');
        await tester.tap(find.text('Mute 1 day'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Close report'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Lift'));
        await tester.pumpAndSettle();
        expect(chat.calls, [
          'restrict arjun 24',
          'resolve m2',
          'restrict devika 0',
        ]);
      }
      expect(tester.takeException(), isNull);
      await close(tester, session);
    }
  });

  testWidgets('The message box stays above the keyboard on a small phone', (
    tester,
  ) async {
    size(tester, const Size(360, 640));
    final session = preview(AdminRole.superAdmin);
    final chat = FakeChat(session);
    await openChat(tester, session, chat);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await type(tester, 'typing with the keyboard open ' * 4);
    expect(
      tester.getRect(find.byTooltip('Send')).bottom,
      lessThanOrEqualTo(340),
    );
    expect(find.byType(ChatScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester, session);
  });
}
