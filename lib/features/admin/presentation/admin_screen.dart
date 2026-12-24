import 'dart:convert';
import 'admin_directory.dart';
import 'question_actions.dart';
import 'question_import_screen.dart';
import '../../../shared/arena_panel.dart';
import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:excel/excel.dart' hide Border;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme.dart';
import '../../../shared/widgets.dart';
import '../../auth/data/session.dart';
import '../../auth/domain/models.dart';
import '../../practice/data/quiz_repository.dart';
import '../../videos/presentation/add_video_screen.dart';

class AdminScreen extends ConsumerStatefulWidget {
  const AdminScreen({super.key});
  @override
  ConsumerState<AdminScreen> createState() => _AdminState();
}

class _AdminState extends ConsumerState<AdminScreen> {
  int section = 0;
  late Future<Map<String, dynamic>> future;
  String query = '';
  final labels = [
    'Overview',
    'Questions',
    'Categories',
    'Users & roles',
    'Reports',
    'Settings',
    'Daily schedule',
    'Analytics',
    'Videos',
  ];
  final icons = [
    Icons.grid_view_rounded,
    Icons.quiz_rounded,
    Icons.category_rounded,
    Icons.people_rounded,
    Icons.flag_rounded,
    Icons.tune_rounded,
    Icons.calendar_month_rounded,
    Icons.insights_rounded,
    Icons.smart_display_rounded,
  ];
  QuizRepository get repo => QuizRepository(ref.read(sessionProvider));
  late final VoidCallback stopListening;
  @override
  void initState() {
    super.initState();
    final changes = ref.read(sessionProvider).dataChanges;
    changes.addListener(onDataChanged);
    stopListening = () => changes.removeListener(onDataChanged);
    load();
  }

  void onDataChanged() {
    if (mounted) setState(load);
  }

  @override
  void dispose() {
    stopListening();
    super.dispose();
  }

  void load() {
    future = switch (section) {
      0 => repo.rpc('admin_dashboard'),
      1 => repo.rpc('admin_question_groups', {'search': query}),
      2 => repo.categories().then((c) => {'categories': c}),
      3 =>
        repo.session.role == AdminRole.superAdmin
            ? repo.rpc('admin_list_users')
            : Future.value(<String, dynamic>{}),
      4 => repo.rpc('admin_reports'),
      6 => repo.rpc('admin_daily_calendar'),
      7 => repo.rpc('admin_analytics'),
      8 => Future.value(<String, dynamic>{}),
      _ => repo.rpc('get_app_settings'),
    };
  }

  void select(int i) => setState(() {
    section = i;
    query = '';
    load();
  });
  Future<void> openEditor([Map<String, dynamic>? question]) async {
    await context.push('/admin/question', extra: question);
    if (mounted) setState(load);
  }

  /// Reports whose question is being opened, deleted or resolved right now.
  final busyReports = <String>{};

  Future<void> withReport(Map r, Future<void> Function() action) async {
    final id = r['id'] as String;
    if (busyReports.contains(id)) return;
    setState(() => busyReports.add(id));
    try {
      await action();
    } finally {
      if (mounted) setState(() => busyReports.remove(id));
    }
  }

  Future<void> resolveReports(Iterable<Object?> ids) async {
    try {
      await Future.wait([
        for (final id in ids)
          repo.session.client!.rpc(
            'admin_resolve_report',
            params: {'report_id': id, 'status': 'resolved'},
          ),
      ]);
    } catch (_) {
      if (mounted) showMessage(context, 'Couldn’t resolve this report.');
    }
    if (mounted) setState(load);
  }

  Future<void> editReported(Map r) async {
    final Map<String, dynamic> question;
    try {
      question = await repo.rpc('admin_question_detail', {
        'question_id': r['question_id'],
      });
    } catch (e) {
      if (mounted) {
        showMessage(
          context,
          '$e'.contains('QUESTION_NOT_FOUND')
              ? 'This question was already deleted. You can mark the report resolved.'
              : 'Couldn’t open this question. Try again.',
        );
      }
      return;
    }
    if (mounted) await openEditor(question);
  }

  /// A deleted question needs no more work, so its open reports close too.
  Future<void> deleteReported(Map r, List reports) async {
    if (!await confirmDeleteQuestion(context, repo, r['question_id'])) return;
    if (!mounted) return;
    await resolveReports([
      for (final other in reports)
        if (other['question_id'] == r['question_id'] &&
            other['status'] == 'open')
          other['id'],
    ]);
  }

  Future<void> openBank(String? id, String title) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => AdminDirectory(
          repo: repo,
          categoryId: id,
          title: title,
          initialSearch: id == null ? '' : query,
          userDirectory: section == 3,
        ),
      ),
    );
    if (mounted) setState(load);
  }

  Future<void> importJson() async {
    final message = await Navigator.push(
      context,
      MaterialPageRoute<String>(
        builder: (_) => QuestionImportScreen(repo: repo),
      ),
    );
    if (mounted && message != null) {
      showMessage(context, message);
      setState(load);
    }
  }

  Future<void> roleDialog() async {
    final email = TextEditingController();
    String role = 'editor';
    bool active = true;
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('Add or update an admin'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: email,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Google email address',
                  ),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  initialValue: role,
                  decoration: const InputDecoration(labelText: 'Role'),
                  items: const [
                    DropdownMenuItem(value: 'viewer', child: Text('Viewer')),
                    DropdownMenuItem(value: 'editor', child: Text('Editor')),
                    DropdownMenuItem(
                      value: 'super_admin',
                      child: Text('Super Admin'),
                    ),
                  ],
                  onChanged: (v) => setLocal(() => role = v!),
                ),
                SwitchListTile.adaptive(
                  title: const Text('Active'),
                  value: active,
                  onChanged: (v) => setLocal(() => active = v),
                ),
                const Text(
                  'You can also manage these rows in Supabase → Table Editor → admin_users.',
                  style: TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      try {
        await repo.session.client!.rpc(
          'admin_set_role',
          params: {
            'email': email.text.trim(),
            'role': role,
            'is_active': active,
          },
        );
        if (mounted) setState(load);
      } catch (_) {
        if (mounted) {
          showMessage(
            context,
            'Couldn’t update this role. Check the email and your permissions.',
          );
        }
      }
    }
    email.dispose();
  }

  Future<void> categoryDialog([QuizCategory? category]) async {
    final name = TextEditingController(text: category?.name);
    final slug = TextEditingController(text: category?.slug);
    final color = TextEditingController(
      text: category == null
          ? '#5B4CFF'
          : '#${category.color.toARGB32().toRadixString(16).substring(2)}',
    );
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(category == null ? 'Add a category' : 'Edit category'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: slug,
                decoration: const InputDecoration(labelText: 'Slug'),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: color,
                decoration: const InputDecoration(
                  labelText: 'Colour (#RRGGBB)',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (saved == true) {
      try {
        await repo.session.client!.rpc(
          'admin_save_category',
          params: {
            'payload': {
              if (category != null) 'id': category.id,
              'name': name.text.trim(),
              'slug': slug.text.trim(),
              'color_hex': color.text,
              'icon': category?.slug ?? 'public',
            },
          },
        );
        if (mounted) setState(load);
      } catch (_) {
        if (mounted) {
          showMessage(
            context,
            'Couldn’t save the category. Use a unique slug and valid hex colour.',
          );
        }
      }
    }
    name.dispose();
    slug.dispose();
    color.dispose();
  }

  Future<void> importCsv() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['csv', 'xlsx'],
        withData: true,
      );
      if (picked == null) return;
      final bytes = picked.files.single.bytes;
      if (bytes == null) throw StateError('No bytes');
      final List<List<dynamic>> rows;
      if (picked.files.single.extension == 'xlsx') {
        final workbook = Excel.decodeBytes(bytes);
        rows = workbook.tables.values.first.rows
            .map(
              (row) =>
                  row.map((cell) => cell?.value?.toString() ?? '').toList(),
            )
            .toList();
      } else {
        final source = utf8.decode(bytes).replaceFirst('\uFEFF', '');
        rows = const CsvToListConverter(
          shouldParseNumbers: false,
          eol: '\n',
        ).convert(source.replaceAll('\r\n', '\n'));
      }
      if (rows.length < 2 || rows.length > 501) {
        throw StateError('Use 1–500 rows');
      }
      final header = rows.first.map((v) => v.toString().trim()).toList();
      final valid = <Map<String, dynamic>>[];
      final errors = <String>[];
      for (var i = 1; i < rows.length; i++) {
        final row = {
          for (var j = 0; j < header.length; j++)
            header[j]: j < rows[i].length ? rows[i][j].toString().trim() : '',
        };
        final options = [
          for (final letter in ['a', 'b', 'c', 'd'])
            if ((row['option_$letter'] ?? '').isNotEmpty)
              {
                'option_text': row['option_$letter'],
                'is_correct': row['correct_option']?.toLowerCase() == letter,
              },
        ];
        final subject = (row['subject']?.isNotEmpty ?? false)
            ? row['subject']!
            : (row['category'] ?? '');
        if (subject.isEmpty ||
            (row['topic'] ?? '').isEmpty ||
            (row['question'] ?? '').length < 4 ||
            options.length != 4 ||
            options.where((o) => o['is_correct'] == true).length != 1 ||
            options
                    .map((o) => o['option_text'].toString().toLowerCase())
                    .toSet()
                    .length !=
                options.length ||
            ![
              'easy',
              'medium',
              'hard',
            ].contains(row['difficulty']?.toLowerCase())) {
          errors.add(
            'Row ${i + 1}: check subject, topic, question, four different options, answer and difficulty.',
          );
          continue;
        }
        valid.add({
          'subject': subject,
          'topic': row['topic'],
          'question': row['question'],
          for (final letter in ['a', 'b', 'c', 'd'])
            'option_$letter': row['option_$letter'],
          'correct_answer': row['correct_option']?.toUpperCase(),
          'difficulty': row['difficulty']?.toLowerCase(),
          'explanation': row['explanation'] ?? '',
        });
      }
      if (!mounted) return;
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            '${valid.length} valid · ${errors.length} need attention',
          ),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Valid rows become playable immediately. Unknown subjects or topics are rejected.',
                  ),
                  const SizedBox(height: 16),
                  ...valid.take(5).map((r) => Text('• ${r['question']}')),
                  ...errors
                      .take(20)
                      .map(
                        (e) => Text(
                          e,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: valid.isEmpty
                  ? null
                  : () => Navigator.pop(context, true),
              child: const Text('Import valid rows'),
            ),
          ],
        ),
      );
      if (approved == true) {
        var imported = 0;
        final importErrors = <String>[];
        for (final payload in valid) {
          try {
            await repo.session.client!.rpc(
              'admin_import_questions',
              params: {
                'payload': {
                  'questions': [payload],
                },
              },
            );
            imported++;
          } catch (e) {
            importErrors.add('${payload['question']}: $e');
          }
        }
        if (mounted) {
          showMessage(
            context,
            '$imported of ${valid.length} rows imported. ${importErrors.isEmpty ? '' : importErrors.take(2).join(' ')}',
          );
          setState(load);
        }
      }
    } catch (_) {
      if (mounted) {
        showMessage(
          context,
          'Couldn’t read that CSV. Use the template in docs/import-template.csv, with at most 500 rows.',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final role = ref.watch(sessionProvider).role;
    final content = FutureBuilder(
      key: ValueKey(section),
      future: future,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return EmptyState(
            title: 'This page couldn’t load',
            message: 'Check your connection and current permissions.',
            action: OutlinedButton(
              onPressed: () => setState(load),
              child: const Text('Retry'),
            ),
          );
        }
        if (!snapshot.hasData) return const SkeletonList();
        final d = snapshot.data!;
        return ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    labels[section],
                    style: context.type.headlineMedium,
                  ),
                ),
                if (section == 2 && role.canEdit)
                  IconButton(
                    onPressed: () => categoryDialog(),
                    icon: const Icon(Icons.add_rounded),
                    tooltip: 'Add category',
                  ),
                if (section == 3 && role == AdminRole.superAdmin)
                  IconButton(
                    onPressed: roleDialog,
                    icon: const Icon(Icons.person_add_rounded),
                    tooltip: 'Add or update admin',
                  ),
              ],
            ),
            const SizedBox(height: 20),
            if (section == 1 && role.canEdit) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: () => openEditor(),
                    icon: const Icon(Icons.add),
                    label: const Text('Add question'),
                  ),
                  OutlinedButton.icon(
                    onPressed: importJson,
                    icon: const Icon(Icons.upload_file),
                    label: const Text('Import JSON'),
                  ),
                  TextButton(
                    onPressed: importCsv,
                    child: const Text('CSV / Excel'),
                  ),
                ],
              ),
              const SizedBox(height: 16),
            ],
            if (section == 8) ...[
              const Text(
                'Add YouTube lessons under a subject and topic. To remove one, open its topic and tap the bin.',
              ),
              const SizedBox(height: 16),
              if (role.canEdit) ...[
                FilledButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const AddVideoScreen(),
                    ),
                  ),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Add video'),
                ),
                const SizedBox(height: 12),
              ],
              OutlinedButton.icon(
                onPressed: () => context.push('/videos'),
                icon: const Icon(Icons.video_library_outlined),
                label: Text(
                  role.canEdit ? 'View and remove videos' : 'View videos',
                ),
              ),
            ],
            if (section == 0) ...[
              ArenaPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Question bank',
                      style: context.type.headlineSmall?.copyWith(
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Browse questions by subject and manage publication.',
                      style: TextStyle(color: Colors.white70),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () => select(1),
                      style: FilledButton.styleFrom(
                        backgroundColor: arenaMint,
                        foregroundColor: arenaInk,
                      ),
                      child: const Text('Open question bank'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              Wrap(
                spacing: 16,
                runSpacing: 16,
                children: [
                  for (final item in [
                    ('Students', d['students']),
                    ('Published questions', d['questions']),
                    ('Today’s matches', d['matches']),
                    ('Open reports', d['reports']),
                  ])
                    SizedBox(
                      width: 145,
                      child: ArenaCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${item.$2}',
                              style: context.type.headlineLarge,
                            ),
                            Text(item.$1),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 24),
              Text('Content readiness', style: context.type.titleLarge),
              const SizedBox(height: 12),
              if ((d['short_categories'] as List).isEmpty)
                const ArenaCard(
                  child: Text(
                    'Every active category has enough published questions for a default match.',
                  ),
                )
              else
                ...(d['short_categories'] as List).map(
                  (c) => ListTile(
                    leading: const Icon(Icons.warning_amber_rounded),
                    title: Text(c['name']),
                    subtitle: Text(
                      '${c['count']} published questions · add more before matchmaking.',
                    ),
                  ),
                ),
            ],
            if (section == 1) ...[
              TextField(
                decoration: InputDecoration(
                  labelText: section == 1
                      ? 'Search question text'
                      : 'Search name or email',
                  prefixIcon: const Icon(Icons.search_rounded),
                ),
                onSubmitted: (v) => setState(() {
                  query = v;
                  load();
                }),
              ),
              const SizedBox(height: 16),
            ],
            if (section == 1) ...[
              if ((d['categories'] as List).isEmpty)
                const EmptyState(
                  title: 'No matching questions',
                  message: 'Search another term or add a question.',
                ),
              for (final group in d['categories'])
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.folder_outlined),
                    title: Text(group['name']),
                    subtitle: Text('${group['question_count']} questions'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => openBank(group['id'], group['name']),
                  ),
                ),
            ],
            if (section == 2)
              ...(d['categories'] as List<QuizCategory>).map(
                (c) => ListTile(
                  leading: Icon(c.icon, color: c.color),
                  title: Text(c.name),
                  subtitle: Text(c.slug),
                  trailing: role.canEdit
                      ? const Icon(Icons.edit_outlined)
                      : null,
                  onTap: role.canEdit ? () => categoryDialog(c) : null,
                ),
              ),
            if (section == 3) ...[
              ArenaCard(
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.people_alt_outlined),
                  title: const Text('Learner directory'),
                  subtitle: const Text(
                    'Search profiles and export learner data',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => openBank(null, 'Learner directory'),
                ),
              ),
              const SizedBox(height: 16),
              if (role == AdminRole.superAdmin) ...[
                Text('Academy staff', style: context.type.titleLarge),
                const SizedBox(height: 12),
                ...(d['admins'] as List).map(
                  (a) => ListTile(
                    leading: const Icon(Icons.admin_panel_settings_rounded),
                    title: Text(a['email']),
                    subtitle: Text(
                      '${a['role']} · ${a['is_active'] == true ? 'active' : 'inactive'}',
                    ),
                  ),
                ),
                const Divider(height: 32),
              ],
            ],
            if (section == 4) ...[
              if ((d['reports'] as List).isEmpty)
                const EmptyState(
                  title: 'All clear',
                  message: 'Question reports from students will appear here.',
                  icon: Icons.fact_check_rounded,
                ),
              ...(d['reports'] as List).map(
                (r) => ArenaCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(r['question_text'], style: context.type.titleMedium),
                      Text('${r['reason']} · ${r['status']}'),
                      if (r['note'] != null) Text(r['note']),
                      if (role.canEdit && r['status'] == 'open')
                        Wrap(
                          spacing: 8,
                          children: [
                            if (r['question_id'] != null)
                              QuestionActions(
                                onEdit: busyReports.contains(r['id'])
                                    ? null
                                    : () =>
                                          withReport(r, () => editReported(r)),
                                onDelete: busyReports.contains(r['id'])
                                    ? null
                                    : () => withReport(
                                        r,
                                        () => deleteReported(r, d['reports']),
                                      ),
                              ),
                            TextButton(
                              onPressed: busyReports.contains(r['id'])
                                  ? null
                                  : () => withReport(
                                      r,
                                      () => resolveReports([r['id']]),
                                    ),
                              child: const Text('Mark resolved'),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
            ],
            if (section == 6) ...[
              const Text(
                'A balanced question set for each day. Challenges lock when a student starts.',
              ),
              const SizedBox(height: 16),
              ...(d['days'] as List).map(
                (day) => ListTile(
                  leading: const Icon(Icons.calendar_today_rounded),
                  title: Text(day['day'].toString().split('T').first),
                  subtitle: Text(day['title'] ?? 'No challenge scheduled'),
                  trailing: role.canEdit
                      ? TextButton(
                          onPressed: () async {
                            final title = TextEditingController(
                              text: day['title'] ?? 'Your daily four',
                            );
                            final approved = await showDialog<bool>(
                              context: context,
                              builder: (context) => AlertDialog(
                                title: const Text('Schedule daily challenge'),
                                content: TextField(
                                  controller: title,
                                  decoration: const InputDecoration(
                                    labelText: 'Challenge title',
                                  ),
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(context, false),
                                    child: const Text('Cancel'),
                                  ),
                                  FilledButton(
                                    onPressed: () =>
                                        Navigator.pop(context, true),
                                    child: const Text('Auto-fill & schedule'),
                                  ),
                                ],
                              ),
                            );
                            if (approved == true) {
                              try {
                                await repo.session.client!.rpc(
                                  'admin_schedule_daily',
                                  params: {
                                    'day': day['day']
                                        .toString()
                                        .split('T')
                                        .first,
                                    'title': title.text,
                                  },
                                );
                                if (mounted) setState(load);
                              } catch (_) {
                                if (context.mounted) {
                                  showMessage(
                                    context,
                                    'Couldn’t schedule this day. It may already have participants.',
                                  );
                                }
                              }
                            }
                            title.dispose();
                          },
                          child: Text(
                            day['id'] == null ? 'Schedule' : 'Edit title',
                          ),
                        )
                      : null,
                ),
              ),
            ],
            if (section == 7) ...[
              Text('Category popularity', style: context.type.titleLarge),
              ...(d['categories'] as List).map(
                (c) => ListTile(
                  title: Text(c['name']),
                  trailing: Text('${c['matches']} matches'),
                ),
              ),
              const SizedBox(height: 24),
              Text('Question performance', style: context.type.titleLarge),
              if ((d['questions'] as List).isEmpty)
                const EmptyState(
                  title: 'A clearer picture, with every round',
                  message:
                      'Accuracy and response-time insights appear after battles.',
                ),
              ...(d['questions'] as List).map(
                (q) => ListTile(
                  title: Text(q['question_text']),
                  subtitle: Text(
                    '${q['attempts']} answers · ${q['accuracy']}% accuracy · ${q['average_ms']} ms average',
                  ),
                  leading:
                      (q['accuracy'] as num) < 10 || (q['accuracy'] as num) > 95
                      ? const Icon(Icons.flag_outlined)
                      : const Icon(Icons.insights_rounded),
                ),
              ),
              const SizedBox(height: 24),
              Text('Playing hours · IST', style: context.type.titleLarge),
              ...(d['hours'] as List).map(
                (h) => ListTile(
                  title: Text('${h['hour']}:00'),
                  trailing: Text('${h['matches']} matches'),
                ),
              ),
            ],
            if (section == 5) ...[
              const Text('Only Super Admins can change app settings.'),
              const SizedBox(height: 16),
              for (final key in [
                'search_timeout_seconds',
                'questions_per_match',
                'label_bots',
                'maintenance_mode',
              ])
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(key.replaceAll('_', ' ')),
                  subtitle: Text('${d[key]}'),
                  trailing:
                      role == AdminRole.superAdmin &&
                          ![
                            'questions_per_match',
                            'search_timeout_seconds',
                          ].contains(key)
                      ? IconButton(
                          icon: const Icon(Icons.edit_outlined),
                          tooltip: 'Edit ${key.replaceAll('_', ' ')}',
                          onPressed: () async {
                            final controller = TextEditingController(
                              text: '${d[key]}',
                            );
                            final value = await showDialog<String>(
                              context: context,
                              builder: (context) => AlertDialog(
                                title: Text(key.replaceAll('_', ' ')),
                                content: TextField(
                                  controller: controller,
                                  decoration: const InputDecoration(
                                    labelText: 'Value (number or true/false)',
                                  ),
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(context),
                                    child: const Text('Cancel'),
                                  ),
                                  FilledButton(
                                    onPressed: () =>
                                        Navigator.pop(context, controller.text),
                                    child: const Text('Save'),
                                  ),
                                ],
                              ),
                            );
                            if (value != null) {
                              try {
                                await repo.session.client!.rpc(
                                  'admin_save_setting',
                                  params: {
                                    'key': key,
                                    'value': jsonDecode(value),
                                  },
                                );
                                if (mounted) setState(load);
                              } catch (_) {
                                if (context.mounted) {
                                  showMessage(
                                    context,
                                    'That value isn’t valid for this setting.',
                                  );
                                }
                              }
                            }
                            controller.dispose();
                          },
                        )
                      : null,
                ),
            ],
            const SizedBox(height: 32),
          ],
        );
      },
    );
    return Scaffold(
      appBar: ArenaBar(title: const Text('Academy workspace')),
      body: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 1024) {
            return Row(
              children: [
                NavigationRail(
                  selectedIndex: section,
                  onDestinationSelected: select,
                  labelType: NavigationRailLabelType.all,
                  destinations: [
                    for (var i = 0; i < labels.length; i++)
                      NavigationRailDestination(
                        icon: Icon(icons[i]),
                        label: Text(labels[i]),
                      ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: content),
              ],
            );
          }
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: DropdownButtonFormField<int>(
                  initialValue: section,
                  key: ValueKey(section),
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Workspace section',
                  ),
                  items: [
                    for (var i = 0; i < labels.length; i++)
                      DropdownMenuItem(
                        value: i,
                        child: Row(
                          children: [
                            Icon(icons[i], size: 18),
                            const SizedBox(width: 10),
                            Text(labels[i]),
                          ],
                        ),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) select(value);
                  },
                ),
              ),
              Expanded(child: content),
            ],
          );
        },
      ),
    );
  }
}
