import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main() {
  group('beta.80 espejo Open Headunit', () {
    final manifest = File('android/app/src/full/AndroidManifest.xml').readAsStringSync();
    final svc = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/DisplayService.kt').readAsStringSync();
    final screen = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/DisplayScreen.kt').readAsStringSync();
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    test('full minCarApiLevel declarado (beta.82 lo devuelve a 1)', () {
      expect(manifest, contains('minCarApiLevel'));
      expect(manifest, contains('android:value="1"')); // beta.82
      expect(File('android/app/src/main/AndroidManifest.xml').readAsStringSync(), contains('android:value="1"'));
    });
    test('validator abierto y app-projected', () {
      expect(svc, contains('ALLOW_ALL_HOSTS_VALIDATOR'));
      expect(gradle, contains('app-projected:1.7.0'));
    });
    test('fallback plantilla API menor que 7', () {
      expect(screen, contains('carAppApiLevel < 7'));
    });
    test('version beta.85', () {
      expect(File('pubspec.yaml').readAsStringSync(), contains('version: 3.60.317-beta.85+2026123002'));
    });
  });
}
