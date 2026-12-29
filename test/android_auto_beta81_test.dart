import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main() {
  group('beta.81 espejo negro Open Headunit', () {
    final screen = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/DisplayScreen.kt').readAsStringSync();
    test('timeout sin velocidad valida asume parado y pide captura', () {
      expect(screen, contains('speedTimeout'));
      expect(screen, contains('postDelayed(speedTimeout, 4000)'));
      expect(screen, contains('haveValidSpeed'));
    });
    test('pantalla de espera visible, no negro', () {
      expect(screen, contains('mirror_state_waiting'));
    });
    test('version beta.81', () {
      expect(File('pubspec.yaml').readAsStringSync(), contains('version: 3.60.313-beta.81+2026122907'));
    });
  });
}
