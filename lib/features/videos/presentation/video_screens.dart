import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme.dart';
import '../../../shared/widgets.dart';
import '../../auth/data/session.dart';
import '../../practice/data/quiz_repository.dart';
import '../data/video_repository.dart';
import 'add_video_screen.dart';
import 'video_player_screen.dart';
import 'video_widgets.dart';

String videoCountLabel(int count) => switch (count) {
  0 => 'No videos yet',
  1 => '1 video',
  _ => '$count videos',
};

/// Step 1: pick a subject.
class VideoSubjectsScreen extends ConsumerStatefulWidget {
  const VideoSubjectsScreen({super.key});
  @override
  ConsumerState<VideoSubjectsScreen> createState() => _SubjectsState();
}

class _SubjectsState extends ConsumerState<VideoSubjectsScreen> {
  late Future<(List<QuizCategory>, VideoCounts)> future;

  @override
  void initState() {
    super.initState();
    load();
  }

  void load() {
    final session = ref.read(sessionProvider);
    future = (
      QuizRepository(session).categories(),
      VideoRepository(session).counts(),
    ).wait;
  }

  Future<void> open(Widget screen) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => screen),
    );
    if (mounted) setState(load);
  }

  @override
  Widget build(BuildContext context) {
    final canEdit = ref.watch(sessionProvider).role.canEdit;
    return Scaffold(
      appBar: ArenaBar(title: const Text('Video lessons')),
      floatingActionButton: canEdit
          ? _AddButton(onPressed: () => open(const AddVideoScreen()))
          : null,
      body: PageBody(
        maxWidth: 800,
        child: FutureBuilder(
          future: future,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const SkeletonList();
            }
            if (snapshot.hasError) {
              return _LoadError(onRetry: () => setState(load));
            }
            final (subjects, counts) = snapshot.data!;
            return ListView(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
              children: [
                Text('Choose a subject', style: context.type.titleLarge),
                const SizedBox(height: 12),
                for (final subject in subjects)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: ArenaCard(
                      padding: EdgeInsets.zero,
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        leading: DecoratedBox(
                          decoration: BoxDecoration(
                            color: subject.color.withValues(alpha: .12),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Icon(
                              subject.icon,
                              size: 24,
                              color:
                                  Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? context.tokens.ink
                                  : subject.color,
                            ),
                          ),
                        ),
                        title: Text(subject.name),
                        subtitle: Text(
                          videoCountLabel(counts.subject(subject.id)),
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => open(VideoTopicsScreen(subject: subject)),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Step 2: pick a topic inside the subject.
class VideoTopicsScreen extends ConsumerStatefulWidget {
  const VideoTopicsScreen({super.key, required this.subject});
  final QuizCategory subject;
  @override
  ConsumerState<VideoTopicsScreen> createState() => _TopicsState();
}

class _TopicsState extends ConsumerState<VideoTopicsScreen> {
  late Future<(List<Map<String, dynamic>>, VideoCounts)> future;

  @override
  void initState() {
    super.initState();
    load();
  }

  void load() {
    final session = ref.read(sessionProvider);
    future = (
      QuizRepository(session).subtopics(widget.subject.id),
      VideoRepository(session).counts(),
    ).wait;
  }

  Future<void> open(String id, String name) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => VideoListScreen(
          subjectId: widget.subject.id,
          topicId: id,
          topic: name,
        ),
      ),
    );
    if (mounted) setState(load);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: ArenaBar(title: Text(widget.subject.name)),
    body: PageBody(
      maxWidth: 800,
      child: FutureBuilder(
        future: future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const SkeletonList();
          }
          if (snapshot.hasError) {
            return _LoadError(onRetry: () => setState(load));
          }
          final (topics, counts) = snapshot.data!;
          if (topics.isEmpty) {
            return const EmptyState(
              title: 'No topics yet',
              message: 'This subject has no topics.',
              icon: Icons.video_library_outlined,
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.all(20),
            itemCount: topics.length,
            itemBuilder: (context, i) {
              final id = topics[i]['id'] as String;
              final name = topics[i]['name'] as String;
              final count = counts.topic(id);
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: ArenaCard(
                  padding: EdgeInsets.zero,
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 4,
                    ),
                    title: Text(name),
                    subtitle: Text(videoCountLabel(count)),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => open(id, name),
                  ),
                ),
              );
            },
          );
        },
      ),
    ),
  );
}

/// Step 3: the lessons of one topic, loaded a page at a time.
class VideoListScreen extends ConsumerStatefulWidget {
  const VideoListScreen({
    super.key,
    required this.subjectId,
    required this.topicId,
    required this.topic,
  });
  final String subjectId, topicId, topic;
  @override
  ConsumerState<VideoListScreen> createState() => _ListState();
}

class _ListState extends ConsumerState<VideoListScreen> {
  final lessons = <VideoLesson>[];
  bool loading = false, failed = false, hasMore = true;

  VideoRepository get repo => VideoRepository(ref.read(sessionProvider));

  @override
  void initState() {
    super.initState();
    loadMore();
  }

  Future<void> loadMore() async {
    if (loading) return;
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      final page = await repo.lessons(widget.topicId, offset: lessons.length);
      if (!mounted) return;
      setState(() {
        lessons.addAll(page);
        hasMore = page.length == VideoRepository.pageSize;
        loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        failed = true;
        loading = false;
      });
    }
  }

  Future<void> reload() async {
    if (loading) return;
    lessons.clear();
    hasMore = true;
    await loadMore();
  }

  Future<void> add() async {
    final added = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => AddVideoScreen(
          subjectId: widget.subjectId,
          topicId: widget.topicId,
        ),
      ),
    );
    if (mounted && added == true) await reload();
  }

  Future<void> remove(VideoLesson lesson) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove this video?'),
        content: Text(
          '“${lesson.title}” will disappear for all students. It stays on YouTube.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await repo.remove(lesson.id);
      if (!mounted) return;
      setState(() => lessons.removeWhere((l) => l.id == lesson.id));
      showMessage(context, 'Video removed.');
    } catch (_) {
      if (mounted) {
        showMessage(context, 'Couldn’t remove the video. Please try again.');
      }
    }
  }

  void play(int index) => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => VideoPlayerScreen(
        topic: widget.topic,
        lessons: List.of(lessons),
        start: index,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final canEdit = ref.watch(sessionProvider).role.canEdit;
    final Widget body;
    if (lessons.isEmpty && loading) {
      body = const SkeletonList();
    } else if (lessons.isEmpty && failed) {
      body = _LoadError(onRetry: loadMore);
    } else if (lessons.isEmpty) {
      body = EmptyState(
        title: 'No videos yet',
        message: canEdit
            ? 'Tap “Add video” to add the first lesson.'
            : 'Lessons for this topic are coming soon.',
        icon: Icons.video_library_outlined,
      );
    } else {
      body = RefreshIndicator(
        onRefresh: reload,
        child: ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
          itemCount: lessons.length + (hasMore ? 1 : 0),
          itemBuilder: (context, i) {
            if (i == lessons.length) {
              return TextButton(
                onPressed: loading ? null : loadMore,
                child: Text(
                  loading
                      ? 'Loading…'
                      : failed
                      ? 'Couldn’t load more. Retry'
                      : 'Load more',
                ),
              );
            }
            final lesson = lessons[i];
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: LessonTile(
                lesson: lesson,
                onTap: () => play(i),
                onRemove: canEdit ? () => remove(lesson) : null,
              ),
            );
          },
        ),
      );
    }
    return Scaffold(
      appBar: ArenaBar(title: Text(widget.topic)),
      floatingActionButton: canEdit ? _AddButton(onPressed: add) : null,
      body: PageBody(maxWidth: 800, child: body),
    );
  }
}

class _AddButton extends StatelessWidget {
  const _AddButton({required this.onPressed});
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) => FloatingActionButton.extended(
    onPressed: onPressed,
    backgroundColor: Theme.of(context).colorScheme.primary,
    foregroundColor: Theme.of(context).colorScheme.onPrimary,
    icon: const Icon(Icons.add_rounded),
    label: const Text('Add video'),
  );
}

class _LoadError extends StatelessWidget {
  const _LoadError({required this.onRetry});
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => EmptyState(
    title: 'Videos couldn’t load',
    message: 'Check your connection and try again.',
    icon: Icons.wifi_off_rounded,
    action: OutlinedButton(onPressed: onRetry, child: const Text('Retry')),
  );
}
