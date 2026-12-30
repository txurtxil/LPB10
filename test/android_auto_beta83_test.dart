import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main() {
  group('beta.83 logFile lateinit espejo', () {
    final service = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/DisplayService.kt').readAsStringSync();
    final log = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/SessionLog.kt').readAsStringSync();
    test('SessionLog.init en DisplayService.onCreate', () {
      expect(service, contains('SessionLog.init(this)'));
    });
    test('record sin init no tumba el proceso', () {
      expect(log, contains('UninitializedPropertyAccessException'));
    });
    test('version beta.86', () {
      expect(File('pubspec.yaml').readAsStringSync(), contains('version: 3.60.318-beta.86+2026123003'));
    });
  });
}
