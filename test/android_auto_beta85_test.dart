import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main() {
  group('beta.85 acceso Espejo desde Ajustes LMB10', () {
    final settings = File('lib/settings_screen.dart').readAsStringSync();
    final main = File('android/app/src/main/kotlin/com/txurtxil/lpb10/MainActivity.kt').readAsStringSync();
    test('entrada visible Espejo LMonitor en Ajustes', () {
      expect(settings, contains('Espejo LMonitor'));
      expect(settings, contains('_abrirEspejo'));
    });
    test('canal lmb10/mirror abre MirrorSettingsActivity', () {
      expect(main, contains('lmb10/mirror'));
      expect(main, contains('MirrorSettingsActivity'));
      expect(main, contains('mirrorSettingsAvailable'));
    });
    test('Play/iOS: explicacion honesta sin espejo', () {
      expect(settings, contains('IoT+POI'));
      expect(settings, contains('APK full'));
    });
    test('version beta.86', () {
      expect(File('pubspec.yaml').readAsStringSync(), contains('version: 3.60.318-beta.86+2026123003'));
    });
  });
}
