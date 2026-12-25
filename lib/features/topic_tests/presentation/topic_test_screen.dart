import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme.dart';
import '../../../shared/widgets.dart';
import '../../history/presentation/review_screen.dart';
import '../data/topic_test_repository.dart';

String clockText(int seconds) =>
    '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';

/// Ten questions against one clock, then the result.
class TopicTestScreen extends ConsumerStatefulWidget {
  const TopicTestScreen({
    super.key,
    required this.topicId,
    required this.topicName,
  });
  final String topicId, topicName;

  @visibleForTesting
  static DateTime Function() now = DateTime.now;
  @override
  ConsumerState<TopicTestScreen> createState() => _TopicTestState();
}

class _TopicTestState extends ConsumerState<TopicTestScreen>
    with WidgetsBindingObserver {
  late final repository = ref.read(topicTestProvider);
  final scroll = ScrollController();
  // Only the clock text listens to this, so a tick never rebuilds the page.
  final secondsLeft = ValueNotifier<int>(0);
  Timer? timer;
  late DateTime deadline;
  TopicTest? test;
  TopicTestResult? result;
  List<String?> answers = [];
  final skipped = <int>{};
  int index = 0;
  bool failed = false, submitting = false, submitFailed = false;
  bool doneToday = false;

  bool get running => test != null && result == null;
  bool get timeUp => running && secondsLeft.value <= 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    scroll.dispose();
    secondsLeft.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!running || submitting) return;
    if (state == AppLifecycleState.paused) unawaited(save());
    if (state == AppLifecycleState.resumed) tick();
  }

  Future<void> start() async {
    timer?.cancel();
    setState(() {
      test = null;
      result = null;
      failed = submitFailed = false;
      index = 0;
      skipped.clear();
    });
    try {
      final started = await repository.start(widget.topicId);
      if (!mounted) return;
      deadline = TopicTestScreen.now().add(started.remaining);
      secondsLeft.value = (started.remaining.inMilliseconds / 1000).ceil();
      setState(() {
        test = started;
        answers = List.of(started.answers);
        // Coming back to a running test opens the first open question.
        final open = answers.indexOf(null);
        index = open < 0 ? 0 : open;
      });
      timer = Timer.periodic(const Duration(milliseconds: 250), (_) => tick());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        failed = true;
        doneToday = '$error'.contains('TOPIC_TEST_DONE_TODAY');
      });
    }
  }

  void tick() {
    if (!running || submitting) return;
    final left = deadline.difference(TopicTestScreen.now()).inMilliseconds;
    secondsLeft.value = left <= 0 ? 0 : (left / 1000).ceil();
    if (left <= 0) {
      timer?.cancel();
      submit();
    }
  }

  Future<void> save() async {
    if (answers.every((answer) => answer == null)) return;
    try {
      await repository
          .save(test!.attemptId, List.of(answers))
          .timeout(const Duration(seconds: 4));
    } catch (_) {
      // The answers are still on screen and are sent again with the test.
    }
  }

  Future<void> submit() async {
    if (submitting || !running) return;
    setState(() {
      submitting = true;
      submitFailed = false;
    });
    try {
      final scored = await repository.submit(test!.attemptId, answers);
      timer?.cancel();
      if (mounted) setState(() => result = scored);
    } catch (_) {
      if (mounted) setState(() => submitFailed = true);
    }
    if (mounted) setState(() => submitting = false);
  }

  void go(int target) {
    if (target == index) return;
    setState(() {
      if (answers[index] == null) skipped.add(index);
      index = target;
    });
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  void choose(String option) {
    if (repository.session.haptics) unawaited(HapticFeedback.selectionClick());
    setState(() => answers[index] = option);
  }

  /// The next question without an answer, wrapping past the end.
  void skip() {
    for (var step = 1; step < answers.length; step++) {
      final target = (index + step) % answers.length;
      if (answers[target] == null) return go(target);
    }
    if (index < answers.length - 1) return go(index + 1);
    unawaited(confirmSubmit());
  }

  Future<bool> ask({
    required String title,
    required String message,
    required String confirm,
    required String cancel,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(confirm),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> confirmSubmit() async {
    final open = answers.where((answer) => answer == null).length;
    final yes = await ask(
      title: 'Submit the test?',
      message: switch (open) {
        0 => 'You answered every question.',
        1 => '1 question has no answer.',
        _ => '$open questions have no answer.',
      },
      confirm: 'Submit',
      cancel: 'Keep going',
    );
    if (yes && mounted) await submit();
  }

  Future<void> leave() async {
    final yes = await ask(
      title: 'Leave the test?',
      message:
          'The clock keeps running. Come back before the time ends to continue. This topic’s next test opens at 12 am.',
      confirm: 'Leave',
      cancel: 'Keep going',
    );
    if (!yes || !mounted) return;
    if (running && !submitting) await save();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !running,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) leave();
    },
    child: Scaffold(
      appBar: ArenaBar(
        title: Text(result == null ? widget.topicName : 'Result'),
        actions: [if (running) _Clock(secondsLeft: secondsLeft)],
      ),
      body: _body(context),
      bottomNavigationBar: _actions(context),
    ),
  );

  Widget _body(BuildContext context) {
    if (failed && doneToday) {
      return EmptyState(
        icon: Icons.lock_clock_outlined,
        title: 'Done for today',
        message:
            'You already took this topic’s test. A new one opens at 12 am.',
        action: OutlinedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Back to topics'),
        ),
      );
    }
    if (failed) {
      return EmptyState(
        title: 'The test didn’t start',
        message: 'Check your connection and try again.',
        action: OutlinedButton(onPressed: start, child: const Text('Retry')),
      );
    }
    if (test == null) return const SkeletonList(layout: SkeletonLayout.quiz);
    if (result != null) {
      return _Result(result: result!, topicName: widget.topicName);
    }
    if (submitting || (submitFailed && timeUp)) {
      return EmptyState(
        icon: submitting
            ? Icons.hourglass_top_rounded
            : Icons.cloud_off_rounded,
        title: submitting ? 'Checking your answers…' : 'Not sent yet',
        message: submitting
            ? 'This takes a moment.'
            : 'Time is up. Keep this page open, check your connection and try again.',
        action: submitting
            ? null
            : FilledButton(onPressed: submit, child: const Text('Try again')),
      );
    }
    final question = test!.questions[index];
    return PageBody(
      maxWidth: 700,
      child: SingleChildScrollView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Palette(
              answers: answers,
              skipped: skipped,
              index: index,
              onTap: go,
            ),
            const SizedBox(height: 20),
            Text(
              question['question_text'] as String,
              style: context.type.titleLarge?.copyWith(
                fontSize: 19,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 20),
            for (final (i, option) in (question['options'] as List).indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: OptionTile(
                  label: String.fromCharCode(65 + i),
                  text: option['option_text'] as String,
                  changeable: true,
                  state: option['id'] == answers[index]
                      ? OptionState.selected
                      : OptionState.idle,
                  onTap: () => choose(option['id'] as String),
                ),
              ),
            if (submitFailed)
              Text(
                'The test wasn’t sent. Check your connection and submit again.',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
    );
  }

  Widget? _actions(BuildContext context) {
    if (result != null) {
      return _Footer(
        stacked: true,
        children: [
          FilledButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => ReviewScreen(questions: result!.questions),
              ),
            ),
            child: const Text('See answers'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Back to topics'),
          ),
        ],
      );
    }
    if (!running || submitting || (submitFailed && timeUp)) return null;
    final answered = answers[index] != null;
    final last = index == answers.length - 1 || answers.every((a) => a != null);
    return _Footer(
      children: [
        OutlinedButton(
          onPressed: answered
              ? () => setState(() => answers[index] = null)
              : skip,
          child: Text(answered ? 'Clear' : 'Skip'),
        ),
        FilledButton(
          onPressed: last
              ? confirmSubmit
              : answered
              ? () => go(index + 1)
              : null,
          child: Text(last ? 'Submit' : 'Next'),
        ),
      ],
    );
  }
}

class _Clock extends StatelessWidget {
  const _Clock({required this.secondsLeft});
  final ValueNotifier<int> secondsLeft;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 16),
    child: ValueListenableBuilder(
      valueListenable: secondsLeft,
      builder: (context, seconds, _) {
        final color = seconds <= 30 ? const Color(0xFFFFC98A) : Colors.white;
        return Semantics(
          label: 'Time left ${clockText(seconds)}',
          excludeSemantics: true,
          child: Row(
            children: [
              Icon(Icons.schedule_rounded, size: 18, color: color),
              const SizedBox(width: 6),
              Text(
                clockText(seconds),
                style: context.type.titleMedium?.copyWith(
                  color: color,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// Question numbers: filled when answered, amber when skipped.
class _Palette extends StatelessWidget {
  const _Palette({
    required this.answers,
    required this.skipped,
    required this.index,
    required this.onTap,
  });
  final List<String?> answers;
  final Set<int> skipped;
  final int index;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final onPrimary = Theme.of(context).colorScheme.onPrimary;
    return Row(
      children: [
        for (var i = 0; i < answers.length; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          Expanded(
            child: Builder(
              builder: (context) {
                final current = i == index;
                final done = answers[i] != null;
                final left = !done && skipped.contains(i);
                final color = done
                    ? primary
                    : left
                    ? context.tokens.warning.withValues(alpha: .18)
                    : context.tokens.card;
                return Semantics(
                  button: true,
                  selected: current,
                  label:
                      'Question ${i + 1}, ${done
                          ? 'answered'
                          : left
                          ? 'skipped'
                          : 'not answered'}',
                  excludeSemantics: true,
                  onTap: () => onTap(i),
                  child: Material(
                    color: color,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9),
                      side: BorderSide(
                        width: current ? 2.5 : 1,
                        color: current
                            ? (done ? context.tokens.ink : primary)
                            : done
                            ? primary
                            : left
                            ? context.tokens.warning
                            : context.tokens.line,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => onTap(i),
                      child: SizedBox(
                        height: 40,
                        child: Center(
                          child: FittedBox(
                            child: Text(
                              '${i + 1}',
                              style: context.type.labelLarge?.copyWith(
                                color: done
                                    ? onPrimary
                                    : left
                                    ? context.tokens.warning
                                    : context.tokens.ink,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer({required this.children, this.stacked = false});
  final List<Widget> children;
  final bool stacked;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: context.tokens.card,
      border: Border(top: BorderSide(color: context.tokens.line)),
    ),
    child: SafeArea(
      top: false,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: stacked
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      children.first,
                      const SizedBox(height: 10),
                      children.last,
                    ],
                  )
                : Row(
                    children: [
                      Expanded(child: children.first),
                      const SizedBox(width: 10),
                      Expanded(child: children.last),
                    ],
                  ),
          ),
        ),
      ),
    ),
  );
}

class _Result extends StatelessWidget {
  const _Result({required this.result, required this.topicName});
  final TopicTestResult result;
  final String topicName;

  @override
  Widget build(BuildContext context) {
    final finished = result.done >= result.questionCount;
    return PageBody(
      maxWidth: 700,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ArenaCard(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            child: Column(
              children: [
                Text(
                  topicName,
                  textAlign: TextAlign.center,
                  style: context.type.bodyMedium?.copyWith(
                    color: context.tokens.muted,
                  ),
                ),
                Text(
                  '${result.correct}/${result.total}',
                  style: context.type.displaySmall?.copyWith(
                    fontSize: 48,
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
                Text(
                  result.isNewBest
                      ? 'New best score'
                      : 'Your best is ${result.best}/${result.total}',
                  style: context.type.titleMedium?.copyWith(
                    color: result.isNewBest ? context.tokens.success : null,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Count('Right', result.correct, context.tokens.success),
                const SizedBox(width: 10),
                _Count(
                  'Wrong',
                  result.wrong,
                  Theme.of(context).colorScheme.error,
                ),
                const SizedBox(width: 10),
                _Count('Skipped', result.skipped, context.tokens.ink),
              ],
            ),
          ),
          const SizedBox(height: 12),
          ArenaCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                _Line('Time taken', clockText(result.seconds)),
                const SizedBox(height: 10),
                const _Line('Next test in this topic', '12 am'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          ArenaCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Topic progress', style: context.type.bodyMedium),
                const SizedBox(height: 10),
                TopicProgressBar(
                  done: result.done,
                  total: result.questionCount,
                ),
                if (finished) ...[
                  const SizedBox(height: 10),
                  Text(
                    'You finished every question here. The next test mixes them again.',
                    style: context.type.bodySmall,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Count extends StatelessWidget {
  const _Count(this.label, this.value, this.color);
  final String label;
  final int value;
  final Color color;
  @override
  Widget build(BuildContext context) => Expanded(
    child: ArenaCard(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 14),
      child: Column(
        children: [
          Text(
            '$value',
            style: context.type.headlineSmall?.copyWith(color: color),
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(label, style: context.type.bodySmall),
          ),
        ],
      ),
    ),
  );
}

class _Line extends StatelessWidget {
  const _Line(this.label, this.value);
  final String label, value;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: Text(label, style: context.type.bodyMedium)),
      Text(value, style: context.type.titleSmall),
    ],
  );
}

class TopicProgressBar extends StatelessWidget {
  const TopicProgressBar({super.key, required this.done, required this.total});
  final int done, total;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(4),
    child: LinearProgressIndicator(
      value: total == 0 ? 0 : (done / total).clamp(0.0, 1.0),
      minHeight: 6,
      backgroundColor: context.tokens.line,
    ),
  );
}
