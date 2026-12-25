import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../auth/data/session.dart';
import '../../practice/data/quiz_repository.dart';

/// A topic opens by itself once it holds this many questions.
const topicTestLength = 10;

class TestTopic {
  const TestTopic({
    required this.id,
    required this.name,
    required this.questions,
    this.done = 0,
    this.best,
    this.inProgress = false,
    this.doneToday = false,
  });
  factory TestTopic.fromJson(Map<String, dynamic> json) => TestTopic(
    id: json['id'] as String,
    name: json['name'] as String,
    questions: json['question_count'] as int,
    done: json['done_count'] as int,
    best: json['best_score'] as int?,
    inProgress: json['in_progress'] == true,
    doneToday: json['done_today'] == true,
  );
  final String id, name;
  final int questions, done;
  final int? best;
  final bool inProgress;

  /// Each topic has one test a day; a new one opens at 12 am.
  final bool doneToday;
  bool get ready => questions >= topicTestLength;
}

class TestSubject {
  const TestSubject({
    required this.name,
    required this.slug,
    required this.seconds,
    required this.topics,
  });
  factory TestSubject.fromJson(Map<String, dynamic> json) => TestSubject(
    name: json['name'] as String,
    slug: json['slug'] as String,
    seconds: json['seconds'] as int,
    topics: [
      for (final topic in json['topics'] as List)
        TestTopic.fromJson(Map<String, dynamic>.from(topic)),
    ],
  );
  final String name, slug;
  final int seconds;
  final List<TestTopic> topics;

  static const _order = ['quant', 'reasoning', 'general-awareness', 'english'];
  int get position {
    final found = _order.indexOf(slug);
    return found < 0 ? _order.length : found;
  }

  /// Short enough for four tabs on a small phone.
  String get shortName => switch (slug) {
    'quant' => 'Maths',
    'general-awareness' => 'GK',
    _ => name,
  };
}

class TopicTest {
  const TopicTest({
    required this.attemptId,
    required this.remaining,
    required this.questions,
    required this.answers,
  });
  factory TopicTest.fromJson(Map<String, dynamic> json) => TopicTest(
    attemptId: json['attempt_id'] as String,
    remaining: Duration(milliseconds: json['remaining_ms'] as int),
    questions: [
      for (final question in json['questions'] as List)
        Map<String, dynamic>.from(question),
    ],
    answers: (json['answers'] as List).cast<String?>().toList(),
  );
  final String attemptId;
  final Duration remaining;
  final List<Map<String, dynamic>> questions;
  final List<String?> answers;
}

class TopicTestResult {
  const TopicTestResult({
    required this.correct,
    required this.skipped,
    required this.total,
    required this.best,
    required this.isNewBest,
    required this.seconds,
    required this.done,
    required this.questionCount,
    required this.questions,
  });
  factory TopicTestResult.fromJson(Map<String, dynamic> json) =>
      TopicTestResult(
        correct: json['correct_count'] as int,
        skipped: json['skipped_count'] as int,
        total: json['total'] as int,
        best: json['best_score'] as int,
        isNewBest: json['is_new_best'] == true,
        seconds: json['time_taken_seconds'] as int,
        done: json['done_count'] as int,
        questionCount: json['question_count'] as int,
        questions: [
          for (final question in json['questions'] as List)
            Map<String, dynamic>.from(question),
        ],
      );
  final int correct, skipped, total, best, seconds, done, questionCount;
  final bool isNewBest;
  final List<Map<String, dynamic>> questions;
  int get wrong => total - correct - skipped;
}

final topicTestProvider = Provider(
  (ref) => TopicTestRepository(ref.read(sessionProvider)),
);

/// Questions, scores and the clock all come from the database.
class TopicTestRepository {
  TopicTestRepository(this.session);
  final SessionController session;

  Future<List<TestSubject>> subjects() async {
    if (session.preview) return previewTestSubjects;
    final rows = await session.client!.rpc('get_topic_tests') as List;
    return [
      for (final row in rows)
        TestSubject.fromJson(Map<String, dynamic>.from(row)),
    ]..sort((a, b) => a.position.compareTo(b.position));
  }

  /// Starts today's ten questions, or returns the test still running.
  Future<TopicTest> start(String topicId) async {
    if (session.preview) {
      return TopicTest(
        attemptId: 'preview',
        remaining: const Duration(minutes: 7),
        questions: _previewTest,
        answers: List.filled(topicTestLength, null),
      );
    }
    return TopicTest.fromJson(
      await QuizRepository(
        session,
      ).rpc('start_topic_test', {'topic_id': topicId}),
    );
  }

  /// Keeps the answers so far, in case the learner leaves or the app closes.
  Future<void> save(String attemptId, List<String?> answers) async {
    if (session.preview) return;
    await QuizRepository(session).rpc('submit_topic_test', {
      'attempt_id': attemptId,
      'answers': answers,
      'finish': false,
    });
  }

  Future<TopicTestResult> submit(
    String attemptId,
    List<String?> answers,
  ) async {
    if (session.preview) return _previewResult(answers);
    return TopicTestResult.fromJson(
      await QuizRepository(
        session,
      ).rpc('submit_topic_test', {'attempt_id': attemptId, 'answers': answers}),
    );
  }
}

// Sample data for the labelled local preview only.
const previewTestSubjects = [
  TestSubject(
    name: 'Quantitative Aptitude',
    slug: 'quant',
    seconds: 420,
    topics: [
      TestTopic(
        id: 'a',
        name: 'Profit and Loss',
        questions: 84,
        done: 40,
        best: 8,
      ),
      TestTopic(
        id: 'b',
        name: 'Percentages',
        questions: 74,
        done: 30,
        best: 7,
        doneToday: true,
      ),
      TestTopic(
        id: 'c',
        name: 'Time and Distance',
        questions: 77,
        done: 10,
        best: 6,
        inProgress: true,
      ),
      TestTopic(id: 'd', name: 'Ratio and Proportion', questions: 45),
      TestTopic(id: 'e', name: 'Averages', questions: 6),
      TestTopic(
        id: 'i',
        name: 'Decimals, Fractions and Relationship Between Numbers',
        questions: 2,
      ),
    ],
  ),
  TestSubject(
    name: 'Reasoning',
    slug: 'reasoning',
    seconds: 420,
    topics: [
      TestTopic(id: 'f', name: 'Number and Letter Series', questions: 100),
    ],
  ),
  TestSubject(
    name: 'General Awareness',
    slug: 'general-awareness',
    seconds: 200,
    topics: [TestTopic(id: 'g', name: 'Indian Constitution', questions: 50)],
  ),
  TestSubject(
    name: 'English',
    slug: 'english',
    seconds: 200,
    topics: [
      TestTopic(
        id: 'h',
        name: 'Synonyms, Homonyms and Antonyms',
        questions: 10,
      ),
    ],
  ),
];

final _previewTest = [
  for (var i = 0; i < topicTestLength; i++)
    Map<String, dynamic>.of(previewQuestions[i % previewQuestions.length]),
];

TopicTestResult _previewResult(List<String?> answers) {
  final questions = [
    for (final (i, question) in _previewTest.indexed)
      {
        ...question,
        'question_index': i,
        'selected_option_id': answers[i],
        'is_correct': answers[i] == question['correct_option_id'],
      },
  ];
  final correct = questions.where((q) => q['is_correct'] == true).length;
  return TopicTestResult(
    correct: correct,
    skipped: answers.where((a) => a == null).length,
    total: topicTestLength,
    best: correct,
    isNewBest: correct > 0,
    seconds: 348,
    done: 50,
    questionCount: 84,
    questions: questions,
  );
}
