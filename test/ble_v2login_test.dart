import 'package:flutter_test/flutter_test.dart';
import 'dart:convert';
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
    expect(bleSyncHelp(302000002, -1), isNot(contains('activa la llave')));
    expect(bleSyncHelp(302000002, -1), contains('dispositivo/sesion'));
    expect(bleSyncHelp(-1, -1), contains('Ambas rutas dan code=-1'));
    expect(bleSyncHelp(302002003, -1), contains('Trae este error'));
  });
  test('deriveSessionDeviceId lee user_name[2] del JWT v2 (mate)', () {
    expect(deriveSessionDeviceId('h.eyJ1c2VyX25hbWUiOiAiYSxiLGRldi1saWdhZG8tMTIzLGQifQ.sig', 'fallback'), 'dev-ligado-123');
    expect(deriveSessionDeviceId('sin-puntos', 'fallback'), 'fallback');
    expect(deriveSessionDeviceId(null, 'fallback'), 'fallback');
  });

  test('envoltorio legacy result/message y variantes de codigo', () {
    expect(bleEnvelopeCode({'result': 39, 'message': 'x'}), 39);
    expect(bleEnvelopeCode({'code': '0'}), 0);
    expect(bleEnvelopeCode({'status': 200}), 200);
    expect(bleEnvelopeCode({'resultCode': '302000002'}), 302000002);
    expect(bleEnvelopeCode({'result': {'bluetoothKey': {}}}), isNull);
    expect(bleEnvelopeMsg({'msg': 'hola'}), 'hola');
    expect(bleEnvelopeData({'data': {'bluetoothKey': {}}}), isNotNull);
    expect(bleEnvelopeData({'result': {'bluetoothKey': {}}}), isNotNull);
    expect(bleEnvelopeData({'bluetoothKey': {}}), isNotNull);
    expect(bleEnvelopeData({'ecdhPublicKey': 'x'}), isNotNull);
    expect(bleEnvelopeData({'result': 39}), isNull);
  });
  test('bleBodyDiag estructural sin valores sensibles', () {
    final d = bleBodyDiag(
        '{"result":39,"message":"SECRETOFAKE","data":{"bluetoothKey":{"passwordCard":"SECRETOFAKE"}}}',
        'application/json;charset=UTF-8');
    expect(d, contains('ct=application/json'));
    expect(d, contains('result:num'));
    expect(d, contains('message:str(11)'));
    expect(d, isNot(contains('SECRETOFAKE')));
    expect(bleBodyDiag('<html>x</html>', 'text/html'), contains('HTML'));
  });
  test('bleSyncHelp anota legacy result=39', () {
    expect(bleSyncHelp(302000002, 39), contains('result=39'));
  });

  test('bleLegacyForm vector sintetico LeapControl oldSignedParams', () {
    // Valores ordenados por clave: deviceID,nonce,timespan,token,vin
    // md5("dev-sintetico12345671700000000000token-sinteticoVIN12345678903281")
    // = 75a5764fae82d785b0da33074412b0eb -> [8..24] ae82d785b0da3307
    final form = bleLegacyForm(
      vin: 'VIN12345678903281',
      deviceID: 'dev-sintetico',
      token: 'token-sintetico',
      timespan: '1700000000000',
      nonce: '1234567',
    );
    expect(form['signStr'], 'ae82d785b0da3307');
    expect(form.containsKey('token'), isFalse);
    expect(form.keys.toSet(),
        {'timespan', 'nonce', 'deviceID', 'vin', 'signStr'});
  });
  test('bleLegacyNonce rango LeapControl 10000..10009999', () {
    for (var i = 0; i < 200; i++) {
      final n = int.parse(bleLegacyNonce());
      expect(n, inInclusiveRange(10000, 10009999));
    }
  });
  test('bleAppCenterSyncUrl valida https y host leapmotor', () {
    expect(
        bleAppCenterSyncUrl('https://appcenter-eu.leapmotor-international.de'),
        'https://appcenter-eu.leapmotor-international.de/carownerservice/v3/api/bluetoothkey/combine/syncBluetoothKeys');
    expect(bleAppCenterSyncUrl('http://x.leapmotor.com'), isNull);
    expect(bleAppCenterSyncUrl('https://evil.example.com'), isNull);
    expect(bleAppCenterSyncUrl(null), isNull);
    expect(bleAppCenterSyncUrl(''), isNull);
  });

  test('beta.50 familia token v2 y JWT caducado', () {
    expect(bleEsFalloTokenV2(302002004), isTrue);
    expect(bleEsFalloTokenV2(302002003), isTrue);
    expect(bleEsFalloTokenV2(302000002), isFalse);
    expect(bleJwtCaducado('eyJhbGciOiAibm9uZSJ9.eyJleHAiOiAxMDAwfQ.sig', 2000), isTrue);
    expect(bleJwtCaducado('eyJhbGciOiAibm9uZSJ9.eyJleHAiOiAxMDAwfQ.sig', 500), isFalse);
    expect(bleJwtCaducado('no-jwt', 2000), isFalse);
    expect(bleJwtCaducado(null, 2000), isFalse);
  });
  test('beta.50 orden: legacy primero, credenciales solo al final', () {
    expect(bleProvisionPaso(legacyOk: true, v2Ready: false,
        dkFalloToken: true, refreshOk: false, credencialesDadas: false),
        'listo-legacy');
    expect(bleProvisionPaso(legacyOk: false, v2Ready: true,
        dkFalloToken: false, refreshOk: false, credencialesDadas: false), 'dk');
    expect(bleProvisionPaso(legacyOk: false, v2Ready: true,
        dkFalloToken: true, refreshOk: true, credencialesDadas: false),
        'dk-tras-refresh');
    expect(bleProvisionPaso(legacyOk: false, v2Ready: false,
        dkFalloToken: true, refreshOk: false, credencialesDadas: false),
        'pedir-credenciales');
    expect(bleProvisionPaso(legacyOk: false, v2Ready: false,
        dkFalloToken: true, refreshOk: false, credencialesDadas: true),
        'dk-tras-login');
  });

  test('host Leapmotor: alcance excepcion TLS appCenter beta.51', () {
    expect(bleHostLeapmotor('appcenter-eu.leapmotor-international.de'), isTrue);
    expect(bleHostLeapmotor('x.leapmotor.com'), isTrue);
    expect(bleHostLeapmotor('x.leapmotor.cn'), isTrue);
    expect(bleHostLeapmotor('leapmotor-international.de'), isFalse);
    expect(bleHostLeapmotor('evil-leapmotor.com'), isFalse);
    expect(bleHostLeapmotor('x.leapmotor.com.evil.com'), isFalse);
    expect(bleHostLeapmotor('example.com'), isFalse);
  });

  test('beta.52 data string: JSON/base64 a mapa, basura no', () {
    expect(bleDataStringMap('{"bluetoothKey":{"vin":"V"}}'), isNotNull);
    final b64 = base64.encode(utf8.encode('{"bluetoothKey":{"vin":"V"}}'));
    expect(bleDataStringMap(b64)?['bluetoothKey'], isNotNull);
    expect(bleDataStringMap('no-es-nada!!'), isNull);
    expect(bleDataStringMap(''), isNull);
  });
  test('beta.52 material valido completo o nada', () {
    final bk = {
      'vin': 'VINFAKE', 'keyType': 1, 'ecdhPublicKey': 'PEMFAKE',
      'passwordCard': 'A' * 80, 'plainText': 'PT', 'signResult': 'SR',
    };
    expect(bleMaterialValido({'bluetoothKey': bk}), isTrue);
    expect(bleMaterialValido(bk), isTrue);
    expect(bleMaterialValido({'bluetoothKey': {...bk, 'passwordCard': 'corta'}}), isFalse);
    expect(bleMaterialValido({'bluetoothKey': {...bk, 'signResult': ''}}), isFalse);
    expect(bleMaterialValido({'otra': 'cosa'}), isFalse);
  });
  test('beta.52 diag data string sin valores', () {
    final secreto = base64.encode(utf8.encode('SECRETOFAKE' * 40));
    final d = bleDataStringDiag(secreto);
    expect(d, contains('b64=si'));
    expect(d, contains('kw=ninguna'));
    expect(d, isNot(contains('SECRETOFAKE')));
    final dj = bleDataStringDiag('{"bluetoothKey":{"passwordCard":"SECRETOFAKE"}}');
    expect(dj, contains('json=si'));
    expect(dj, contains('kw=bluetoothKey/passwordCard'));
    expect(dj, isNot(contains('SECRETOFAKE')));
    final body = bleBodyDiag(
        '{"code":-1,"result":1,"message":"Error occurred","data":"' + secreto + '"}',
        'application/json');
    expect(body, contains('data:str('));
    expect(body, contains('dataStr'));
    expect(body, isNot(contains('SECRETOFAKE')));
  });
  test('beta.52 appCenter=gateway se salta', () {
    expect(bleAppCenterEsGateway(bleAppCenterSyncUrl(
        'https://appgateway.leapmotor-international.de')), isTrue);
    expect(bleAppCenterEsGateway(bleAppCenterSyncUrl(
        'https://appcenter-eu.leapmotor-international.de')), isFalse);
    expect(bleAppCenterEsGateway(null), isFalse);
  });
  test('beta.53 deviceId formato oficial android_ (canon Z23/Z35)', () {
    expect(bleDeviceIdOficial('a' * 32), 'android_' + 'a' * 32);
    expect(bleDeviceIdOficial('android_' + 'b' * 32), 'android_' + 'b' * 32);
    // Beta.56: formato otro de la sesion = deviceId:<32hex>; mismo
    // hex estable, solo cambia el envoltorio. Sin hex32: sha256
    // truncado determinista, nunca el valor tal cual.
    expect(bleDeviceIdOficial('deviceId:' + 'A' * 32), 'android_' + 'a' * 32);
    expect(bleDeviceIdOficial('deviceId:' + 'a' * 32),
        bleDeviceIdOficial('a' * 32));
    expect(bleDeviceIdOficial('corto'),
        matches(RegExp(r'^android_[0-9a-f]{32}$')));
    expect(bleDeviceIdOficial('corto'), bleDeviceIdOficial('corto'));
    expect(bleDeviceIdOficial(''), '');
    expect(bleDeviceIdFormato('android_' + 'a' * 32), 'android_');
    expect(bleDeviceIdFormato('a' * 32), 'hex32');
    expect(bleDeviceIdFormato('deviceId:' + 'a' * 32), 'deviceId:hex32');
    expect(bleDeviceIdFormato('x'), 'otro');
  });
  test('beta.54 v2login solo host .de, sin fallback .com', () {
    expect(kV2LoginHosts, [kV2LoginHost]);
    expect(kV2LoginHosts.join(' '), isNot(contains('leapmotor.com')));
    expect(bleV2LoginHelp(302010102), contains('host/region'));
    expect(bleV2LoginHelp('302010102'), contains('no es fallo de credenciales'));
    expect(bleV2LoginHelp(0), '');
    expect(bleV2LoginHelp(null), '');
  });
  test('beta.53 JWT traza: solo nombres de claims, printable ok', () {
    String seg(Map<String, dynamic> m) =>
        base64Url.encode(utf8.encode(json.encode(m))).replaceAll('=', '');
    final jwt = seg({'alg': 'HS256', 'typ': 'JWT'}) + '.' +
        seg({'traceId': 'SECRETOFAKE', 'code': -1}) + '.firmafake';
    final d = bleDataStringDiag(jwt);
    expect(d, contains('jwtSegs=3'));
    expect(d, contains('jwtClaims=alg/typ/traceId/code'));
    expect(d, contains('printable=100%'));
    expect(d, isNot(contains('SECRETOFAKE')));
    expect(bleJwtClaimNames('no-es-jwt'), '');
  });
  test('beta.55 ayuda 302010108 y email enmascarado', () {
    expect(bleV2LoginHelp(302010108), contains('rechaza email/contrasena'));
    expect(bleV2LoginHelp(302010108), contains('NO reintentes en bucle'));
    expect(bleEmailEnmascarado('  juan.carlos@example.com '), 'j***s@example.com');
    expect(bleEmailEnmascarado('ab@example.com'), 'a*@example.com');
    expect(bleEmailEnmascarado(''), '(vacio)');
  });

  test("deriveJwtAccountId largo de claims/user_name, uid corto no", () {
    expect(deriveJwtAccountId("h.eyJhY2NvdW50SWQiOiAiMTIzNDU2Nzg5MDEyMzQ1Njc4OSJ9.sig"), "1234567890123456789");
    expect(deriveJwtAccountId("h.eyJ1c2VyX25hbWUiOiAiYWNjb3VudElkOjEyMzQ1Njc4OTAxMjM0NTY3ODksMSxkZXZpY2VJRDphbmRyb2lkX3gscGFzc3dvcmQ6In0.sig"), "1234567890123456789");
    expect(deriveJwtAccountId("h.eyJ1c2VyX25hbWUiOiAiYWNjb3VudElkOjExMTAyNSwxLGRldmljZUlEOngifQ.sig"), "");
    expect(deriveJwtAccountId(null), "");
  });

  test("resolveBleAccountId: sesion larga gana, JWT uid corto no", () {
    expect(resolveBleAccountId('', '1234567890123456789', null),
        ('1234567890123456789', 'session'));
    expect(resolveBleAccountId('1234567890123456789', '9999999999999999999', null).$2,
        'stored');
    // JWT realista: user_name accountId:<uid6> no deriva largo.
    expect(
        resolveBleAccountId('', '111025',
            "h.eyJ1c2VyX25hbWUiOiAiYWNjb3VudElkOjExMTAyNSwxLGRldmljZUlEOngifQ.sig"),
        ('', 'none'));
    expect(jwtClaimNames("h.eyJ1c2VyX25hbWUiOiJ4IiwiZXhwIjoxfQ.sig"),
        ['exp', 'user_name']);
  });

  test("beta.65: largo en uid de login/sesion, accountId corto no", () {
    expect(bleAccountFromLoginData({'accountId': 111025, 'uid': '1234567890123456789'}),
        ('1234567890123456789', 'login.uid'));
    expect(bleAccountFromLoginData({'accountId': '1234567890123456789', 'uid': '111025'}).$2,
        'login.accountId');
    expect(bleAccountFromLoginData({'accountId': 111025, 'id': 111025}), ('', 'none'));
    expect(resolveBleAccountId('', '111025', null,
        [('111025', 'sessionUser'), ('1234567890123456789', 'sessionUid')]),
        ('1234567890123456789', 'sessionUid'));
  });

  test("beta.66: pareja cert corta separada de identidad auth larga", () {
    expect(certAccountIdFromLoginData({"accountId": 111025, "uid": "1234567890123456789"}), "111025");
    expect(certAccountIdFromLoginData({"accountId": "1234567890123456789"}), "");
    expect(deriveJwtCertAccountId("h.eyJ1c2VyX25hbWUiOiAiYWNjb3VudElkOjExMTAyNSwxLGRldmljZUlEOngifQ.sig"), "111025");
    // Pareja buena gana; larga como account se descarta sin probarla.
    final probadas = <String>[];
    final pareja = pickCertPair([
      ("1234567890123456789", "1234567890123456789"),
      ("111025", "999"),
      ("111025", "1234567890123456789"),
    ], (a, u) { probadas.add(a + "|" + u); return u.length >= 10; });
    expect(pareja, ("111025", "1234567890123456789"));
    expect(probadas.first, "111025|999");
    // Sobrescritura parcial: ninguna abre -> null, se conserva la anterior.
    expect(pickCertPair([("111025", "999")], (a, u) => false), isNull);
    expect(certPairOpens("bm90LWEtcDEy", "111025", "1234567890123456789"), isFalse);
  });
}
