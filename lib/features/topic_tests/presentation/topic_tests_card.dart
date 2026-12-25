import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme.dart';
import '../../../shared/arena_panel.dart';
import '../../../shared/widgets.dart';

/// The Home entry point to topic tests.
class TopicTestsCard extends StatelessWidget {
  const TopicTestsCard({super.key});

  @override
  Widget build(BuildContext context) => ArenaCard(
    padding: EdgeInsets.zero,
    child: InkWell(
      onTap: () => context.push('/topic-tests'),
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
                Icons.fact_check_outlined,
                color: arenaMint,
                size: 28,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Topic tests', style: context.type.titleMedium),
                  const SizedBox(height: 2),
                  Text(
                    'One test a day in every topic',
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
