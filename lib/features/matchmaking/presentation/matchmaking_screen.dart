import 'dart:async';
import '../../../shared/arena_panel.dart';
import 'search_pulse.dart';
import '../../../shared/player_avatar.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/theme.dart';
import '../../../core/audio/audio_controller.dart';
import '../../../shared/widgets.dart';
import '../../../shared/audio_controls.dart';
import '../../auth/data/session.dart';
import '../../practice/data/quiz_repository.dart';
import '../data/daily_match_chances.dart';

class MatchmakingScreen extends ConsumerStatefulWidget {
  const MatchmakingScreen({super.key, this.category = 'mixed', this.subtopic});
  final String category;
  final String? subtopic;
  @override
  ConsumerState<MatchmakingScreen> createState() => _MatchmakingState();
}

class _MatchmakingState extends ConsumerState<MatchmakingScreen> {
  Timer? timer, botTimer;
  RealtimeChannel? channel;
  String? error;
  bool cancelled = false, busy = false, navigated = false, queueJoined = false;
  bool limitReached = false;
  late QuizRepository repo;
  late AudioController audio;
  @override
  void initState() {
    super.initState();
    repo = QuizRepository(ref.read(sessionProvider));
    audio = ref.read(audioProvider)..enterGame(this);
    if (!repo.session.preview) start();
  }

  void openMatch(String id) {
    if (!mounted || cancelled || navigated) return;
    navigated = true;
    unawaited(ref.read(dailyMatchChancesProvider).refresh(afterChange: true));
    audio.play(GameCue.matchFound, eventId: 'battle:$id:found');
    timer?.cancel();
    botTimer?.cancel();
    context.replace('/battle/$id');
  }

  Future<void> start() async {
    setState(() => error = null);
    try {
      channel = repo.session.client!.channel(
        'user:${repo.session.profile!.id}',
        opts: const RealtimeChannelConfig(private: true),
      );
      channel!
          .onBroadcast(
            event: 'match_found',
            callback: (payload) {
              final id = payload['match_id'];
              if (id is String) openMatch(id);
            },
          )
          .subscribe();
      await poll();
      if (!mounted || cancelled || navigated || limitReached) return;
      // Realtime delivers match_found; this slower poll only recovers a missed
      // event. The bot start below is scheduled for the exact timeout instead.
      timer = Timer.periodic(const Duration(seconds: 4), (_) => poll());
    } catch (_) {
      if (mounted) {
        setState(
          () => error =
              'We couldn’t join the queue. Check your connection and retry.',
        );
      }
    }
  }

  Future<void> poll() async {
    if (busy || cancelled || navigated || limitReached) return;
    busy = true;
    try {
      final result = queueJoined
          ? await repo.rpc('get_matchmaking_status')
          : await repo.rpc('join_matchmaking', {
              'category_id': widget.category == 'mixed'
                  ? null
                  : widget.category,
              'subtopic_id': widget.subtopic,
            });
      if (result['match_id'] != null) {
        openMatch(result['match_id']);
        return;
      }
      if (!mounted || cancelled || navigated) return;
      if (result['joined_at'] == null) {
        // A stale queue entry was removed while Realtime was disconnected.
        // Join again on the next fallback check.
        queueJoined = false;
        return;
      }
      queueJoined = true;
      if (error != null) setState(() => error = null);
      final joined = DateTime.parse(result['joined_at']);
      final server = DateTime.parse(result['server_now']);
      final timeout = result['search_timeout_seconds'] as int;
      final expiresAt = joined.add(Duration(seconds: timeout));
      if (server.isBefore(expiresAt)) {
        botTimer?.cancel();
        botTimer = Timer(
          expiresAt.difference(server) + const Duration(milliseconds: 150),
          poll,
        );
      } else {
        final bot = await repo.rpc('start_bot_match');
        if (bot['match_id'] != null) openMatch(bot['match_id']);
      }
    } catch (e) {
      if (mounted && e.toString().contains('DAILY_MATCH_LIMIT_REACHED')) {
        limitReached = true;
        timer?.cancel();
        botTimer?.cancel();
        unawaited(
          ref.read(dailyMatchChancesProvider).refresh(afterChange: true),
        );
      }
      if (mounted) {
        setState(
          () => error = limitReached
              ? dailyMatchLimitMessage
              : e.toString().contains('NOT_ENOUGH_QUESTIONS')
              ? 'There aren’t enough published questions in this topic yet. Try another category.'
              : 'Connection interrupted. Reconnecting to your queue…',
        );
      }
    } finally {
      busy = false;
    }
  }

  Future<void> cancel() async {
    if (cancelled || navigated) return;
    cancelled = true;
    timer?.cancel();
    botTimer?.cancel();
    if (!repo.session.preview) {
      try {
        await repo.session.client!.rpc('leave_matchmaking');
      } catch (_) {}
    }
    if (mounted) context.pop();
  }

  @override
  void dispose() {
    audio.leaveGame(this);
    timer?.cancel();
    botTimer?.cancel();
    if (channel != null) repo.session.client!.removeChannel(channel!);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) cancel();
    },
    child: Scaffold(
      appBar: ArenaBar(
        title: const Text('Finding your match'),
        actions: const [GameAudioButton()],
        leading: IconButton(
          onPressed: cancel,
          icon: const Icon(Icons.close_rounded),
          tooltip: 'Cancel matchmaking',
        ),
      ),
      body: PageBody(
        maxWidth: 560,
        child: CustomScrollView(
          slivers: [
            SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
                child: Column(
                  children: [
                    Expanded(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 420),
                          child: ArenaPanel(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Matchmaking',
                                  style: context.type.bodySmall?.copyWith(
                                    color: arenaMint,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Finding your opponent',
                                  textAlign: TextAlign.center,
                                  style: context.type.headlineSmall?.copyWith(
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 24),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: Column(
                                        children: [
                                          ArenaPortrait(
                                            accent: arenaLilac,
                                            child: PlayerAvatar(
                                              reference: repo
                                                  .session
                                                  .profile!
                                                  .avatarUrl,
                                              name: repo
                                                  .session
                                                  .profile!
                                                  .fullName,
                                              size: 62,
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          Text(
                                            repo.session.profile!.firstName,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          Text(
                                            '${repo.session.profile!.tier} · You',
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                              color: arenaLilac,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const Padding(
                                      padding: EdgeInsets.only(top: 22),
                                      child: Text(
                                        'VS',
                                        style: TextStyle(
                                          fontStyle: FontStyle.italic,
                                          fontWeight: FontWeight.w800,
                                          color: ArenaTokens.gold,
                                        ),
                                      ),
                                    ),
                                    const Expanded(
                                      child: Column(
                                        children: [
                                          SearchPulse(color: arenaMint),
                                          SizedBox(height: 10),
                                          Text(
                                            'Opponent',
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          Text(
                                            'Searching…',
                                            style: TextStyle(color: arenaMint),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 12),
                      Text(error!, textAlign: TextAlign.center),
                      if (!limitReached)
                        TextButton(
                          onPressed: poll,
                          child: const Text('Retry connection'),
                        ),
                    ],
                    if (repo.session.preview) ...[
                      PrimaryButton(
                        label: 'Try a preview round',
                        onPressed: () => context.replace('/quiz?mode=practice'),
                      ),
                      const SizedBox(height: 12),
                    ],
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: cancel,
                        child: const Text('Cancel search'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
