import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multipad/l10n/app_localizations.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/screens/splash_screen.dart';
import 'package:multipad/services/native_bridge_service.dart';
import 'package:multipad/services/update_service.dart';
import 'package:multipad/widgets/update_dialog.dart';
import 'package:provider/provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.multipad.multipad/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('multipad_m3_test_');
    NativeBridgeService.resetForTesting();
    SplashScreen.debugDisableAnimations = false;
  });

  tearDown(() {
    NativeBridgeService.resetForTesting();
    SplashScreen.debugDisableAnimations = false;
    messenger.setMockMethodCallHandler(channel, null);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('Feature 14: macOS Updater Hardening', () {
    test('getMacOsAppBundlePath guards AppTranslocation and resolves .app bundles', () {
      expect(
        UpdateService.getMacOsAppBundlePath(
          executablePath:
              '/private/var/folders/xx/yy/T/AppTranslocation/1234-ABCD/d/MultiPad.app/Contents/MacOS/multipad',
        ),
        '/Applications/MultiPad.app',
      );
      expect(
        UpdateService.getMacOsAppBundlePath(
          executablePath: '/Users/alice/Applications/MultiPad.app/Contents/MacOS/multipad',
        ),
        '/Users/alice/Applications/MultiPad.app',
      );
    });

    test('installMacOsInPlace uses mktemp -d, strips quarantine, handles non-writable target, and passes bash -n', () async {
      final launched = <(String, List<String>)>[];
      await UpdateService.installMacOsInPlace(
        '/tmp/MultiPad-macOS.dmg',
        processPid: 77777,
        exitOnComplete: false,
        tempDirProvider: () async => tempDir,
        detachedStarter: (exe, args) async => launched.add((exe, args)),
      );

      expect(launched.length, 1);
      final scriptPath = launched.single.$2.first;
      final content = File(scriptPath).readAsStringSync();

      expect(content, contains('mktemp -d'));
      expect(content, contains('com.apple.quarantine'));
      expect(content, contains('osascript -'));
      expect(content, contains(r'$HOME/Applications'));
      expect(content, contains('trap cleanup EXIT'));

      if (Platform.isMacOS || Platform.isLinux) {
        final syntaxCheck = await Process.run('/bin/bash', ['-n', scriptPath]);
        expect(syntaxCheck.exitCode, 0, reason: '${syntaxCheck.stderr}');
      }
    });

    test('installMacOsInPlace safely quotes spaces, quotes, dollar vars, backticks, and backslashes under bash -n', () async {
      final launched = <(String, List<String>)>[];
      const trickyPkg =
          r'''/tmp/My 'Special' "Pkg" $VAR `id` \dir/MultiPad"1.5.dmg''';
      const trickyTarget =
          r'''/Applications/MultiPad 'Test' "App" $HOME `uname`.app''';

      await UpdateService.installMacOsInPlace(
        trickyPkg,
        targetAppPath: trickyTarget,
        processPid: 77777,
        exitOnComplete: false,
        tempDirProvider: () async => tempDir,
        detachedStarter: (exe, args) async => launched.add((exe, args)),
      );

      final scriptPath = launched.single.$2.first;
      final content = File(scriptPath).readAsStringSync();

      if (Platform.isMacOS || Platform.isLinux) {
        final syntaxCheck = await Process.run('/bin/bash', ['-n', scriptPath]);
        expect(syntaxCheck.exitCode, 0, reason: '${syntaxCheck.stderr}');

        final pkgLine = content
            .split('\n')
            .firstWhere((l) => l.startsWith('PKG='));
        final targetLine = content
            .split('\n')
            .firstWhere((l) => l.startsWith('TARGET='));

        final evalResult = await Process.run('/bin/bash', [
          '-c',
          '$pkgLine\n$targetLine\nprintf "%s\\n%s" "\$PKG" "\$TARGET"',
        ]);
        expect(evalResult.exitCode, 0, reason: '${evalResult.stderr}');
        final lines = (evalResult.stdout as String).split('\n');
        expect(lines.length, 2);
        expect(lines[0], trickyPkg);
        expect(lines[1], trickyTarget);
      }
    });

    test('installMacOsInPlace elevated osascript rolls back dstApp on ditto failure and triggers HOME/Applications fallback', () async {
      if (!Platform.isMacOS) return;

      final simRoot = Directory('${tempDir.path}/sim')..createSync();
      final protectedApps = Directory('${simRoot.path}/ProtectedApps')..createSync();
      final targetApp = Directory('${protectedApps.path}/MultiPad.app')..createSync();
      final targetPlist = File('${targetApp.path}/Contents/Info.plist')
        ..createSync(recursive: true)
        ..writeAsStringSync('OLD_V14');
      final fakeHome = Directory('${simRoot.path}/home')..createSync();
      final simTmp = Directory('${simRoot.path}/tmp')..createSync();
      final dmgPayload = Directory('${simRoot.path}/dmg_payload/MultiPad.app')..createSync(recursive: true);
      File('${dmgPayload.path}/Contents/Info.plist')
        ..createSync(recursive: true)
        ..writeAsStringSync('NEW_V15');
      final dmgFile = File('${simRoot.path}/MultiPad-macOS.dmg')..writeAsStringSync('fake-dmg');

      final shimBin = Directory('${simRoot.path}/bin')..createSync();
      addTearDown(() async {
        await Process.run('chmod', ['755', protectedApps.path]);
      });

      // Helper to write executable shims
      Future<void> writeShim(String name, String body) async {
        final f = File('${shimBin.path}/$name')..writeAsStringSync('#!/bin/bash\n$body\n');
        await Process.run('chmod', ['+x', f.path]);
      }

      await writeShim('hdiutil', '''
if [ "\$1" = "attach" ]; then
  MOUNT_PT=""
  for arg in "\$@"; do
    if [ "\$prev" = "-mountpoint" ]; then MOUNT_PT="\$arg"; fi
    prev="\$arg"
  done
  cp -R "${dmgPayload.path}" "\$MOUNT_PT/MultiPad.app"
fi
exit 0
''');
      await writeShim('open', 'exit 0');
      await writeShim('xattr', 'exit 1');
      await writeShim('ditto', '''
SRC="\$1"
DST="\$2"
if [ "\$FAIL_ELEVATED_DITTO" = "1" ] && [ "\$DST" = "${targetApp.path}" ]; then
  mkdir -p "\$DST/Contents"
  echo "PARTIAL_CORRUPT" > "\$DST/Contents/Info.plist"
  echo "ditto: simulated disk full" >&2
  exit 1
fi
rm -rf "\$DST"
mkdir -p "\$(dirname "\$DST")"
cp -R "\$SRC" "\$DST"
''');
      await writeShim('osascript', '''
chmod 755 "${protectedApps.path}"
sed 's/ with administrator privileges//' | /usr/bin/osascript "\$@"
rc=\$?
chmod 555 "${protectedApps.path}"
echo "osascript_rc=\$rc" >> "${simRoot.path}/osascript.log"
exit \$rc
''');

      // Case A: Elevated ditto fails -> dstApp restored to OLD_V14, osascript returns non-zero, fallback succeeds
      await Process.run('chmod', ['555', protectedApps.path]);
      final launchedFail = <(String, List<String>)>[];
      await UpdateService.installMacOsInPlace(
        dmgFile.path,
        targetAppPath: targetApp.path,
        processPid: 0,
        exitOnComplete: false,
        tempDirProvider: () async => tempDir,
        detachedStarter: (exe, args) async => launchedFail.add((exe, args)),
      );

      final failEnv = {
        ...Platform.environment,
        'PATH': '${shimBin.path}:${Platform.environment['PATH']}',
        'HOME': fakeHome.path,
        'TMPDIR': simTmp.path,
        'FAIL_ELEVATED_DITTO': '1',
      };
      final failRes = await Process.run('/bin/bash', [launchedFail.single.$2.first], environment: failEnv);
      expect(failRes.exitCode, 0, reason: '${failRes.stderr}');
      expect(File('${simRoot.path}/osascript.log').readAsStringSync().trim(), 'osascript_rc=1');
      expect(targetApp.existsSync(), isTrue);
      expect(targetPlist.readAsStringSync(), 'OLD_V14');
      final fallbackPlist = File('${fakeHome.path}/Applications/MultiPad.app/Contents/Info.plist');
      expect(fallbackPlist.existsSync(), isTrue);
      expect(fallbackPlist.readAsStringSync(), 'NEW_V15');
      expect(
        protectedApps.listSync().where((e) => e.path.contains('.MultiPad_old')),
        isEmpty,
      );

      // Case B: Elevated ditto succeeds even when xattr fails -> dstApp updated to NEW_V15, no backup leftover
      await Directory('${fakeHome.path}/Applications').delete(recursive: true);
      final okEnv = {
        ...Platform.environment,
        'PATH': '${shimBin.path}:${Platform.environment['PATH']}',
        'HOME': fakeHome.path,
        'TMPDIR': simTmp.path,
        'FAIL_ELEVATED_DITTO': '0',
      };
      final okRes = await Process.run('/bin/bash', [launchedFail.single.$2.first], environment: okEnv);
      expect(okRes.exitCode, 0, reason: '${okRes.stderr}');
      expect(
        File('${simRoot.path}/osascript.log').readAsStringSync().trim().split('\n'),
        ['osascript_rc=1', 'osascript_rc=0'],
      );
      expect(targetPlist.readAsStringSync(), 'NEW_V15');
      expect(File('${fakeHome.path}/Applications/MultiPad.app/Contents/Info.plist').existsSync(), isFalse);
      await Process.run('chmod', ['755', protectedApps.path]);
      expect(
        protectedApps.listSync().where((e) => e.path.contains('.MultiPad_old')),
        isEmpty,
      );
      expect(simTmp.listSync(), isEmpty);
    });
  });

  group('Feature 14: UpdateDialog Unknown Sources, Single-Call Auth & Overflow Fix', () {
    UpdateInfo buildInfo() => UpdateInfo(
          hasUpdate: true,
          currentVersion: 'v1.4.1',
          latestVersion: 'v1.5.0',
          releaseNotes: List.filled(16, '• Uzun sürüm notları satırı').join('\n'),
          htmlUrl: 'https://github.com/Wyclaew/multipad/releases/tag/v1.5.0',
          assets: [
            ReleaseAsset(
              name: 'MultiPad-Android.apk',
              downloadUrl: 'https://example.invalid/MultiPad-Android.apk',
              size: 25 * 1024 * 1024,
              expectedSha256:
                  '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
            ),
          ],
        );

    testWidgets('renders at 320x568 TR and EN with textScaler 1.25 without overflow', (tester) async {
      for (final locale in const [Locale('tr'), Locale('en')]) {
        await tester.binding.setSurfaceSize(const Size(320, 568));
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(1.25),
            ),
            child: MaterialApp(
              locale: locale,
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              supportedLocales: const [Locale('tr'), Locale('en')],
              home: Scaffold(body: UpdateDialog(info: buildInfo())),
            ),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(
          find.text(locale.languageCode == 'tr'
              ? 'Yeni Sürüm Mevcut'
              : 'Update Available'),
          findsOneWidget,
        );
      }
      await tester.binding.setSurfaceSize(null);
    });

    testWidgets('executes action once when AuthProvider is present and invokes openUnknownAppSourcesSettings on PERMISSION_REQUIRED', (tester) async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'openUnknownAppSourcesSettings') return true;
        return null;
      });

      var execCount = 0;
      final authProvider = AuthProvider();

      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthProvider>.value(
          value: authProvider,
          child: MaterialApp(
            locale: const Locale('tr'),
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('tr'), Locale('en')],
            home: Scaffold(
              body: UpdateDialog(
                info: buildInfo(),
                installExecutor: (
                  asset, {
                  required installImmediately,
                  onProgress,
                  onStatus,
                }) async {
                  execCount++;
                  if (!installImmediately) {
                    return '/tmp/mock.apk';
                  }
                  throw PlatformException(
                    code: 'PERMISSION_REQUIRED',
                    message: 'Install unknown apps permission required',
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Step 1: Prepare download
      await tester.tap(find.text('İndir & Hazırla'));
      await tester.pumpAndSettle();
      expect(execCount, 1);

      // Step 2: Trigger install -> throws PERMISSION_REQUIRED once (NOT twice!)
      await tester.tap(find.text('Yükle ve Yeniden Başlat'));
      await tester.pumpAndSettle();
      expect(execCount, 2);
      expect(find.text('Yükleme İzni Gerekli'), findsOneWidget);
      expect(find.text('Ayarları Aç'), findsOneWidget);

      // Step 3: Scroll to & tap Open Settings -> invokes openUnknownAppSourcesSettings
      await tester.ensureVisible(find.text('Ayarları Aç'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ayarları Aç'));
      await tester.pumpAndSettle();
      expect(calls, contains('openUnknownAppSourcesSettings'));
      expect(calls, isNot(contains('openAutofillSettings')));

      await tester.pumpWidget(const SizedBox());
      authProvider.dispose();
    });
  });

  group('Feature 15: Localized Animated SplashScreen', () {
    testWidgets('displays English tagline and all 3 localized status steps under Locale(en)', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        const MaterialApp(
          locale: Locale('en'),
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: [Locale('tr'), Locale('en')],
          home: SplashScreen(
            nextScreen: Scaffold(body: Text('NextDone')),
            minDuration: Duration(milliseconds: 2200),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(
        find.text('Zero-Knowledge Digital Vault & Identity Manager'),
        findsOneWidget,
      );
      expect(find.text('Initializing Cryptographic Memory...'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 700));
      expect(find.text('Verifying Hardware Keystore...'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Zero-Knowledge Vault Ready'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 1000));
      await tester.pumpAndSettle();
      expect(find.text('NextDone'), findsOneWidget);
    });

    testWidgets('displays Turkish tagline and status steps under Locale(tr) at 320x568 without overflow', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        const MaterialApp(
          locale: Locale('tr'),
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: [Locale('tr'), Locale('en')],
          home: SplashScreen(
            nextScreen: Scaffold(body: Text('NextDone')),
            minDuration: Duration(milliseconds: 2200),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(
        find.text('Sıfır-Bilgi Dijital Kasa & Kimlik Yöneticisi'),
        findsOneWidget,
      );
      expect(find.text('Kriptografik Bellek Başlatılıyor...'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 700));
      expect(find.text('Donanım Anahtarlığı Doğrulanıyor...'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Sıfır-Bilgi Kasası Hazır'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 1000));
      await tester.pumpAndSettle();
      expect(find.text('NextDone'), findsOneWidget);
    });
  });
}
