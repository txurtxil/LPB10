import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('beta.78 Play visible', () {
    final svc = File(
            'android/app/src/play/kotlin/com/txurtxil/lpb10/PlayCarAppService.kt')
        .readAsStringSync();
    test('raiz Play con conduccion grafica y ruedas arriba', () {
      expect(svc, contains('"Conduccion y grafica"'));
      expect(svc, contains('DriveScreen(carContext)'));
      expect(svc, contains('"Ruedas presion"'));
      expect(svc, contains('TiresScreen(carContext)'));
      expect(svc, contains('"Grafica de sesion"'));
      // sin espejo ni aperturas en Play
      expect(svc, isNot(contains('DisplayService')));
      expect(svc, isNot(contains('unlock')));
    });
    test('version beta.78', () {
      expect(File('pubspec.yaml').readAsStringSync(),
          contains('version: 3.60.310-beta.78+2026122904'));
    });
  });
}
