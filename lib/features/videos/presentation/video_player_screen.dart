import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';
import '../../../core/theme.dart';
import '../../../shared/widgets.dart';
import '../data/video_repository.dart';
import 'video_widgets.dart';

/// Plays a lesson inside the app with YouTube's own player. One player is reused
/// while the learner moves between lessons, so switching does not reload the page.
class VideoPlayerScreen extends StatefulWidget {
  const VideoPlayerScreen({
    super.key,
    required this.topic,
    required this.lessons,
    required this.start,
  });
  final String topic;
  final List<VideoLesson> lessons;
  final int start;
  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerState();
}

class _VideoPlayerState extends State<VideoPlayerScreen>
    with WidgetsBindingObserver {
  late int current = widget.start;
  late final YoutubePlayerController controller;
  late final StreamSubscription<YoutubePlayerValue> changes;
  bool failed = false;

  VideoLesson get lesson => widget.lessons[current];

  @override
  void initState() {
    super.initState();
    controller = YoutubePlayerController.fromVideoId(
      videoId: lesson.youtubeId,
      autoPlay: true,
      params: const YoutubePlayerParams(
        showFullscreenButton: true,
        strictRelatedVideos: true,
        // Nothing here follows the playback position, so report it rarely and
        // leave slower phones more room to play smoothly.
        videoStateUpdateInterval: 1000,
      ),
    );
    changes = controller.listen((value) {
      final nowFailed = value.error != YoutubeError.none;
      if (mounted && nowFailed != failed) setState(() => failed = nowFailed);
    });
    WidgetsBinding.instance.addObserver(this);
  }

  // YouTube does not allow playback while the app is in the background.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) unawaited(controller.pauseVideo());
  }

  void play(int index) {
    setState(() {
      current = index;
      failed = false;
    });
    // The player keeps the last error until the next video starts playing.
    controller.update(error: YoutubeError.none);
    unawaited(controller.loadVideoById(videoId: lesson.youtubeId));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(changes.cancel());
    unawaited(controller.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // In landscape the player must leave room for the title bar.
    final size = MediaQuery.sizeOf(context);
    final maxWidth = (size.height * .6 * 16 / 9).clamp(0.0, 840.0);
    return Scaffold(
      appBar: ArenaBar(title: Text(widget.topic)),
      body: SafeArea(
        child: Column(
          children: [
            ColoredBox(
              color: Colors.black,
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxWidth),
                  child: YoutubePlayer(controller: controller),
                ),
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.all(20),
                itemCount: widget.lessons.length + 1,
                itemBuilder: (context, i) {
                  if (i == 0) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(lesson.title, style: context.type.titleLarge),
                        if (failed) ...[
                          const SizedBox(height: 8),
                          Text(
                            'This video can’t be played here. It may be private, removed, or its owner has turned off embedding.',
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        if (widget.lessons.length > 1) ...[
                          Text(
                            'More in this topic',
                            style: context.type.titleSmall,
                          ),
                          const SizedBox(height: 12),
                        ],
                      ],
                    );
                  }
                  final index = i - 1;
                  if (widget.lessons.length == 1) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: LessonTile(
                      lesson: widget.lessons[index],
                      playing: index == current,
                      onTap: () => play(index),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
