import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main() {
  group('beta.84 espejo tactil', () {
    final screen = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/DisplayScreen.kt').readAsStringSync();
    final touch = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/MirrorTouchService.kt').readAsStringSync();
    final manifest = File('android/app/src/full/AndroidManifest.xml').readAsStringSync();
    test('PAN para recibir toques de superficie', () {
      expect(screen, contains('Action.PAN'));
      expect(screen, contains('override fun onClick'));
      expect(screen, contains('override fun onScroll'));
    });
    test('accesibilidad dispatchGesture sin leer contenido', () {
      expect(touch, contains('dispatchGesture'));
      expect(manifest, contains('MirrorTouchService'));
      expect(File('android/app/src/full/res/xml/mirror_accessibility.xml').readAsStringSync(),
          contains('canRetrieveWindowContent="false"'));
    });
    test('activacion solo parado con aviso', () {
      expect(screen, contains('activa el espejo solo parado'));
    });
    test('version beta.85', () {
      expect(File('pubspec.yaml').readAsStringSync(), contains('version: 3.60.317-beta.85+2026123002'));
    });
  });
}
