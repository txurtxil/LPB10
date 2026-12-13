import 'package:flutter_test/flutter_test.dart';
import 'package:lmb10/leapmotor_engine.dart';

// Issue #37: B10 Reev en carga lenta AC (6,3 kW, app oficial -15,1 A /
// 415,5 V) con el tile "Estado carga" en "Sin carga" sobre beta.39.
// chargeState (1149) a 0 y signo de batteryCurrent (1178) no fiable:
// la deteccion debe apoyarse en el modo del puerto AC (47 == 1) y en
// la potencia en valor absoluto.
VehicleStatus _status(Map<String, dynamic> signal) =>
    VehicleStatus.fromRaw({'signal': signal});

void main() {
  group('isCharging issue #37', () {
    test('AC 47=1 con corriente positiva 15,1 A carga', () {
      final s = _status({
        '47': 1,
        '1149': 0,
        '1178': 15.1,
        '1177': 415.5,
      });
      expect(s.isPluggedIn, isTrue);
      expect(s.isCharging, isTrue);
    });

    test('AC 47=1 con corriente negativa carga (regla anterior)', () {
      final s = _status({
        '47': 1,
        '1149': 0,
        '1178': -15.1,
        '1177': 415.5,
      });
      expect(s.isCharging, isTrue);
    });

    test('valores como String tambien cuentan', () {
      final s = _status({
        '47': '1',
        '1149': '0',
        '1178': '15.1',
        '1177': '415.5',
      });
      expect(s.isCharging, isTrue);
    });

    test('V2L 47=2 con descarga no es carga', () {
      final s = _status({
        '47': 2,
        '1149': 0,
        '1178': 8.0,
        '1177': 400.0,
      });
      expect(s.isCharging, isFalse);
    });

    test('enchufado en standby (<1 kW) no es carga', () {
      final s = _status({
        '47': 1,
        '1149': 0,
        '1178': 0.8,
        '1177': 400.0,
      });
      expect(s.isCharging, isFalse);
    });

    test('carga completada no es carga aunque haya potencia', () {
      final s = _status({
        '47': 1,
        '1149': 0,
        '1178': 15.1,
        '1177': 415.5,
        '3736': 1,
      });
      expect(s.isCharging, isFalse);
    });
  });
}
