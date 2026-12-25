import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme.dart';
import '../../../shared/widgets.dart';
import '../data/topic_test_repository.dart';
import 'topic_test_screen.dart';

String testLength(int seconds) {
  final minutes = seconds ~/ 60, rest = seconds % 60;
  return rest == 0 ? '$minutes minutes' : '$minutes min $rest sec';
}

/// Pick a subject and a topic. Topics with too few questions stay locked, and
/// so does a topic whose test for today is done.
class TopicTestsScreen extends ConsumerStatefulWidget {
  const TopicTestsScreen({super.key});
  @override
  ConsumerState<TopicTestsScreen> createState() => _TopicTestsState();
}

class _TopicTestsState extends ConsumerState<TopicTestsScreen> {
  List<TestSubject>? subjects;
  bool failed = false;
  int tab = 0;
  // Coming back after midnight must show today's fresh tests.
  late final AppLifecycleListener lifecycle;

  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(onResume: load);
    load();
  }

  @override
  void dispose() {
    lifecycle.dispose();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final loaded = await ref.read(topicTestProvider).subjects();
      if (mounted) {
        setState(() {
          subjects = loaded;
          failed = false;
        });
      }
    } catch (_) {
      // Keep a list that is already on screen; only an empty page needs help.
      if (mounted) setState(() => failed = true);
    }
  }

  Future<void> open(TestSubject subject, TestTopic topic) async {
    if (!topic.inProgress) {
      final start = await showModalBottomSheet<bool>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (_) => _StartSheet(subject: subject, topic: topic),
      );
      if (start != true || !mounted) return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            TopicTestScreen(topicId: topic.id, topicName: topic.name),
      ),
    );
    if (mounted) await load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: ArenaBar(title: const Text('Topic tests')),
    body: PageBody(maxWidth: 800, child: _body(context)),
  );

  Widget _body(BuildContext context) {
    final all = subjects;
    if (all == null) {
      return failed
          ? EmptyState(
              title: 'Topics didn’t load',
              message: 'Check your connection and try again.',
              action: OutlinedButton(
                onPressed: () {
                  setState(() => failed = false);
                  load();
                },
                child: const Text('Retry'),
              ),
            )
          : const SkeletonList();
    }
    if (all.isEmpty) {
      return const EmptyState(
        title: 'No topics yet',
        message: 'Topic tests will appear here soon.',
      );
    }
    final subject = all[tab.clamp(0, all.length - 1)];
    return Column(
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
          child: Row(
            children: [
              for (final (i, item) in all.indexed)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _SubjectTab(
                    label: item.shortName,
                    selected: item == subject,
                    onTap: () => setState(() => tab = i),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: load,
            child: ListView.separated(
              key: ValueKey(subject.slug),
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              itemCount: subject.topics.length,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (_, i) => _TopicCard(
                topic: subject.topics[i],
                onTap: () => open(subject, subject.topics[i]),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SubjectTab extends StatelessWidget {
  const _SubjectTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      onSelected: (_) => onTap(),
      labelStyle: context.type.labelLarge?.copyWith(
        color: selected ? colors.onPrimary : context.tokens.ink,
      ),
      selectedColor: colors.primary,
      backgroundColor: context.tokens.card,
      side: BorderSide(color: selected ? colors.primary : context.tokens.line),
      shape: const StadiumBorder(),
    );
  }
}

class _TopicCard extends StatelessWidget {
  const _TopicCard({required this.topic, required this.onTap});
  final TestTopic topic;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    if (!topic.ready) {
      return ArenaCard(
        color: context.tokens.raised,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Expanded(
              child: Text(
                topic.name,
                style: context.type.titleSmall?.copyWith(
                  color: context.tokens.muted,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Icon(
              Icons.lock_outline_rounded,
              size: 16,
              color: context.tokens.muted,
            ),
            const SizedBox(width: 6),
            Text(
              'Coming soon',
              style: context.type.bodySmall?.copyWith(
                color: context.tokens.muted,
              ),
            ),
          ],
        ),
      );
    }
    final (label, color) = topic.inProgress
        ? ('Continue', context.tokens.warning)
        : topic.doneToday
        ? ('Done today', context.tokens.muted)
        : topic.best != null
        ? ('Best ${topic.best}/$topicTestLength', context.tokens.success)
        : ('Start', primary);
    return ArenaCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        onTap: topic.doneToday ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(topic.name, style: context.type.titleMedium),
                  ),
                  const SizedBox(width: 12),
                  if (topic.doneToday) ...[
                    Icon(Icons.lock_clock_outlined, size: 16, color: color),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    label,
                    style: context.type.titleSmall?.copyWith(color: color),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TopicProgressBar(done: topic.done, total: topic.questions),
              if (topic.doneToday) ...[
                const SizedBox(height: 10),
                Text(
                  [
                    if (topic.best != null)
                      'Best ${topic.best}/$topicTestLength',
                    'New test at 12 am',
                  ].join(' · '),
                  style: context.type.bodySmall,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _StartSheet extends StatelessWidget {
  const _StartSheet({required this.subject, required this.topic});
  final TestSubject subject;
  final TestTopic topic;
  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(topic.name, style: context.type.titleLarge),
          const SizedBox(height: 4),
          Text(
            '$topicTestLength questions · ${testLength(subject.seconds)}',
            style: context.type.titleSmall?.copyWith(
              color: context.tokens.secondary,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'You can skip a question and come back to it. Answers show after you submit.',
            style: context.type.bodyMedium,
          ),
          const SizedBox(height: 10),
          Text(
            'Each topic has one test a day. Starting it uses today’s test.',
            style: context.type.bodyMedium,
          ),
          const SizedBox(height: 20),
          PrimaryButton(
            label: 'Start test',
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    ),
  );
}
