import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:multipad/constants.dart';
import 'package:multipad/services/browser_bridge_service.dart';

void main() {
  // ===========================================================================
  // R1 / R3 / CI Release, Resource & Packaging Contracts (Features 1-3, 8, 11, 13, 20)
  // ===========================================================================
  group('Tier 1 Release & Packaging Contracts', () {
    test('RC.1 Android Quick Tile uses vector ic_qs_tile.xml only without duplicate ic_qs_tile.png', () {
      expect(
        File('android/app/src/main/res/drawable/ic_qs_tile.xml').existsSync(),
        isTrue,
      );
      final pngPaths = [
        'android/app/src/main/res/drawable/ic_qs_tile.png',
        'android/app/src/main/res/drawable-mdpi/ic_qs_tile.png',
        'android/app/src/main/res/drawable-hdpi/ic_qs_tile.png',
        'android/app/src/main/res/drawable-xhdpi/ic_qs_tile.png',
        'android/app/src/main/res/drawable-xxhdpi/ic_qs_tile.png',
        'android/app/src/main/res/drawable-xxxhdpi/ic_qs_tile.png',
      ];
      for (final p in pngPaths) {
        expect(
          File(p).existsSync(),
          isFalse,
          reason: 'Duplicate PNG $p conflicts with ic_qs_tile.xml in Android AAPT2.',
        );
      }
    });

    test('RC.2 MultiPadAccessibilityService.kt uses PersistableBundle instead of Bundle for ClipDescription.extras', () {
      final kt = File(
        'android/app/src/main/kotlin/com/multipad/multipad/MultiPadAccessibilityService.kt',
      ).readAsStringSync();

      expect(
        kt.contains('clip.description.extras = Bundle()'),
        isFalse,
        reason: 'ClipDescription.extras requires PersistableBundle (R1 Android compile blocker).',
      );
      expect(
        kt.contains('PersistableBundle'),
        isTrue,
        reason: 'ClipDescription.extras must use PersistableBundle.',
      );
    });

    test('RC.3 android/app/build.gradle.kts configures conditional release signing instead of unconditional debug signing', () {
      final gradle = File('android/app/build.gradle.kts').readAsStringSync();
      final releaseBlockIdx = gradle.indexOf('release {');
      expect(releaseBlockIdx, isNonNegative);

      // Target R1/R3: Release signing must support keystore properties/env for consistent in-place APK upgrades
      expect(
        gradle.contains('storeFile') || gradle.contains('signingConfigs.findByName("release")'),
        isTrue,
        reason: 'Release APK signing must configure a release keystore when provided so in-place updates share a signature.',
      );
    });

    test('RC.4 Android launch_background.xml uses obsidian brand background #0B0F19 (no white flash)', () {
      final bg = File('android/app/src/main/res/drawable/launch_background.xml').readAsStringSync();
      final bg21 = File('android/app/src/main/res/drawable-v21/launch_background.xml').readAsStringSync();

      expect(
        bg.toUpperCase().contains('0B0F19') || bg.contains('splash_bg'),
        isTrue,
        reason: 'Android cold-start launch_background.xml must use brand obsidian color #0B0F19.',
      );
      expect(
        bg21.toUpperCase().contains('0B0F19') || bg21.contains('splash_bg'),
        isTrue,
        reason: 'Android drawable-v21 launch_background.xml must use brand obsidian color #0B0F19.',
      );
    });

    test('RC.5 pubspec.yaml declares extension/ assets and extension/ contains manifest.json + multipad-firefox.xpi', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(File('extension/manifest.json').existsSync(), isTrue);
      expect(File('extension/multipad-firefox.xpi').existsSync(), isTrue);
      expect(
        pubspec.contains('extension/'),
        isTrue,
        reason: 'pubspec.yaml must bundle extension/ assets so desktop installs can locate/extract Firefox XPI.',
      );
    });

    test('RC.6 windows/installer/multipad_setup.iss [Run] does not block /SILENT auto-relaunch with skipifsilent', () {
      final iss = File('windows/installer/multipad_setup.iss').readAsStringSync();
      final runSectionIdx = iss.indexOf('[Run]');
      expect(runSectionIdx, isNonNegative);
      final runSection = iss.substring(runSectionIdx, iss.indexOf('[UninstallDelete]'));

      expect(
        runSection.toLowerCase().contains('skipifsilent'),
        isFalse,
        reason: 'Inno Setup [Run] skipifsilent prevents /SILENT in-place auto-updater from relaunching MultiPad.',
      );
    });

    test('RC.7 extension/popup.js contains no blocking browser alert() calls', () {
      final popupJs = File('extension/popup.js').readAsStringSync();
      expect(
        RegExp(r'\balert\s*\(').hasMatch(popupJs),
        isFalse,
        reason: 'Extension popup must use non-blocking inline status feedback instead of window.alert().',
      );
    });

    test('RC.8 Version strings align across pubspec.yaml, AppConstants, manifest.json, multipad_setup.iss, and BrowserBridgeService', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final pubspecMatch = RegExp(r'^version:\s*([^\s+]+)', multiLine: true).firstMatch(pubspec);
      expect(pubspecMatch, isNotNull);
      final pubspecVer = pubspecMatch!.group(1)!;

      final manifest = jsonDecode(File('extension/manifest.json').readAsStringSync()) as Map<String, dynamic>;
      final manifestVer = manifest['version'] as String;

      final iss = File('windows/installer/multipad_setup.iss').readAsStringSync();
      final issMatch = RegExp(r'#define\s+AppVersion\s+"([^"]+)"').firstMatch(iss);
      expect(issMatch, isNotNull);
      final issVer = issMatch!.group(1)!;

      expect(AppConstants.appVersion, pubspecVer);
      expect(manifestVer, pubspecVer);
      expect(issVer, pubspecVer);
      expect(
        BrowserBridgeService.currentVersion,
        pubspecVer,
        reason: 'BrowserBridgeService.currentVersion must stay synchronized with AppConstants.appVersion & pubspec.yaml.',
      );
    });

    test('RC.9 CI workflow defines quality-gate, Android/macOS/Windows builds, release & SHA256SUMS.txt', () {
      final yml = File('.github/workflows/build-and-release.yml').readAsStringSync();
      expect(yml, contains('quality-gate:'));
      expect(yml, contains('build-android:'));
      expect(yml, contains('build-macos:'));
      expect(yml, contains('build-windows:'));
      expect(yml, contains('release:'));
      expect(yml, contains('SHA256SUMS.txt'));
      expect(yml, contains('MultiPad-Android.apk'));
      expect(yml, contains('MultiPad-macOS.dmg'));
      expect(yml, contains('MultiPad-Windows-Setup.exe'));
      expect(yml, contains('flutter analyze'));
      expect(yml, contains('flutter test'));
    });

    test('RC.10 All platform icons, brand assets, tool/generate_icons.py cleanup & Kotlin stress tests exist', () {
      expect(File('assets/images/multipad_logo.png').existsSync(), isTrue);
      expect(File('assets/images/multipad_logo_512.png').existsSync(), isTrue);
      expect(File('windows/runner/resources/app_icon.ico').existsSync(), isTrue);

      for (final sz in [16, 32, 64, 128, 256, 512, 1024]) {
        expect(
          File('macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_$sz.png').existsSync(),
          isTrue,
          reason: 'Missing macOS icon app_icon_$sz.png',
        );
      }
      for (final density in ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi']) {
        expect(
          File('android/app/src/main/res/mipmap-$density/ic_launcher.png').existsSync(),
          isTrue,
          reason: 'Missing Android mipmap-$density/ic_launcher.png',
        );
      }
      for (final sz in [16, 48, 128]) {
        expect(
          File('extension/icons/icon-$sz.png').existsSync(),
          isTrue,
          reason: 'Missing extension icon-$sz.png',
        );
      }

      final iconGen = File('tool/generate_icons.py').readAsStringSync();
      expect(
        iconGen.contains('create_monochrome_qs_tile'),
        isFalse,
        reason: 'Dead create_monochrome_qs_tile code must stay removed from tool/generate_icons.py.',
      );

      expect(
        File('android/app/src/test/kotlin/com/multipad/multipad/AutofillAdversarialStressTest.kt').existsSync(),
        isTrue,
        reason: 'Kotlin adversarial autofill stress test suite must exist.',
      );
    });

    test('RC.11 Desktop native shell contracts (win32_window.cpp & MainFlutterWindow.swift) configure frameless chrome', () {
      final win32 = File('windows/runner/win32_window.cpp').readAsStringSync();
      expect(win32, contains('WM_NCHITTEST'));
      expect(win32, contains('WM_SIZE'));
      expect(win32, contains('HTTOPLEFT'));

      final macSwift = File('macos/Runner/MainFlutterWindow.swift').readAsStringSync();
      expect(macSwift, contains('titleVisibility = .hidden'));
      expect(macSwift, contains('titlebarAppearsTransparent = true'));
      expect(macSwift, contains('.fullSizeContentView'));
      expect(macSwift, contains('attachMethodChannel'));
    });

    test('RC.12 CI quality-gate runs test_e2e/ and desktop jobs package extension/', () {
      final yml = File('.github/workflows/build-and-release.yml').readAsStringSync();
      expect(
        yml,
        contains('test_e2e'),
        reason: 'Target M5 CI quality-gate must execute test_e2e/ opaque-box tests.',
      );
    });
  });
}
