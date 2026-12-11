import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme.dart';
import '../../../shared/arena_panel.dart';
import '../../../shared/widgets.dart';
import '../data/video_repository.dart';
import '../domain/youtube_link.dart';

/// The Home entry point to video lessons.
class VideoLessonsCard extends StatelessWidget {
  const VideoLessonsCard({super.key});

  @override
  Widget build(BuildContext context) => ArenaCard(
    padding: EdgeInsets.zero,
    child: InkWell(
      onTap: () => context.push('/videos'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: arenaInk,
                borderRadius: BorderRadius.circular(16),
              ),
              child: const Icon(
                Icons.play_arrow_rounded,
                color: arenaMint,
                size: 34,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Video lessons', style: context.type.titleMedium),
                  const SizedBox(height: 2),
                  Text(
                    'Learn by subject and topic',
                    style: context.type.bodySmall,
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: context.tokens.muted),
          ],
        ),
      ),
    ),
  );
}

/// Thumbnail preview held in memory only; it is never saved to the phone.
class LessonThumbnail extends StatelessWidget {
  const LessonThumbnail({super.key, required this.youtubeId});
  final String youtubeId;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: AspectRatio(
      aspectRatio: 16 / 9,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: context.tokens.raised),
          Image.network(
            youtubeThumbnail(youtubeId),
            fit: BoxFit.cover,
            cacheWidth: 640,
            excludeFromSemantics: true,
            errorBuilder: (context, error, stack) => const SizedBox.shrink(),
          ),
          const Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Color(0xAA000000),
                shape: BoxShape.circle,
              ),
              child: Padding(
                padding: EdgeInsets.all(4),
                child: Icon(
                  Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 22,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// One lesson in a list. [onRemove] is only given to people who may edit.
class LessonTile extends StatelessWidget {
  const LessonTile({
    super.key,
    required this.lesson,
    required this.onTap,
    this.onRemove,
    this.playing = false,
  });
  final VideoLesson lesson;
  final VoidCallback onTap;
  final VoidCallback? onRemove;
  final bool playing;

  @override
  Widget build(BuildContext context) => ArenaCard(
    padding: EdgeInsets.zero,
    color: playing ? context.tokens.raised : null,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          children: [
            SizedBox(
              width: 120,
              child: LessonThumbnail(youtubeId: lesson.youtubeId),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    lesson.title,
                    style: context.type.titleSmall,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (playing) Text('Playing', style: context.type.bodySmall),
                ],
              ),
            ),
            if (onRemove != null)
              IconButton(
                tooltip: 'Remove video',
                onPressed: onRemove,
                icon: Icon(
                  Icons.delete_outline_rounded,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
