import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quiz_arena/core/theme.dart';
import 'package:quiz_arena/features/admin/presentation/admin_directory.dart';
import 'package:quiz_arena/features/admin/presentation/admin_screen.dart';
import 'package:quiz_arena/features/admin/presentation/question_editor_screen.dart';
import 'package:quiz_arena/features/auth/data/session.dart';
import 'package:quiz_arena/features/auth/domain/models.dart';
import 'package:quiz_arena/features/practice/data/quiz_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'support/load_fonts.dart';

final shots = Platform.environment['SHOTS'];

/// The longest topic name in the syllabus.
const longTopic = 'Decimals, Fractions and Relationship Between Numbers';

/// A signed-in admin whose server replies come from [Server].
class AdminSession extends SessionController {
  AdminSession(this.server, AdminRole admin) : super(null) {
    role = admin;
  }
  final SupabaseClient server;
  @override
  SupabaseClient get client => server;
}

class Server {
  final calls = <(String, Map<String, dynamic>)>[];
  final archived = <String>{};
  final reports = [
    for (final (id, question, status) in [
      ('r1', 'q1', 'open'),
      ('r2', 'q1', 'open'),
      ('r3', 'q2', 'open'),
      ('r4', 'q3', 'resolved'),
      ('r5', null, 'open'),
    ])
      <String, dynamic>{
        'id': id,
        'question_id': question,
        'status': status,
        'reason': 'Wrong answer',
        'note': null,
        'question_text': 'Text of $id',
      },
  ];

  Iterable<Map<String, dynamic>> sent(String name) =>
      calls.where((c) => c.$1 == name).map((c) => c.$2);

  late final client = SupabaseClient(
    'https://example.test',
    'key',
    authOptions: const AuthClientOptions(autoRefreshToken: false),
    httpClient: MockClient((request) async {
      final name = request.url.pathSegments.last;
      final body =
          (request.body.isEmpty ? null : jsonDecode(request.body)) as Map? ??
          {};
      calls.add((name, Map<String, dynamic>.from(body)));
      final id = body['question_id'];
      Object? reply;
      var status = 200;
      switch (name) {
        case 'admin_dashboard':
          reply = {
            'students': 1,
            'questions': 1,
            'matches': 1,
            'reports': 4,
            'short_categories': [],
          };
        case 'admin_reports':
          reply = {'reports': reports};
        case 'admin_resolve_report':
          reports.firstWhere((r) => r['id'] == body['report_id'])['status'] =
              body['status'];
        // The live function answers with a bare true or false.
        case 'admin_archive_question':
          reply = archived.add(id);
        case 'admin_question_detail' when archived.contains(id):
          status = 400;
          reply = {'message': 'QUESTION_NOT_FOUND', 'code': 'P0001'};
        case 'admin_question_detail':
          reply = {
            'id': id,
            'question_text': 'Full text of $id',
            'explanation': '',
            'category_id': 'c1',
            'subtopic_id': 't1',
            'difficulty': 'easy',
            'options': [
              for (var i = 0; i < 4; i++)
                {'option_text': 'Option $i', 'is_correct': i == 2},
            ],
          };
        case 'categories':
          reply = [
            {
              'id': 'c1',
              'name': 'Quantitative Aptitude',
              'slug': 'quant',
              'color_hex': '#376BD6',
              'icon': 'calculate',
            },
          ];
        case 'subtopics':
          reply = [
            {'id': 't1', 'name': longTopic, 'topic_group': null},
            {'id': 't2', 'name': 'Discount', 'topic_group': null},
          ];
        case 'admin_question_summary_page' || 'admin_question_page':
          reply = {
            'rows': [
              if (!archived.contains('q1'))
                {
                  'id': 'q1',
                  'question_text': 'Bank question',
                  'difficulty': 'easy',
                },
            ],
            'total': archived.contains('q1') ? 0 : 1,
          };
        default:
          reply = [];
      }
      return http.Response(
        jsonEncode(reply),
        status,
        request: request,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }),
  );
}

void main() {
  setUpAll(loadAppFonts);

  Future<Server> pump(
    WidgetTester tester, {
    AdminRole role = AdminRole.editor,
    bool bank = false,
  }) async {
    tester.view.physicalSize = const Size(375, 1500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final server = Server();
    final session = AdminSession(server.client, role);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => bank
              ? AdminDirectory(
                  repo: QuizRepository(session),
                  categoryId: 'c1',
                  title: 'Maths',
                )
              : const Scaffold(body: SafeArea(child: AdminScreen())),
        ),
        GoRoute(
          path: '/admin/question',
          builder: (_, state) => QuestionEditorScreen(
            question: state.extra as Map<String, dynamic>?,
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
        child: ProviderScope(
          overrides: [sessionProvider.overrideWith((_) => session)],
          child: MaterialApp.router(
            debugShowCheckedModeBanner: false,
            theme: arenaTheme(Brightness.light),
            routerConfig: router,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (!bank) {
      (tester.state(find.byType(AdminScreen)) as dynamic).select(4);
      await tester.pumpAndSettle();
      expect(find.text('Text of r1'), findsOneWidget);
    }
    return server;
  }

  Finder button(String label, String report) => find.descendant(
    of: find.ancestor(
      of: find.text('Text of $report'),
      matching: find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == 'ArenaCard',
      ),
    ),
    matching: find.text(label),
  );

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('Editors get Edit and Delete on open reports only', (
    tester,
  ) async {
    await pump(tester);
    for (final (report, shown) in [
      ('r1', true),
      ('r2', true),
      ('r3', true),
      ('r4', false),
      ('r5', false),
    ]) {
      final count = shown ? findsOneWidget : findsNothing;
      expect(button('Edit', report), count, reason: report);
      expect(button('Delete', report), count, reason: report);
    }
    expect(button('Mark resolved', 'r5'), findsOneWidget);
    expect(tester.takeException(), isNull);
    if (shots != null) {
      await tester.runAsync(() async {
        final image = await tester
            .renderObject<RenderRepaintBoundary>(
              find.byKey(const ValueKey('shot')),
            )
            .toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
          '$shots/reports.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
      });
    }
  });

  testWidgets('Viewers cannot edit, delete or resolve', (tester) async {
    await pump(tester, role: AdminRole.viewer);
    for (final label in ['Edit', 'Delete', 'Mark resolved']) {
      expect(find.text(label), findsNothing);
    }
  });

  testWidgets('Edit opens that question and returns to the reports', (
    tester,
  ) async {
    final server = await pump(tester);
    await tap(tester, button('Edit', 'r3'));
    expect(find.byType(QuestionEditorScreen), findsOneWidget);
    expect(find.text('Full text of q2'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Text of r3'), findsOneWidget);
    // Looking is not fixing: the report stays open until it is resolved.
    expect(server.sent('admin_resolve_report'), isEmpty);
    expect(button('Mark resolved', 'r3'), findsOneWidget);
  });

  testWidgets('A long topic name fits the question form on a small phone', (
    tester,
  ) async {
    await pump(tester);
    tester.view.physicalSize = const Size(320, 1500);
    await tester.tap(find.text('Edit').first);
    await tester.pumpAndSettle();
    expect(find.byType(QuestionEditorScreen), findsOneWidget);
    await tester.ensureVisible(find.text(longTopic));
    await tester.tap(find.text(longTopic));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discount').last);
    await tester.pumpAndSettle();
    expect(find.text('Discount'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Delete asks first, then closes every report on it', (
    tester,
  ) async {
    final server = await pump(tester);
    await tap(tester, button('Delete', 'r1'));
    await tap(tester, find.text('Cancel'));
    expect(server.archived, isEmpty);

    await tap(tester, button('Delete', 'r1'));
    await tap(tester, find.text('Delete').last);
    expect(server.archived, {'q1'});
    expect(find.text('Question deleted from future quizzes.'), findsOneWidget);
    expect(
      {for (final r in server.reports) r['id']: r['status']},
      {
        'r1': 'resolved',
        'r2': 'resolved',
        'r3': 'open',
        'r4': 'resolved',
        'r5': 'open',
      },
    );
    expect(button('Delete', 'r1'), findsNothing);
    expect(button('Delete', 'r2'), findsNothing);
    expect(button('Delete', 'r3'), findsOneWidget);
  });

  testWidgets('A question deleted elsewhere is explained', (tester) async {
    final server = await pump(tester);
    server.archived.add('q2');
    await tap(tester, button('Edit', 'r3'));
    expect(find.byType(QuestionEditorScreen), findsNothing);
    expect(find.textContaining('already deleted'), findsOneWidget);
    await tap(tester, button('Mark resolved', 'r3'));
    expect(server.sent('admin_resolve_report').single['report_id'], 'r3');
    expect(button('Mark resolved', 'r3'), findsNothing);
  });

  testWidgets('Deleting in the Question Bank reports success', (tester) async {
    final server = await pump(tester, bank: true);
    await tap(tester, find.text('Bank question'));
    await tap(tester, find.text('Delete'));
    await tap(tester, find.text('Delete').last);
    expect(server.archived, {'q1'});
    expect(find.text('Question deleted from future quizzes.'), findsOneWidget);
    expect(find.text('Bank question'), findsNothing);
  });
}
