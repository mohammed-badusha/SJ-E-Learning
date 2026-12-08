import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../shared/arena_panel.dart';
import '../data/daily_match_chances.dart';

class DailyMatchEntry extends ConsumerWidget {
  const DailyMatchEntry({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chances = ref.watch(dailyMatchChancesProvider);
    return ListenableBuilder(
      listenable: chances,
      builder: (context, _) {
        final remaining = chances.value?.remaining;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.favorite_rounded,
                  color: Color(0xFFFF6B81),
                  size: 20,
                ),
                const SizedBox(width: 6),
                Text(
                  '${remaining ?? '…'}/5',
                  semanticsLabel:
                      '${remaining ?? 'Loading'} of 5 daily chances remaining',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: chances.canPlay
                  ? () async {
                      await context.push('/matchmaking');
                      if (context.mounted) {
                        await chances.refresh(afterChange: true);
                      }
                    }
                  : null,
              style: FilledButton.styleFrom(
                backgroundColor: arenaMint,
                foregroundColor: arenaInk,
              ),
              icon: const Icon(Icons.bolt_rounded),
              label: const Text('Play 1v1'),
            ),
            if (remaining == 0) ...[
              const SizedBox(height: 8),
              const Text(
                dailyMatchLimitMessage,
                style: TextStyle(color: Colors.white),
              ),
            ] else if (chances.failed)
              TextButton(
                onPressed: chances.refresh,
                child: const Text(
                  'Couldn’t load chances. Retry',
                  style: TextStyle(color: Colors.white),
                ),
              ),
          ],
        );
      },
    );
  }
}
