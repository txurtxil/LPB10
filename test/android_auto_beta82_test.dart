import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main() {
  group('beta.82 negro Open Headunit', () {
    final manifest = File('android/app/src/full/AndroidManifest.xml').readAsStringSync();
    final screen = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/DisplayScreen.kt').readAsStringSync();
    final state = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/DisplayState.kt').readAsStringSync();
    final service = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/DisplayService.kt').readAsStringSync();
    test('minCarApi vuelve a 1, no rompe LMB10 principal en OHU', () {
      expect(manifest, contains('minCarApiLevel'));
      expect(manifest, contains('android:value="1"'));
      expect(manifest, isNot(contains('android:value="7"')));
    });
    test('diagnostico visible MessageTemplate antes del espejo', () {
      expect(screen, contains('MirrorDiagScreen'));
      expect(screen, contains('Diag beta.87'));
      expect(service, contains('MirrorDiagScreen(carContext)'));
    });
    test('dialogo captura en pantalla del movil, como LMonitor original', () {
      expect(state, contains('ActivityOptions.makeBasic()'));
    });
    test('version beta.87', () {
      expect(File('pubspec.yaml').readAsStringSync(), contains('version: 3.60.319-beta.87+2026123004'));
    });
  });
}
