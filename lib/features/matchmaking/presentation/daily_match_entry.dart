import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme.dart';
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
        final coins = chances.value?.coins;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.monetization_on_rounded,
                  color: ArenaTokens.gold,
                  size: 20,
                ),
                const SizedBox(width: 6),
                Text(
                  '${coins ?? '…'} coins',
                  semanticsLabel: '${coins ?? 'Loading'} coins left today',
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
            const SizedBox(height: 8),
            if (coins != null && coins < matchEntryCoins)
              const Text(
                dailyMatchLimitMessage,
                style: TextStyle(color: Colors.white),
              )
            else if (chances.failed)
              TextButton(
                onPressed: chances.refresh,
                child: const Text(
                  'Couldn’t load coins. Retry',
                  style: TextStyle(color: Colors.white),
                ),
              )
            else
              const Text(
                'Lose a match and you lose $matchEntryCoins coins.',
                style: TextStyle(color: Colors.white70),
              ),
          ],
        );
      },
    );
  }
}
