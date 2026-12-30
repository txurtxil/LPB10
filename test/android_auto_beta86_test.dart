import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main() {
  group('beta.86 regresion espejo beta.84/85', () {
    final screen = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/DisplayScreen.kt').readAsStringSync();
    final prefs = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/Preferences.kt').readAsStringSync();
    final car = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/MirrorCarScreens.kt').readAsStringSync();
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    test('ActionStrip espejo max 4: sin Apps en la tira', () {
      expect(screen, contains('max 4 acciones'));
      expect(screen, isNot(contains('setTitle("Apps")')));
    });
    test('tactil apagado por defecto, clave nueva v86', () {
      expect(prefs, contains('touch_enabled_v86'));
      expect(prefs, contains('getBoolean(PREF_TOUCH_ENABLED, false)'));
    });
    test('PAN solo con tactil activado', () {
      expect(screen, contains('if (prefs.touchEnabled)'));
    });
    test('listas coche max 6 y launcher max 6', () {
      expect(car, contains('.take(6)'));
      expect(car, contains('MirrorCarMoreSettingsScreen'));
    });
    test('servicio principal con label LMB10', () {
      expect(manifest, contains('android:label="LMB10"'));
    });
    test('version beta.87', () {
      expect(File('pubspec.yaml').readAsStringSync(), contains('version: 3.60.319-beta.87+2026123004'));
    });
  });
}
