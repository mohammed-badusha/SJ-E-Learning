import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quiz_arena/core/audio/audio_controller.dart';
import 'package:quiz_arena/core/env.dart';
import 'package:quiz_arena/core/theme.dart';
import 'package:quiz_arena/features/auth/data/session.dart';
import 'package:quiz_arena/features/auth/domain/models.dart';
import 'package:quiz_arena/features/settings/presentation/settings_screen.dart';
import 'support/fake_audio.dart';
import 'support/load_fonts.dart';

final shots = Platform.environment['SHOTS'];

class Student extends SessionController {
  Student() : super(null) {
    profile = const Profile(
      id: 'student',
      fullName: 'Alex Learner',
      profileCompleted: true,
    );
  }
  int signOuts = 0;
  @override
  Future<void> signOut() async => signOuts++;
}

void main() {
  setUpAll(loadAppFonts);

  test('The version in Settings matches the app being built', () {
    final version = RegExp(
      r'^version: (\S+)',
      multiLine: true,
    ).firstMatch(File('pubspec.yaml').readAsStringSync())!.group(1);
    expect(Env.appVersion, version);
  });

  late List<Uri> opened;
  late List<String> shared;

  Future<Student> pump(
    WidgetTester tester, {
    bool canOpen = true,
    AdminRole role = AdminRole.student,
    Brightness brightness = Brightness.light,
    double height = 1400,
    double scale = 1,
  }) async {
    tester.view.physicalSize = Size(375, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    opened = [];
    shared = [];
    final session = Student()..role = role;
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
        child: ProviderScope(
          overrides: [
            sessionProvider.overrideWith((_) => session),
            audioBackendProvider.overrideWith((_) => FakeAudioBackend()),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: arenaTheme(brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: SettingsScreen(
              openLink: (link) async {
                opened.add(link);
                return canOpen;
              },
              shareText: (text) async => shared.add(text),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return session;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(finder, 200);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  for (final brightness in Brightness.values) {
    testWidgets('Settings fit in ${brightness.name}', (tester) async {
      await pump(tester, brightness: brightness);
      expect(find.text('SJ E-Learning · Version 0.1.2 (10)'), findsOneWidget);
      expect(find.textContaining('India (+91)'), findsNothing);
      expect(find.text('Preview answer sound'), findsNothing);
      expect(find.text('Admin panel'), findsNothing);
      expect(tester.takeException(), isNull);
      if (shots == null) return;
      await tester.runAsync(() async {
        final image = await tester
            .renderObject<RenderRepaintBoundary>(
              find.byKey(const ValueKey('shot')),
            )
            .toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
          '$shots/settings-${brightness.name}.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
      });
    });
  }

  testWidgets('Links and sharing work on a small phone with large text', (
    tester,
  ) async {
    await pump(tester, height: 640, scale: 1.3);
    await tap(tester, find.text('Rate or update the app'));
    await tap(tester, find.text('Share with friends'));
    await tap(tester, find.text('Privacy policy'));
    expect(opened.map((l) => '$l'), [Env.storeUrl, Env.privacyUrl]);
    expect(shared.single, contains(Env.storeUrl));
    expect(tester.takeException(), isNull);
  });

  testWidgets('A page that will not open is explained', (tester) async {
    await pump(tester, canOpen: false);
    await tap(tester, find.text('Privacy policy'));
    expect(find.textContaining('Couldn’t open the page'), findsOneWidget);
  });

  testWidgets('Sign out asks first', (tester) async {
    final session = await pump(tester);
    await tap(tester, find.text('Sign out'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(session.signOuts, 0);
    await tap(tester, find.text('Sign out'));
    await tester.tap(find.text('Sign out').last);
    await tester.pumpAndSettle();
    expect(session.signOuts, 1);
  });

  testWidgets('Admins still reach the admin panel', (tester) async {
    await pump(tester, role: AdminRole.editor);
    expect(find.text('Admin panel'), findsOneWidget);
  });
}
