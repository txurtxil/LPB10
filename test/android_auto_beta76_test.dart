import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:lmb10/car_data.dart';

String kt(String name) =>
    File('android/app/src/main/kotlin/com/txurtxil/lpb10/$name')
        .readAsStringSync();

void main() {
  group('car_data beta.76', () {
    test('ruta con velocidad media real (km/duracion)', () {
      final t = CarTripLine(
        startTs: DateTime(2026, 12, 29, 10, 0).millisecondsSinceEpoch,
        endTs: DateTime(2026, 12, 29, 10, 30).millisecondsSinceEpoch,
        km: 25,
        kwh100: 16.0,
        regenKwh: 0.4,
      );
      expect(t.avgKmh, 50);
      final enc = encodeCarTrips([t]);
      expect(enc, startsWith('29/12 10:00|25|30|50|16.0|0.4|'));
    });

    test('ruta reconstruida: sin duracion ni media inventadas', () {
      final t = CarTripLine(
        startTs: DateTime(2026, 12, 29, 8, 0).millisecondsSinceEpoch,
        endTs: DateTime(2026, 12, 29, 14, 0).millisecondsSinceEpoch,
        km: 16,
        reconstruida: true,
      );
      expect(t.avgKmh, isNull);
      final campos = encodeCarTrips([t]).split('|');
      expect(campos[2], isEmpty); // duracion
      expect(campos[3], isEmpty); // velocidad media
      expect(campos[6], contains('r'));
    });

    test('ventanillas y tri-estado: vacio = sin dato, nunca cero falso', () {
      expect(encodeWindows([2, 0, null, 1], [50, 0, null, null]),
          '2:50,0:0,: ,1:'.replaceAll(' ', ''));
      expect(carTriState(true), '1');
      expect(carTriState(false), '0');
      expect(carTriState(null), '');
      expect(carNumStr(22.0), '22');
      expect(carNumStr(null), '');
    });
  });

  group('menu full paginado a 6 filas', () {
    test('raiz y paginas Mas con todo el menu', () {
      final s = kt('CarMainScreen.kt');
      for (final pantalla in [
        'DriveScreen',
        'BatteryScreen',
        'ConsumoScreen',
        'QuickActionsScreen',
        'ChargersScreen',
        'EstadoScreen',
        'RutasScreen',
        'AmbienteScreen',
        'TiresScreen',
        'RoutinesScreen',
        'ConsumoChartScreen',
        'PreciosScreen',
      ]) {
        expect(s, contains(pantalla), reason: pantalla);
      }
      // Ninguna pagina del menu pasa de 6 filas servidas.
      for (final clase in [
        'CarMainScreen',
        'CarMoreScreen',
        'CarMore2Screen'
      ]) {
        final trozo = s.split('class $clase').last.split('class Car').first;
        expect('list.addItem('.allMatches(trozo).length, lessThanOrEqualTo(6),
            reason: clase);
      }
    });

    test('consumo, rutinas y cargadores paginan (antes truncaban)', () {
      expect(kt('ConsumoScreen.kt'), contains('pageSize = 5'));
      expect(kt('RoutinesScreen.kt'), contains('Mas rutinas'));
      final ch = kt('ChargersScreen.kt');
      expect(ch, contains('out.take(12)'));
      expect(ch, contains('Mas cargadores'));
    });

    test('acciones rapidas: todas las reales, incluidas ventanillas 20/50', () {
      final s = kt('QuickActionsScreen.kt');
      for (final a in [
        'ac_off',
        'windows_20',
        'windows_50',
        'windows_open',
        'sentry_off',
        'preheat_off',
        'sunshade_open',
        'closeall',
        'openall',
      ]) {
        expect(s, contains('"$a"'), reason: a);
      }
      final main = File('lib/main.dart').readAsStringSync();
      expect(main, contains("case 'windows_20'"));
      expect(main, contains('windowsToPercent(vin, pin, 20)'));
    });

    test('refresco al abrir/volver y antiguedad visible', () {
      final data = kt('CarData.kt');
      expect(data, contains('ON_RESUME'));
      expect(data, contains('carAgeText'));
      for (final f in [
        'CarMainScreen.kt',
        'BatteryScreen.kt',
        'TiresScreen.kt',
        'ConsumoScreen.kt',
        'CarExtraScreens.kt',
      ]) {
        expect(kt(f), contains('refreshOnResume()'), reason: f);
      }
    });

    test('Flutter publica estado completo y rutas; clima con edad', () {
      final main = File('lib/main.dart').readAsStringSync();
      for (final clave in [
        "'windows_open'",
        "'trunk_open'",
        "'ac_on'",
        "'sentry'",
        "'plugged'",
        "'car_trips'",
        "'wx_ts'",
      ]) {
        expect(main, contains(clave), reason: clave);
      }
    });
  });

  group('Play IoT+POI beta.76', () {
    final svc = File(
            'android/app/src/play/kotlin/com/txurtxil/lpb10/PlayCarAppService.kt')
        .readAsStringSync();

    test('maximo seguro: clima completo y cerrar/proteger', () {
      for (final a in [
        '"heat"',
        '"cool"',
        '"defrost"',
        '"ac_off"',
        '"lock"',
        '"windows_close"',
        '"trunk_close"',
        '"sentry_on"',
        '"preheat"',
      ]) {
        expect(svc, contains(a), reason: a);
      }
      expect(svc, contains('ChargersScreen')); // POI cargadores (beta.78: buscar destino sale de raiz por limite 6)
      expect(svc, contains('carAgeText'));
      expect(svc, contains('refreshOnResume()'));
    });

    test('sin aperturas ni rutinas ni datos fuera de categoria', () {
      for (final prohibido in [
        'unlock',
        'openall',
        'sendCarAction("windows_open"',
        'windows_20',
        'sunshade',
        'RoutinesScreen',
        'ConsumoScreen',
        'RutasScreen',
        'PreciosScreen',
        'QuickActionsScreen',
      ]) {
        expect(svc, isNot(contains(prohibido)), reason: prohibido);
      }
      // "trunk" a secas abriria el maletero; solo se permite cerrar.
      expect(svc, isNot(contains('"trunk"')));
    });

    test('version beta.83', () {
      final pub = File('pubspec.yaml').readAsStringSync();
      expect(pub, contains('version: 3.60.315-beta.83+2026122909'));
    });
  });
}
