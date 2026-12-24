import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/env.dart';
import '../../../core/theme.dart';
import '../../../shared/widgets.dart';
import '../../../shared/player_avatar.dart';
import '../../../shared/arena_panel.dart';
import '../../../shared/audio_controls.dart';
import '../../auth/data/session.dart';

Future<bool> _openOutside(Uri link) =>
    launchUrl(link, mode: LaunchMode.externalApplication);
Future<void> _shareText(String text) => Share.share(text);

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({
    super.key,
    this.openLink = _openOutside,
    this.shareText = _shareText,
  });
  final Future<bool> Function(Uri link) openLink;
  final Future<void> Function(String text) shareText;

  Future<void> open(BuildContext context, String link) async {
    var opened = false;
    try {
      opened = await openLink(Uri.parse(link));
    } catch (_) {
      // Handled below: a phone may have no browser or Play Store.
    }
    if (!opened && context.mounted) {
      showMessage(context, 'Couldn’t open the page. Please try again.');
    }
  }

  Future<void> share(BuildContext context) async {
    try {
      await shareText(
        'Practise for SSC and PSC exams with me on ${Env.appName}: ${Env.storeUrl}',
      );
    } catch (_) {
      if (context.mounted) {
        showMessage(context, 'Couldn’t open sharing. Please try again.');
      }
    }
  }

  Future<void> signOut(BuildContext context, SessionController session) async {
    if (!session.preview) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Sign out?'),
          content: const Text(
            'Your progress is saved. Sign in again any time to continue.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Sign out'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    await session.signOut();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => Scaffold(
        appBar: ArenaBar(title: const Text('Settings')),
        body: PageBody(
          maxWidth: 700,
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              if (session.error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Text(session.error!),
                ),
              ArenaPanel(
                child: Row(
                  children: [
                    ArenaPortrait(
                      accent: arenaMint,
                      child: PlayerAvatar(
                        name: session.profile?.fullName ?? 'Learner',
                        reference: session.profile?.avatarUrl,
                        size: 54,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            session.profile?.fullName ?? 'Player',
                            style: context.type.titleLarge?.copyWith(
                              color: Colors.white,
                            ),
                          ),
                          Text(
                            session.preview
                                ? 'Preview account'
                                : session.profile?.phone ?? 'Player profile',
                            style: const TextStyle(color: Colors.white70),
                          ),
                        ],
                      ),
                    ),
                    if (!session.preview)
                      IconButton(
                        tooltip: 'Edit player profile',
                        color: Colors.white,
                        onPressed: () => context.push('/edit-profile'),
                        icon: const Icon(Icons.edit_outlined),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              Text('Appearance', style: context.type.titleMedium),
              const SizedBox(height: 8),
              ArenaCard(
                padding: const EdgeInsets.all(14),
                child: Wrap(
                  spacing: 7,
                  runSpacing: 6,
                  children: [
                    for (final option in [
                      (
                        ThemeMode.system,
                        'System',
                        Icons.brightness_auto_outlined,
                      ),
                      (ThemeMode.light, 'Light', Icons.light_mode_outlined),
                      (ThemeMode.dark, 'Dark', Icons.dark_mode_outlined),
                    ])
                      ChoiceChip(
                        avatar: Icon(option.$3, size: 16),
                        label: Text(option.$2),
                        selected: session.themeMode == option.$1,
                        onSelected: (_) => session.setTheme(option.$1),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              ArenaCard(
                child: Column(
                  children: [
                    const AudioSettings(),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Vibration'),
                      subtitle: const Text('When choosing an answer'),
                      value: session.haptics,
                      onChanged: session.setHaptics,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              Text('About', style: context.type.titleMedium),
              const SizedBox(height: 8),
              ArenaCard(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  children: [
                    for (final (icon, title, detail, action) in [
                      if (session.role.isAdmin)
                        (
                          Icons.admin_panel_settings_outlined,
                          'Admin panel',
                          'Questions, reports and users',
                          () => context.go('/admin'),
                        ),
                      (
                        Icons.star_outline_rounded,
                        'Rate or update the app',
                        'Opens Google Play',
                        () => open(context, Env.storeUrl),
                      ),
                      (
                        Icons.share_outlined,
                        'Share with friends',
                        'Send the app link',
                        () => share(context),
                      ),
                      (
                        Icons.privacy_tip_outlined,
                        'Privacy policy',
                        'How your data is used',
                        () => open(context, Env.privacyUrl),
                      ),
                    ])
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20,
                        ),
                        leading: Icon(icon),
                        title: Text(title),
                        subtitle: Text(detail),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: action,
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              OutlinedButton.icon(
                onPressed: () => signOut(context, session),
                icon: const Icon(Icons.logout_rounded),
                label: Text(session.preview ? 'Exit preview' : 'Sign out'),
              ),
              if (!session.preview)
                TextButton.icon(
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Delete my account'),
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                  ),
                  onPressed: () async {
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('Delete your account?'),
                        content: const Text(
                          'Your personal data, practice records and daily attempts will be removed. Battle history will remain anonymous. This can’t be undone.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: const Text('Keep my account'),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(context, true),
                            child: const Text('Delete my account'),
                          ),
                        ],
                      ),
                    );
                    if (confirmed != true) return;
                    try {
                      final response = await session.client!.functions.invoke(
                        'delete_account',
                      );
                      if (response.status != 200) {
                        throw StateError('Deletion failed');
                      }
                      await session.signOut();
                    } catch (_) {
                      if (context.mounted) {
                        showMessage(
                          context,
                          'Account deletion couldn’t finish. Please retry or contact the academy.',
                        );
                      }
                    }
                  },
                ),
              const SizedBox(height: 16),
              Text(
                '${Env.appName} · Version ${Env.appVersion.replaceFirst('+', ' (')})',
                textAlign: TextAlign.center,
                style: TextStyle(color: context.tokens.muted, fontSize: 13),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
