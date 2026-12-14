import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme.dart';
import '../../../shared/arena_panel.dart';
import '../data/daily_match_chances.dart';

/// A day starts with five coins, each worth one entry fee.
const _dailyCoinSlots = 5;

class DailyMatchEntry extends ConsumerWidget {
  const DailyMatchEntry({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chances = ref.watch(dailyMatchChancesProvider);
    return ListenableBuilder(
      listenable: chances,
      builder: (context, _) {
        final coins = chances.value?.coins;
        final held = (coins ?? 0) ~/ matchEntryCoins;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Your coins',
                    style: TextStyle(
                      color: Colors.white70,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  '${coins ?? '…'}',
                  key: const Key('coin-total'),
                  semanticsLabel: '${coins ?? 'Loading'} coins left today',
                  style: const TextStyle(
                    color: ArenaTokens.gold,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            // Before the server answers, faded gold: grey would read as "spent".
            ExcludeSemantics(
              child: Opacity(
                opacity: coins == null ? .4 : 1,
                child: Row(
                  children: [
                    for (var slot = 0; slot < _dailyCoinSlots; slot++)
                      Expanded(
                        child: _CoinSlot(held: coins == null || slot < held),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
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
                disabledBackgroundColor: Colors.white12,
                disabledForegroundColor: Colors.white54,
                minimumSize: const Size.fromHeight(44),
              ),
              icon: const Icon(Icons.bolt_rounded),
              label: const Text('Play 1v1'),
            ),
            const SizedBox(height: 6),
            if (coins != null && coins < matchEntryCoins)
              const FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  dailyMatchLimitMessage,
                  style: TextStyle(color: Colors.white, fontSize: 13),
                ),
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
              // One line on narrow phones too, so the card keeps its height.
              const FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  'Lose a match and 1 coin goes · Coin refresh at 12 AM',
                  style: TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// One entry fee: gold while the student holds it, grey once it is gone.
class _CoinSlot extends StatelessWidget {
  const _CoinSlot({required this.held});
  final bool held;

  static const _grey = ColorFilter.matrix(<double>[
    .2126, .7152, .0722, 0, 0, //
    .2126, .7152, .0722, 0, 0, //
    .2126, .7152, .0722, 0, 0, //
    0, 0, 0, .3, 0,
  ]);

  @override
  Widget build(BuildContext context) {
    final coin = Image.asset(
      'assets/images/sj-coin.png',
      width: 38,
      height: 38,
    );
    return Column(
      children: [
        held ? coin : ColorFiltered(colorFilter: _grey, child: coin),
        const SizedBox(height: 2),
        Text(
          '$matchEntryCoins',
          style: TextStyle(
            color: held ? ArenaTokens.gold : Colors.white38,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
