import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

String kt(String name) =>
    File('android/app/src/main/kotlin/com/txurtxil/lpb10/$name')
        .readAsStringSync();

void main() {
  group('beta.77 version unica', () {
    test('sin version hardcodeada vieja en ningun sitio', () {
      expect(File('lib/about_screen.dart').readAsStringSync(),
          isNot(contains('3.60.269')));
      for (final f in ['DriveScreen.kt', 'CarMainScreen.kt']) {
        expect(kt(f), contains('BuildConfig.VERSION_NAME'), reason: f);
        expect(kt(f), isNot(contains('beta.10')), reason: f);
      }
      final play = File(
              'android/app/src/play/kotlin/com/txurtxil/lpb10/PlayCarAppService.kt')
          .readAsStringSync();
      expect(play, contains('BuildConfig.VERSION_NAME'));
    });

    test('version beta.83', () {
      expect(File('pubspec.yaml').readAsStringSync(),
          contains('version: 3.60.315-beta.83+2026122909'));
    });
  });

  group('beta.77 graficas tiempo real', () {
    test('conduccion: historial sesion y grafica velocidad/energia/altitud',
        () {
      final s = kt('DriveScreen.kt');
      for (final x in ['histSpd', 'histKw', 'histAlt', 'serie(', 'grafica de sesion']) {
        expect(s, contains(x), reason: x);
      }
      expect(s, contains('postDelayed(this, 1000)')); // refresco 1 s
    });

    test('ruedas: barras frente a recomendada', () {
      final s = kt('TiresScreen.kt');
      expect(s, contains('Desviacion vs recomendada'));
      expect(s, contains('dibuja(valores, malas, recom, recomR)'));
    });
  });

  group('beta.77 LMonitor solo full', () {
    test('espejo en full, fuera de Play', () {
      final man =
          File('android/app/src/full/AndroidManifest.xml').readAsStringSync();
      expect(man, contains('DisplayService'));
      expect(man, contains('LMB10 Espejo'));
      expect(man, contains('NAVIGATION'));
      final playMan =
          File('android/app/src/play/AndroidManifest.xml').readAsStringSync();
      expect(playMan, isNot(contains('DisplayService')));
      expect(
          File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/DisplayScreen.kt')
              .existsSync(),
          isTrue);
    });
  });
}
