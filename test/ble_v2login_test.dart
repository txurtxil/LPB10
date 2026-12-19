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
}
