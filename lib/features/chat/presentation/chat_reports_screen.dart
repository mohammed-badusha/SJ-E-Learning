import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/theme.dart';
import '../../../shared/widgets.dart';
import '../data/chat_repository.dart';

/// Reported chat messages and who can't post. Every admin can read them; only editors can act.
class ChatReportsScreen extends ConsumerStatefulWidget {
  const ChatReportsScreen({super.key});
  @override
  ConsumerState<ChatReportsScreen> createState() => _ChatReportsState();
}

class _ChatReportsState extends ConsumerState<ChatReportsScreen> {
  late final ChatRepository repository;
  List<ChatReport>? reports;
  List<ChatRestriction> restricted = const [];
  bool canModerate = false, working = false;
  Object? failure;

  @override
  void initState() {
    super.initState();
    repository = ref.read(chatRepositoryProvider);
    unawaited(load());
  }

  Future<void> load() async {
    try {
      final chat = await repository.load();
      final next = await repository.reports();
      final people = await repository.restricted();
      if (!mounted) return;
      setState(() {
        canModerate = chat.canModerate;
        reports = next;
        restricted = people;
        failure = null;
      });
    } catch (e) {
      if (mounted) setState(() => failure = e);
    }
  }

  /// A ban stays until someone lifts it, so it asks first.
  Future<void> ban(ChatReport report) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Ban ${report.name} from chat?'),
        content: const Text(
          'They can still read and use the rest of the app.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Ban from chat'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await act(
      () => repository.restrict(report.userId, null),
      '${report.name} is banned from chat.',
    );
  }

  Future<void> act(Future<void> Function() action, String done) async {
    if (working) return;
    setState(() => working = true);
    try {
      await action();
      if (mounted) showMessage(context, done);
      await load();
    } catch (e) {
      if (mounted) showMessage(context, chatErrorMessage(e));
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: ArenaBar(title: const Text('Reported messages')),
    body: PageBody(
      maxWidth: 800,
      child: reports == null
          ? failure == null
                ? const Center(child: CircularProgressIndicator())
                : EmptyState(
                    title: 'Reports didn’t load',
                    message: chatErrorMessage(failure!),
                    action: TextButton(
                      onPressed: load,
                      child: const Text('Try again'),
                    ),
                  )
          : RefreshIndicator(
              onRefresh: load,
              child: ListView(
                padding: const EdgeInsets.all(16),
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  if (reports!.isEmpty)
                    const EmptyState(
                      icon: Icons.task_alt_rounded,
                      title: 'Nothing to check',
                      message: 'No messages have been reported.',
                    ),
                  for (final report in reports!) card(context, report),
                  if (restricted.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('Muted and banned', style: context.type.titleMedium),
                    for (final person in restricted)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(person.name),
                        subtitle: Text(
                          person.mutedUntil == null
                              ? 'Banned from chat'
                              : 'Muted until ${DateFormat('d MMM, h:mm a').format(person.mutedUntil!.toLocal())}',
                        ),
                        trailing: canModerate
                            ? TextButton(
                                onPressed: () => act(
                                  () => repository.restrict(person.userId, 0),
                                  '${person.name} can post again.',
                                ),
                                child: const Text('Lift'),
                              )
                            : null,
                      ),
                  ],
                ],
              ),
            ),
    ),
  );

  Widget card(BuildContext context, ChatReport report) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: ArenaCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(report.name, style: context.type.titleMedium),
          const SizedBox(height: 4),
          Text(report.body),
          const SizedBox(height: 8),
          Text(
            [
              '${report.reports} '
                  '${report.reports == 1 ? 'report' : 'reports'}',
              if (!report.stillVisible) 'no longer in chat',
              if (report.restricted) 'muted or banned',
            ].join(' · '),
            style: TextStyle(color: context.tokens.muted),
          ),
          if (canModerate) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (report.stillVisible)
                  OutlinedButton(
                    onPressed: () => act(
                      () => repository.delete(report.messageId),
                      'Message deleted.',
                    ),
                    child: const Text('Delete'),
                  ),
                if (report.restricted)
                  OutlinedButton(
                    onPressed: () => act(
                      () => repository.restrict(report.userId, 0),
                      '${report.name} can post again.',
                    ),
                    child: const Text('Lift mute or ban'),
                  )
                else ...[
                  OutlinedButton(
                    onPressed: () => act(
                      () => repository.restrict(report.userId, 24),
                      '${report.name} is muted for 1 day.',
                    ),
                    child: const Text('Mute 1 day'),
                  ),
                  OutlinedButton(
                    onPressed: () => ban(report),
                    child: const Text('Ban'),
                  ),
                ],
                TextButton(
                  onPressed: () => act(
                    () => repository.resolve(report.messageId),
                    'Report closed.',
                  ),
                  child: const Text('Close report'),
                ),
              ],
            ),
          ],
        ],
      ),
    ),
  );
}
