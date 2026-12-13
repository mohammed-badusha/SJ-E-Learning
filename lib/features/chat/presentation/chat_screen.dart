import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/theme.dart';
import '../../../shared/player_avatar.dart';
import '../../../shared/widgets.dart';
import '../../auth/data/session.dart';
import '../data/chat_repository.dart';

const chatRules = [
  'Be respectful. No abuse, bullying or hate.',
  'Text and emoji only. No links or phone numbers.',
  'Messages disappear after 1 day.',
  'Report or block anyone who breaks these rules.',
  'Admins can delete messages and mute or ban people.',
];

enum _Action {
  report,
  block,
  delete,
  muteHour,
  muteDay,
  muteWeek,
  ban,
  lift,
}

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});
  @override
  ConsumerState<ChatScreen> createState() => _ChatState();
}

class _ChatState extends ConsumerState<ChatScreen>
    with WidgetsBindingObserver {
  late final ChatRepository repository;
  late final VoidCallback stopListening;
  final input = TextEditingController();

  /// Messages by id, so a live copy and a fetched copy are one bubble.
  final messages = <String, ChatMessage>{};

  /// Deleted or reported while open. A slower fetch must not bring them back.
  final gone = <String>{};

  /// Arrived live since the running fetch began.
  final arrived = <String>{};

  ChatSnapshot? chat;
  Map<String, String> blocked = {};
  Object? failure;
  bool loading = false,
      reloadAgain = false,
      hasEarlier = false,
      loadingEarlier = false,
      agreeing = false;

  /// A message that failed keeps its id, so sending it again can't post twice.
  (String, String)? unsent;

  String? get me => ref.read(sessionProvider).profile?.id;

  @override
  void initState() {
    super.initState();
    repository = ref.read(chatRepositoryProvider);
    WidgetsBinding.instance.addObserver(this);
    stopListening = repository.listen(
      onMessage: (message) {
        if (!mounted || blocked.containsKey(message.userId)) return;
        setState(() {
          arrived.add(message.id);
          messages[message.id] = message;
        });
      },
      onDeleted: (id) {
        if (mounted) setState(() => remove(id));
      },
      onReady: () => unawaited(reload()),
    );
    unawaited(reload());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(reload());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    stopListening();
    input.dispose();
    super.dispose();
  }

  void remove(String id) {
    gone.add(id);
    messages.remove(id);
  }

  Future<void> reload() async {
    if (loading) {
      reloadAgain = true;
      return;
    }
    loading = true;
    arrived.clear();
    try {
      final next = await repository.load();
      if (!mounted) return;
      setState(() {
        chat = next;
        blocked = {...next.blocked};
        failure = null;
        final fetched = {for (final m in next.messages) m.id};
        final full = next.messages.length >= chatPageSize;
        final oldest = next.messages.firstOrNull?.time;
        // Drop what the database no longer has, but keep earlier pages,
        // unsent bubbles and anything that just arrived.
        messages.removeWhere(
          (id, m) =>
              !m.pending &&
              !fetched.contains(id) &&
              !arrived.contains(id) &&
              (!full || !m.time.isBefore(oldest!)),
        );
        for (final m in next.messages) {
          if (!gone.contains(m.id)) messages[m.id] = m;
        }
        if (!full) hasEarlier = false;
        if (full && messages.length <= chatPageSize) hasEarlier = true;
      });
    } catch (e) {
      if (mounted) setState(() => failure = e);
    } finally {
      loading = false;
      if (reloadAgain && mounted) {
        reloadAgain = false;
        unawaited(reload());
      }
    }
  }

  List<ChatMessage> visible() {
    final dayAgo = DateTime.now().subtract(const Duration(days: 1));
    return messages.values
        .where((m) => m.time.isAfter(dayAgo) && !blocked.containsKey(m.userId))
        .toList()
      ..sort((a, b) {
        final byTime = a.time.compareTo(b.time);
        return byTime != 0 ? byTime : a.id.compareTo(b.id);
      });
  }

  Future<void> loadEarlier() async {
    final oldest = visible().where((m) => !m.pending).firstOrNull;
    if (oldest == null || loadingEarlier) return;
    setState(() => loadingEarlier = true);
    try {
      final page = await repository.load(before: oldest);
      if (!mounted) return;
      setState(() {
        for (final m in page.messages) {
          if (!gone.contains(m.id)) messages[m.id] = m;
        }
        hasEarlier = page.messages.length >= chatPageSize;
      });
    } catch (e) {
      if (mounted) showMessage(context, chatErrorMessage(e));
    } finally {
      if (mounted) setState(() => loadingEarlier = false);
    }
  }

  Future<void> send() async {
    final body = input.text.trim();
    if (body.isEmpty) return;
    if (body.runes.length > chatMaxLength) {
      showMessage(context, chatErrorMessage('CHAT_INVALID'));
      return;
    }
    final id = unsent?.$2 == body ? unsent!.$1 : newChatId();
    unsent = null;
    final profile = ref.read(sessionProvider).profile;
    setState(() {
      input.clear();
      messages[id] = ChatMessage(
        id: id,
        userId: profile?.id ?? '',
        name: profile?.fullName ?? '',
        body: body,
        createdAt: DateTime.now().toUtc().toIso8601String(),
        pending: true,
      );
    });
    try {
      final stored = await repository.send(body, id);
      if (!mounted) return;
      setState(() {
        arrived.add(id);
        if (!gone.contains(id)) messages[id] = stored;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        // The live echo proves it was stored even if the reply was lost.
        if (messages[id]?.pending != true) return;
        messages.remove(id);
        unsent = (id, body);
        input.text = input.text.isEmpty ? body : '$body\n${input.text}';
        showMessage(context, chatErrorMessage(e));
      });
      if ('$e'.contains('CHAT_MUTED') || '$e'.contains('CHAT_RULES')) {
        unawaited(reload());
      }
    }
  }

  Future<void> agree() async {
    setState(() => agreeing = true);
    try {
      await repository.acceptRules();
      if (!mounted) return;
      final old = chat!;
      setState(
        () => chat = ChatSnapshot(
          rulesAccepted: true,
          banned: old.banned,
          mutedUntil: old.mutedUntil,
          canModerate: old.canModerate,
        ),
      );
      await reload();
    } catch (e) {
      if (mounted) showMessage(context, chatErrorMessage(e));
    } finally {
      if (mounted) setState(() => agreeing = false);
    }
  }

  Future<bool> confirm(String title, String detail, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(detail),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(yes),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> openActions(ChatMessage message) async {
    final mine = message.userId == me;
    final moderator = chat?.canModerate == true;
    if (message.pending || (mine && !moderator)) return;
    final name = message.name;
    final action = await showModalBottomSheet<_Action>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      builder: (sheet) {
        // Pop with the sheet's own context; the screen's would leave the tab.
        Widget option(_Action action, IconData icon, String label) => ListTile(
          leading: Icon(icon),
          title: Text(label),
          onTap: () => Navigator.pop(sheet, action),
        );
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!mine) ...[
                  option(_Action.report, Icons.flag_outlined, 'Report message'),
                  option(_Action.block, Icons.block_rounded, 'Block $name'),
                ],
                if (moderator) ...[
                  if (!mine) const Divider(height: 1),
                  option(
                    _Action.delete,
                    Icons.delete_outline_rounded,
                    'Delete message',
                  ),
                  if (!mine) ...[
                    option(
                      _Action.muteHour,
                      Icons.timer_outlined,
                      'Mute for 1 hour',
                    ),
                    option(
                      _Action.muteDay,
                      Icons.volume_off_outlined,
                      'Mute for 1 day',
                    ),
                    option(
                      _Action.muteWeek,
                      Icons.event_busy_outlined,
                      'Mute for 7 days',
                    ),
                    option(_Action.ban, Icons.gavel_rounded, 'Ban from chat'),
                    option(
                      _Action.lift,
                      Icons.lock_open_rounded,
                      'Lift mute or ban',
                    ),
                  ],
                ],
              ],
            ),
          ),
        );
      },
    );
    if (action == null || !mounted) return;
    try {
      switch (action) {
        case _Action.report:
          await repository.report(message.id);
          if (!mounted) return;
          setState(() => remove(message.id));
          showMessage(context, 'Reported. An admin will check it.');
        case _Action.block:
          if (!await confirm(
            'Block $name?',
            'You won’t see their messages. You can unblock them later from '
                'the chat menu.',
            'Block',
          )) {
            return;
          }
          await repository.block(message.userId);
          if (!mounted) return;
          setState(() => blocked = {...blocked, message.userId: name});
          showMessage(context, '$name is blocked.');
        case _Action.delete:
          if (!await confirm(
            'Delete this message?',
            'It is removed for everyone.',
            'Delete',
          )) {
            return;
          }
          await repository.delete(message.id);
          if (mounted) setState(() => remove(message.id));
        case _Action.ban:
          if (!await confirm(
            'Ban $name from chat?',
            'They can still read and use the rest of the app.',
            'Ban',
          )) {
            return;
          }
          await repository.restrict(message.userId, null);
          if (mounted) showMessage(context, '$name is banned from chat.');
        case _Action.muteHour:
          await mute(message, 1, '1 hour');
        case _Action.muteDay:
          await mute(message, 24, '1 day');
        case _Action.muteWeek:
          await mute(message, 168, '7 days');
        case _Action.lift:
          await repository.restrict(message.userId, 0);
          if (mounted) showMessage(context, '$name can post again.');
      }
    } catch (e) {
      if (mounted) showMessage(context, chatErrorMessage(e));
    }
  }

  Future<void> mute(ChatMessage message, int hours, String label) async {
    await repository.restrict(message.userId, hours);
    if (mounted) showMessage(context, '${message.name} is muted for $label.');
  }

  Future<void> showBlocked() async {
    await showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      builder: (context) => SafeArea(
        child: StatefulBuilder(
          builder: (context, refresh) => blocked.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('You haven’t blocked anyone.'),
                )
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final entry in blocked.entries)
                      ListTile(
                        title: Text(entry.value),
                        trailing: TextButton(
                          onPressed: () async {
                            try {
                              await repository.unblock(entry.key);
                            } catch (e) {
                              if (mounted) {
                                showMessage(
                                  this.context,
                                  chatErrorMessage(e),
                                );
                              }
                              return;
                            }
                            if (!mounted) return;
                            setState(
                              () => blocked = {...blocked}..remove(entry.key),
                            );
                            if (context.mounted) refresh(() {});
                            unawaited(reload());
                          },
                          child: const Text('Unblock'),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }

  void showRules() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Chat rules'),
      content: const SingleChildScrollView(child: _Rules()),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final shown = visible();
    return Scaffold(
      appBar: ArenaBar(
        title: const Text('Chat'),
        actions: [
          if (session.role.isAdmin)
            IconButton(
              tooltip: 'Reported messages',
              onPressed: () => context.push('/admin/chat'),
              icon: const Icon(Icons.flag_outlined),
            ),
          PopupMenuButton<String>(
            tooltip: 'Chat options',
            onSelected: (value) =>
                value == 'blocked' ? showBlocked() : showRules(),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'blocked', child: Text('Blocked people')),
              PopupMenuItem(value: 'rules', child: Text('Chat rules')),
            ],
          ),
        ],
      ),
      body: PageBody(
        maxWidth: 800,
        child: chat == null
            ? failure == null
                  ? const Center(child: CircularProgressIndicator())
                  : EmptyState(
                      icon: Icons.wifi_off_rounded,
                      title: 'Chat didn’t load',
                      message: chatErrorMessage(failure!),
                      action: TextButton(
                        onPressed: reload,
                        child: const Text('Try again'),
                      ),
                    )
            : Column(
                children: [
                  Expanded(child: messageList(shown)),
                  bottom(context),
                ],
              ),
      ),
    );
  }

  Widget messageList(List<ChatMessage> shown) {
    if (shown.isEmpty) {
      return const EmptyState(
        icon: Icons.forum_outlined,
        title: 'No messages yet',
        message: 'Say hello to your fellow students.',
      );
    }
    final canModerate = chat!.canModerate;
    return ListView.builder(
      reverse: true,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      itemCount: shown.length + (hasEarlier ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == shown.length) {
          return Center(
            child: TextButton(
              onPressed: loadingEarlier ? null : loadEarlier,
              child: Text(
                loadingEarlier ? 'Loading…' : 'Show earlier messages',
              ),
            ),
          );
        }
        final message = shown[shown.length - 1 - index];
        final mine = message.userId == me;
        return _Bubble(
          key: ValueKey(message.id),
          message: message,
          mine: mine,
          onActions: message.pending || (mine && !canModerate)
              ? null
              : () => openActions(message),
        );
      },
    );
  }

  Widget bottom(BuildContext context) {
    final state = chat!;
    final muted = state.mutedUntil;
    if (state.banned) {
      return const _Notice(
        'You can’t post in chat. You can still read messages.',
      );
    }
    if (muted != null && muted.isAfter(DateTime.now())) {
      return _Notice(
        'You’re muted in chat until '
        '${DateFormat('d MMM, h:mm a').format(muted.toLocal())}.',
      );
    }
    if (!state.rulesAccepted) {
      return _Panel(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .5,
          ),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Before you post',
                  style: context.type.titleMedium,
                ),
                const SizedBox(height: 8),
                const _Rules(),
                const SizedBox(height: 12),
                PrimaryButton(
                  label: 'I agree',
                  busy: agreeing,
                  onPressed: agree,
                ),
              ],
            ),
          ),
        ),
      );
    }
    return _Panel(
      child: ValueListenableBuilder(
        valueListenable: input,
        builder: (context, value, _) {
          final left = chatMaxLength - value.text.trim().runes.length;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: input,
                  minLines: 1,
                  maxLines: 4,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(
                    hintText: 'Message everyone',
                    counterText: left <= 50 ? '$left left' : null,
                    errorText: left < 0 ? 'Too long' : null,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                tooltip: 'Send',
                onPressed: value.text.trim().isEmpty || left < 0 ? null : send,
                icon: const Icon(Icons.send_rounded),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Rules extends StatelessWidget {
  const _Rules();
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final rule in chatRules)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('•  '),
              Expanded(child: Text(rule)),
            ],
          ),
        ),
    ],
  );
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      border: Border(
        top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
      ),
    ),
    child: child,
  );
}

class _Notice extends StatelessWidget {
  const _Notice(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => _Panel(
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(color: context.tokens.muted),
    ),
  );
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    super.key,
    required this.message,
    required this.mine,
    this.onActions,
  });
  final ChatMessage message;
  final bool mine;
  final VoidCallback? onActions;

  String get sentAt {
    final at = message.time.toLocal();
    final now = DateTime.now();
    final today =
        at.year == now.year && at.month == now.month && at.day == now.day;
    final clock = DateFormat('h:mm a').format(at);
    return today ? clock : 'Yesterday, $clock';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bubble = GestureDetector(
      onLongPress: onActions,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          color: mine ? scheme.primaryContainer : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!mine)
              Text(
                message.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.type.labelLarge,
              ),
            Text(
              message.body,
              style: mine ? TextStyle(color: scheme.onPrimaryContainer) : null,
            ),
            const SizedBox(height: 2),
            Text(
              message.pending ? 'Sending…' : sentAt,
              style: context.type.labelSmall?.copyWith(
                color: mine ? scheme.onPrimaryContainer : context.tokens.muted,
              ),
            ),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: mine
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (mine)
            const SizedBox(width: 56)
          else ...[
            PlayerAvatar(
              name: message.name,
              reference: message.avatarUrl,
              size: 32,
            ),
            const SizedBox(width: 8),
          ],
          Flexible(child: bubble),
          if (!mine)
            IconButton(
              tooltip: 'Report or block',
              visualDensity: VisualDensity.compact,
              onPressed: onActions,
              icon: Icon(Icons.more_vert, size: 18, color: context.tokens.muted),
            ),
        ],
      ),
    );
  }
}
