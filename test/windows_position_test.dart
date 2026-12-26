import 'package:flutter_test/flutter_test.dart';
import 'package:lmb10/windows_position.dart';

void main() {
  group('paradas ventanillas #44', () {
    test('0/20/50/100 -> cmdId230 0/2/5/10', () {
      expect(kWindowStopsPercent, [0, 20, 50, 100]);
      expect(windowStopValue(0), 0);
      expect(windowStopValue(20), 2);
      expect(windowStopValue(50), 5);
      expect(windowStopValue(100), 10);
    });
    test('otros % no validos: el coche los ignora', () {
      for (final p in [1, 10, 30, 75, 99, -20, 120]) {
        expect(windowStopValue(p), isNull, reason: '$p');
      }
    });
  });
  group('anyWindowOpen flags 1693-1696', () {
    test('flag 2 = abierta (Mate B10), flag 1 tambien', () {
      expect(anyWindowOpen([2, 0, 0, 0], [null, null, null, null]), isTrue);
      expect(anyWindowOpen([0, 1, 0, 0], [null, null, null, null]), isTrue);
    });
    test('todos 0 = cerradas aunque % diga otra cosa', () {
      expect(anyWindowOpen([0, 0, 0, 0], [50, 50, 50, 50]), isFalse);
    });
    test('sin flags, respaldo % >0', () {
      expect(anyWindowOpen([null, null, null, null], [0, 20, 0, 0]), isTrue);
      expect(anyWindowOpen([null, null, null, null], [0, 0, 0, 0]), isFalse);
      expect(anyWindowOpen([null, null, null, null], [null, null, null, null]),
          isNull);
    });
  });
}
