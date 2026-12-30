import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('beta.79 ruedas + LMonitor visible', () {
    final tires = File(
            'android/app/src/main/kotlin/com/txurtxil/lpb10/TiresScreen.kt')
        .readAsStringSync();
    final svc = File(
            'android/app/src/play/kotlin/com/txurtxil/lpb10/PlayCarAppService.kt')
        .readAsStringSync();
    test('ruedas bitmap cuadrado con margen, desviacion vs recomendada', () {
      expect(tires, contains('createBitmap(960, 960'));
      expect(tires, isNot(contains('createBitmap(960, 560')));
      expect(tires, contains('Desviacion vs recomendada'));
      expect(tires, contains('0.60f'));
    });
    test('raiz Play con Espejo LMonitor visible, sin proyeccion', () {
      expect(svc, contains('"Espejo LMonitor"'));
      expect(svc, contains('PlayLMonitorScreen(carContext)'));
      expect(svc, contains('LMB10 Espejo'));
      expect(svc, isNot(contains('DisplayService')));
      expect(svc, contains('"Cerrar y proteger"'));
    });
    test('version beta.85', () {
      expect(File('pubspec.yaml').readAsStringSync(),
          contains('version: 3.60.317-beta.85+2026123002'));
    });
  });
}
