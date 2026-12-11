import '../../auth/data/session.dart';

/// One lesson. Only the YouTube id and title live in the database.
class VideoLesson {
  const VideoLesson({
    required this.id,
    required this.youtubeId,
    required this.title,
  });
  factory VideoLesson.fromJson(Map<String, dynamic> json) => VideoLesson(
    id: json['id'] as String,
    youtubeId: json['youtube_id'] as String,
    title: json['title'] as String,
  );
  final String id, youtubeId, title;
}

/// How many lessons each subject and topic holds.
class VideoCounts {
  VideoCounts(Iterable<Map<String, dynamic>> rows) {
    for (final row in rows) {
      final count = row['videos'] as int;
      final subject = row['category_id'] as String;
      _subjects[subject] = (_subjects[subject] ?? 0) + count;
      _topics[row['subtopic_id'] as String] = count;
    }
  }
  final _subjects = <String, int>{};
  final _topics = <String, int>{};
  int subject(String id) => _subjects[id] ?? 0;
  int topic(String id) => _topics[id] ?? 0;
}

/// Reads and edits lessons. Nothing is written to the phone: every screen asks
/// the database, one small page at a time.
class VideoRepository {
  VideoRepository(this.session);
  final SessionController session;
  static const pageSize = 20;

  Future<VideoCounts> counts() async {
    if (session.preview) {
      return VideoCounts([
        for (final subject in ['quant', 'english', 'reasoning', 'awareness'])
          {
            'category_id': subject,
            'subtopic_id': 'sample',
            'videos': previewLessons.length,
          },
      ]);
    }
    final rows = await session.client!.rpc('get_video_counts') as List;
    return VideoCounts(rows.cast<Map<String, dynamic>>());
  }

  Future<List<VideoLesson>> lessons(String topicId, {int offset = 0}) async {
    if (session.preview) return offset == 0 ? previewLessons : const [];
    final rows = await session.client!
        .from('videos')
        .select('id,youtube_id,title')
        .eq('subtopic_id', topicId)
        .order('created_at', ascending: true)
        .order('id', ascending: true)
        .range(offset, offset + pageSize - 1);
    return rows.map(VideoLesson.fromJson).toList();
  }

  Future<void> add({
    required String topicId,
    required String youtubeId,
    required String title,
  }) => session.client!.rpc(
    'admin_add_video',
    params: {'topic_id': topicId, 'video_id': youtubeId, 'video_title': title},
  );

  Future<void> remove(String id) =>
      session.client!.rpc('admin_remove_video', params: {'video': id});
}

// Public demo videos, shown only in the labelled local preview.
const previewLessons = [
  VideoLesson(
    id: 'preview-1',
    youtubeId: 'M7lc1UVf-VE',
    title: 'Sample lesson: YouTube player demo',
  ),
  VideoLesson(
    id: 'preview-2',
    youtubeId: 'aqz-KE-bpKQ',
    title: 'Sample lesson: open movie clip',
  ),
];
