import 'package:material_ui/material_ui.dart';
import '../../../shared/widgets.dart';
import '../../practice/data/quiz_repository.dart';

/// Asks first, then removes a question from future quizzes.
/// Returns true once the question is gone.
Future<bool> confirmDeleteQuestion(
  BuildContext context,
  QuizRepository repo,
  String id,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Delete question?'),
      content: const Text(
        'This question will be removed from future quizzes. Past matches and Daily Challenges will keep their saved copies.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return false;
  try {
    // Answers with a plain true or false, so it can't go through repo.rpc,
    // which expects an object. False means it was already deleted.
    await repo.session.client!.rpc(
      'admin_archive_question',
      params: {'question_id': id},
    );
    if (context.mounted) {
      showMessage(context, 'Question deleted from future quizzes.');
    }
    return true;
  } catch (_) {
    if (context.mounted) {
      showMessage(context, 'Couldn’t delete this question. Please retry.');
    }
    return false;
  }
}

class QuestionActions extends StatelessWidget {
  const QuestionActions({
    super.key,
    required this.onEdit,
    required this.onDelete,
  });
  final VoidCallback? onEdit, onDelete;
  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    children: [
      TextButton.icon(
        onPressed: onEdit,
        icon: const Icon(Icons.edit_outlined),
        label: const Text('Edit'),
      ),
      TextButton.icon(
        onPressed: onDelete,
        icon: const Icon(Icons.delete_outline),
        label: const Text('Delete'),
        style: TextButton.styleFrom(
          foregroundColor: Theme.of(context).colorScheme.error,
        ),
      ),
    ],
  );
}
