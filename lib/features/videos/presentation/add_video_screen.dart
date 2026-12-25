import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme.dart';
import '../../../shared/widgets.dart';
import '../../auth/data/session.dart';
import '../../practice/data/quiz_repository.dart';
import '../data/video_repository.dart';
import '../domain/youtube_link.dart';
import 'video_widgets.dart';

/// Editors add a lesson in four steps: link, subject, topic, title.
/// Pops with `true` once the video is saved.
class AddVideoScreen extends ConsumerStatefulWidget {
  const AddVideoScreen({super.key, this.subjectId, this.topicId});

  /// Preselected when opened from inside a topic.
  final String? subjectId, topicId;
  @override
  ConsumerState<AddVideoScreen> createState() => _AddVideoState();
}

class _AddVideoState extends ConsumerState<AddVideoScreen> {
  final link = TextEditingController();
  final title = TextEditingController();
  late Future<List<QuizCategory>> subjects;
  Future<List<Map<String, dynamic>>>? topics;
  String? subjectId, topicId;
  bool saving = false;

  QuizRepository get quiz => QuizRepository(ref.read(sessionProvider));
  String? get videoId => youtubeId(link.text);
  bool get ready =>
      videoId != null && topicId != null && title.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    subjectId = widget.subjectId;
    topicId = widget.topicId;
    subjects = quiz.categories();
    if (subjectId != null) topics = quiz.subtopics(subjectId!);
  }

  @override
  void dispose() {
    link.dispose();
    title.dispose();
    super.dispose();
  }

  void chooseSubject(String? id) => setState(() {
    subjectId = id;
    topicId = null;
    topics = id == null ? null : quiz.subtopics(id);
  });

  Future<void> save() async {
    setState(() => saving = true);
    try {
      await VideoRepository(
        ref.read(sessionProvider),
      ).add(topicId: topicId!, youtubeId: videoId!, title: title.text.trim());
      if (!mounted) return;
      showMessage(context, 'Video added.');
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => saving = false);
      final reason = e.toString();
      showMessage(
        context,
        reason.contains('VIDEO_ALREADY_ADDED')
            ? 'That video is already in this topic.'
            : reason.contains('ADMIN_REQUIRED')
            ? 'Your account can view videos but not change them.'
            : 'Couldn’t add the video. Check your connection and try again.',
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: ArenaBar(title: const Text('Add video')),
    body: PageBody(
      maxWidth: 640,
      child: FutureBuilder(
        future: subjects,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return EmptyState(
              title: 'Subjects couldn’t load',
              message: 'Check your connection and try again.',
              action: OutlinedButton(
                onPressed: () => setState(() {
                  subjects = quiz.categories();
                }),
                child: const Text('Retry'),
              ),
            );
          }
          if (!snapshot.hasData) return const SkeletonList();
          final id = videoId;
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              TextField(
                controller: link,
                keyboardType: TextInputType.url,
                autocorrect: false,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'YouTube link',
                  hintText: 'https://youtu.be/…',
                  errorText: link.text.trim().isNotEmpty && id == null
                      ? 'Paste the link of a single YouTube video.'
                      : null,
                ),
              ),
              if (id != null) ...[
                const SizedBox(height: 12),
                Center(
                  child: SizedBox(
                    width: 280,
                    child: LessonThumbnail(youtubeId: id),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                initialValue: snapshot.data!.any((s) => s.id == subjectId)
                    ? subjectId
                    : null,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Subject'),
                items: [
                  for (final subject in snapshot.data!)
                    DropdownMenuItem(
                      value: subject.id,
                      child: Text(subject.name),
                    ),
                ],
                onChanged: chooseSubject,
              ),
              const SizedBox(height: 16),
              FutureBuilder(
                key: ValueKey(subjectId),
                future: topics,
                builder: (context, topicList) {
                  if (topicList.hasError) {
                    return TextButton(
                      onPressed: () => setState(() {
                        topics = quiz.subtopics(subjectId!);
                      }),
                      child: const Text('Retry loading topics'),
                    );
                  }
                  final rows = topicList.connectionState == ConnectionState.done
                      ? topicList.data ?? const []
                      : const <Map<String, dynamic>>[];
                  final known = rows.any((t) => t['id'] == topicId);
                  return DropdownButtonFormField<String>(
                    key: ValueKey('$subjectId:${rows.length}'),
                    initialValue: known ? topicId : null,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: 'Topic',
                      helperText: subjectId == null
                          ? 'Choose a subject first'
                          : null,
                    ),
                    items: [
                      for (final topic in rows)
                        DropdownMenuItem(
                          value: topic['id'] as String,
                          child: Text(topic['name'] as String),
                        ),
                    ],
                    selectedItemBuilder: (_) => [
                      for (final topic in rows)
                        Text(
                          topic['name'] as String,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                    onChanged: rows.isEmpty
                        ? null
                        : (value) => setState(() => topicId = value),
                  );
                },
              ),
              const SizedBox(height: 16),
              TextField(
                controller: title,
                maxLength: 150,
                textCapitalization: TextCapitalization.sentences,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: 'Video title'),
              ),
              const SizedBox(height: 8),
              Text(
                'After adding, open the video once to check that its owner allows it to play inside apps.',
                style: context.type.bodySmall,
              ),
              const SizedBox(height: 20),
              PrimaryButton(
                label: 'Add video',
                icon: Icons.add_rounded,
                busy: saving,
                onPressed: ready && !saving ? save : null,
              ),
            ],
          );
        },
      ),
    ),
  );
}
