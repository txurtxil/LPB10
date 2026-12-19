import 'package:flutter_test/flutter_test.dart';
import 'package:lmb10/leapmotor_engine.dart';

void main() {
  test('bleDiagCorta no lanza con textos cortos (bug beta.43)', () {
    expect(bleDiagCorta('corto'), 'corto');
    expect(bleDiagCorta('x' * 200).length, 160);
    expect(bleDiagCorta(''), '');
  });
  test('host v2 EU es global-master .de', () {
    expect(kV2LoginHost, 'https://app-gw-global-master.leapmotor-international.de');
  });
  test('v2LoginSign SHA-256 mayusculas sobre valores ordenados', () {
    final a = v2LoginSign({'b': '2', 'a': '1'});
    final b = v2LoginSign({'a': '1', 'b': '2'});
    expect(a, b);
    expect(a.length, 64);
    expect(a, a.toUpperCase());
    // sha256("12") conocido
    expect(a, '6B51D431DF5D7F141CBECECCF79EDF3DD861C3B4069F0B11661A3EEFACBBA918');
  });

  test('syncBluetoothKeys EU usa ruta dk/combine en global-master (canon Z35)', () {
    expect(kBleSyncDkUrl,
        'https://app-gw-global-master.leapmotor-international.de/app/app-global-service/v3/api/dk/combine/syncBluetoothKeys');
    expect(kBleSyncLegacyUrl, contains('bluetoothkey/combine/syncBluetoothKeys'));
  });
  test('bleLegacySignStr md5[8..24] valores ordenados por clave', () {
    // md5("12")=c20ad4d76fe97759aa27a0c99bff6710 -> [8..24]
    expect(bleLegacySignStr({'b': '2', 'a': '1'}), '6fe97759aa27a0c9');
    expect(bleLegacySignStr({'a': '1', 'b': '2'}), '6fe97759aa27a0c9');
  });
  test('bleSyncHelp solo habla de activar con -1 en ambas', () {
    expect(bleSyncHelp(302000002, -1), contains('302000002'));
    expect(bleSyncHelp(302000002, -1), isNot(contains('Ambas rutas')));
    expect(bleSyncHelp(-1, -1), contains('Ambas rutas dan code=-1'));
    expect(bleSyncHelp(302002003, -1), contains('Trae este error'));
  });
  test('deriveSessionDeviceId lee user_name[2] del JWT v2 (mate)', () {
    expect(deriveSessionDeviceId('h.eyJ1c2VyX25hbWUiOiAiYSxiLGRldi1saWdhZG8tMTIzLGQifQ.sig', 'fallback'), 'dev-ligado-123');
    expect(deriveSessionDeviceId('sin-puntos', 'fallback'), 'fallback');
    expect(deriveSessionDeviceId(null, 'fallback'), 'fallback');
  });
}
