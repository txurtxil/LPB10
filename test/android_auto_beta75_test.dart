import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('raiz Android Auto full maximo 6 filas', () {
    final s = File('android/app/src/main/kotlin/com/txurtxil/lpb10/CarMainScreen.kt')
        .readAsStringSync();
    final main = s.split('class CarMoreScreen').first;
    expect('list.addItem('.allMatches(main).length, lessThanOrEqualTo(6));
    expect(s, contains('class CarMoreScreen'));
  });
  test('Play declara IoT+POI sin desbloqueo', () {
    final m = File('android/app/src/play/AndroidManifest.xml').readAsStringSync();
    expect(m, contains('category.IOT'));
    expect(m, contains('category.POI'));
    expect(m, contains('PlayCarAppService'));
    final svc = File('android/app/src/play/kotlin/com/txurtxil/lpb10/PlayCarAppService.kt')
        .readAsStringSync();
    expect(svc, isNot(contains('unlock')));
    expect(svc, contains('hosts_allowlist_sample'));
  });
  test('acciones rapidas paginadas a 6 celdas', () {
    final s = File('android/app/src/main/kotlin/com/txurtxil/lpb10/QuickActionsScreen.kt')
        .readAsStringSync();
    expect(s, contains('pageSize = 5'));
  });
}
