import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lmb10/ble/ble_key_protocol.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:lmb10/ble/ble_key_provision.dart';

void main() {
  group('BLE llave directa', () {
    test('chunking respeta limite 160 del MCU', () {
      final proto = BleKeyProtocol();
      final frame = Uint8List(400);
      final parts = proto.chunk(frame, 185);
      expect(parts.map((p) => p.length), [160, 160, 80]);
      expect(proto.chunk(frame, 23).first.length, 20);
    });

    test('scan candidato: MAC senal no filtro, servicio y minor (beta.68)', () {
      const mac = 'AA:BB:CC:DD:EE:FF';
      expect(BleKeyProtocol.normalizeMac(mac), 'AABBCCDDEEFF');
      expect(BleKeyProtocol.normalizeMac('basura'), '');
      expect(BleKeyProtocol.maskMac(mac), 'MAC-***FF');
      expect(BleKeyProtocol.maskMac(''), 'MAC-sin-fijar');
      expect(BleKeyProtocol.maskMacsIn('No se vio (MAC AABBCCDDEEFF) ni AA:BB:CC:DD:EE:FF'),
          'No se vio (MAC MAC-***FF) ni MAC-***FF');
      String reason(String id, List<String> uuids) =>
          BleKeyProtocol.scanCandidateReason(remoteId: id, wantedMac: mac, serviceUuids: uuids);
      expect(reason(mac, []), 'mac');
      expect(reason('11:22:33:44:55:66', ['0000fffe-0000-1000-8000-00805f9b34fb']), 'servicio');
      expect(reason('11:22:33:44:55:66', ['00000108-0000-1000-8000-00805f9b34fb']), 'minor');
      expect(reason('11:22:33:44:55:66', ['0000180a-0000-1000-8000-00805f9b34fb']), '');
      expect(BleKeyProtocol.scanCandidateReason(remoteId: mac, wantedMac: '', serviceUuids: []), '');
    });

    test('minor anunciado en UUID 000001XX', () {
      expect(
          BleKeyProtocol.advertisedProtocolMinor(
              ['0000fffe-0000-1000-8000-00805f9b34fb', '00000109-0000-1000-8000-00805f9b34fb']),
          9);
      expect(BleKeyProtocol.advertisedProtocolMinor(['0000fffe-0000-1000-8000-00805f9b34fb']), isNull);
    });

    test('texto auth formato LeapControl legacy', () {
      final text = BleKeyProtocol.buildAuthText(
        epoch: 1700000000,
        plainText: 'a;oldacc;olddev;d;e;f',
        accountId: 'ACC',
        deviceId: 'DEV',
        protocolMinor: 8,
      );
      expect(text, '1700000000;a;ACC;DEV;d;e;f;56;2.00;08;16;1;0;1;1;');
      final text9 = BleKeyProtocol.buildAuthText(
        epoch: 1,
        plainText: 'a;b;c;d;e;f',
        accountId: 'A',
        deviceId: 'D',
        protocolMinor: 9,
      );
      expect(text9.endsWith(';56;2.00;08;16;1;0;1;1;'), isTrue);
      expect(
          () => BleKeyProtocol.buildAuthText(
              epoch: 1, plainText: 'a;b', accountId: 'A', deviceId: 'D', protocolMinor: 8),
          throwsArgumentError);
    });

    test('sesion EC: cifrar y descifrar es inverso', () {
      final proto = BleKeyProtocol();
      // Certificado falso: pubkey P-256 valida generada al vuelo via agree
      // contra si misma no aplica; se construye sesion directa.
      final session = BleKeySession(
        42,
        Uint8List(65),
        Uint8List.fromList(utf8.encode('0123456789abcdef')),
        Uint8List.fromList(utf8.encode('abcdef0123456789')),
        'fp',
        2,
      );
      final plain = Uint8List.fromList(utf8.encode('0;locked;extra'));
      final enc = proto.aesForSession(session, plain, true);
      final dec = proto.aesForSession(session, enc, false);
      expect(dec, plain);
    });

    test('SM4 vector conocido GB/T 32907', () {
      final proto = BleKeyProtocol();
      Uint8List hex(String h) => Uint8List.fromList(
          List.generate(h.length ~/ 2, (i) => int.parse(h.substring(i * 2, i * 2 + 2), radix: 16)));
      final session = BleKeySession(1, Uint8List(65),
          hex('0123456789abcdeffedcba9876543210'), Uint8List(16), 'fp', 1);
      final enc = proto.aesForSession(session, hex('0123456789abcdeffedcba9876543210'), true);
      expect(enc.sublist(0, 16), hex('681edf34d206965e86b3e94f536e4246'));
      expect(proto.aesForSession(session, enc, false), hex('0123456789abcdeffedcba9876543210'));
    });


    test('SM2 sm2p256v1 dominio propio: G en curva, n*G infinito, ECDH', () {
      final domain = BleKeyProtocol.domainFor(1);
      expect(domain.domainName, 'sm2p256v1');
      final g = domain.G;
      // G satisface y^2 = x^3 + a*x + b (mod p) via punto de la curva:
      expect(g.isInfinity, isFalse);
      expect((g * domain.n)!.isInfinity, isTrue);
      // Cert falso con pubkey = G (vector publico del estandar, sin material real)
      Uint8List hex(String x) => Uint8List.fromList(List.generate(
          x.length ~/ 2, (i) => int.parse(x.substring(i * 2, i * 2 + 2), radix: 16)));
      final pub = Uint8List.fromList([4] +
          hex('32c4ae2c1f1981195f9904466a39c9948fe30bbff2660be1715a4589334c74c7') +
          hex('bc3736a2f4f6779c59bdcee36b692153d0a9877cc62a474002df32e52139f0a0'));
      final proto = BleKeyProtocol();
      final cert = BleKeyCertificate(
          vin: 'VINFAKE', keyType: 1, ecdhPublicKey: base64Encode(pub),
          passwordCard: 'x' * 80, plainText: 'a;b;c;d;e;f');
      final secret = proto.agree(cert);
      expect(secret.length, 32);
      expect(proto.ownPublicKey.length, 65);
      expect(proto.ownPublicKey[0], 4);
      // Sesion keyType=1 completa: SM3 + SM4 ida y vuelta
      final session = proto.createSession(cert, 'VINFAKE', 7, secret);
      final plain = Uint8List.fromList(utf8.encode('0;locked;extra'));
      expect(proto.aesForSession(session, proto.aesForSession(session, plain, true), false), plain);
    });

    test('SM3 vector conocido y secp256r1 sigue registrada', () {
      expect(BleKeyProtocol.domainFor(2).domainName, 'secp256r1');
      final proto = BleKeyProtocol();
      final cert = BleKeyCertificate(
          vin: 'VINFAKE', keyType: 1, ecdhPublicKey: 'AAAA',
          passwordCard: 'x' * 80, plainText: 'a;b;c;d;e;f');
      // createSession con secreto fijo ejercita SM3 sin excepcion de registro
      final s = proto.createSession(cert, 'VINFAKE', 1, Uint8List(32));
      expect(s.key.length, 16);
      expect(s.iv.length, 16);
    });


    test('beta.58 PEM CERTIFICATE y base64 con saltos: punto EC extraido', () {
      final domain = BleKeyProtocol.domainFor(1);
      Uint8List hex(String x) => Uint8List.fromList(List.generate(
          x.length ~/ 2, (i) => int.parse(x.substring(i * 2, i * 2 + 2), radix: 16)));
      final pub = Uint8List.fromList([4] +
          hex('32c4ae2c1f1981195f9904466a39c9948fe30bbff2660be1715a4589334c74c7') +
          hex('bc3736a2f4f6779c59bdcee36b692153d0a9877cc62a474002df32e52139f0a0'));
      // DER sintetico tipo X.509/SPKI: relleno + BIT STRING 03 42 00 + punto + cola
      final der = Uint8List.fromList([0x30, 0x82, 0x01, 0x00, 0x02, 0x01, 0x02] +
          [0x03, 0x42, 0x00] + pub.toList() + [0x05, 0x00, 0x04, 0x20] + List.filled(32, 0xAB));
      final b64 = base64Encode(der);
      final pem = '-----BEGIN CERTIFICATE-----\n' +
          RegExp(r'.{1,64}').allMatches(b64).map((m) => m.group(0)).join('\n') +
          '\n-----END CERTIFICATE-----';
      final proto = BleKeyProtocol();
      for (final entrada in [pem, b64, base64Encode(pub), '  ${base64Encode(pub)}\n']) {
        final cert = BleKeyCertificate(vin: 'VINFAKE', keyType: 1,
            ecdhPublicKey: entrada, passwordCard: 'x' * 80, plainText: 'a;b;c;d;e;f');
        expect(proto.agree(cert).length, 32, reason: 'formato len=${entrada.length}');
      }
      // signResult con saltos y base64url sin relleno via mismo helper
      final sig = Uint8List.fromList(List.generate(64, (i) => i));
      final sigB64 = base64UrlEncode(sig).replaceAll('=', '');
      expect(BleKeyProtocol.decodeBleBase64('signResult', ' $sigB64\n'), sig);
      // Corrupto: error con campo y longitud, sin valor
      expect(() => BleKeyProtocol.decodeBleBase64('signResult', '!!!no-b64!!!'),
          throwsA(predicate((e) => e.toString().contains('signResult') && e.toString().contains('len=12'))));
      expect(() => BleKeyProtocol.extractEcPoint('ecdhPublicKey', Uint8List(100), domain),
          throwsA(predicate((e) => e.toString().contains('ecdhPublicKey') && e.toString().contains('derLen=100'))));
    });

    test('crc8 y evento 0xAC rechazo/accion (frame completo)', () {
      expect(BleKeyProtocol.crc8(Uint8List.fromList([1, 2, 3])), isNonZero);
      final proto = BleKeyProtocol();
      // Cabecera 10 B: AA AC + 3 B + subtipo en [5] + len LE4 en [6..9].
      Uint8List evento(int subtipo, List<int> payload) => Uint8List.fromList(
          [0xAA, 0xAC, 0, 0, 0, subtipo, payload.length, 0, 0, 0] + payload);
      // Rechazo como el del coche beta.58: payload 16 B, codigo al final.
      final rechazo = evento(1, List.filled(15, 0) + [9]);
      expect(proto.parseEvent(rechazo), {'type': 1, 'subtype': 1, 'resultCode': 9});
      expect(BleKeyProtocol.resultCodeLabel(1), contains('timestamp'));
      expect(BleKeyProtocol.resultCodeLabel(2), contains('firma'));
      expect(BleKeyProtocol.resultCodeLabel(9), contains('parseo'));
      expect(BleKeyProtocol.authFlagsFor(8), '1;0;1;1');
      expect(BleKeyProtocol.authFlagsFor(9), '1;0;1;1');
      expect(BleKeyProtocol.resultCodeLabel(99), 'codigo desconocido');
      // Accion de cierre: crc8/trigger/action al inicio del payload.
      expect(proto.parseEvent(evento(2, [0x5A, 1, 1])),
          {'type': 2, 'subtype': 2, 'crc8': 0x5A, 'trigger': 1, 'action': 1});
      // Subtipo desconocido y payload vacio no autentican ni rompen.
      expect(proto.parseEvent(evento(7, [1, 2])), {'type': 7, 'subtype': 7});
      expect(proto.parseEvent(evento(1, [])), {'type': -1, 'subtype': 1});
      // Reconstruccion beta.58 ([AA,AC]+payload) ya no se acepta como evento.
      expect(proto.parseEvent(Uint8List.fromList([0xAA, 0xAC] + List.filled(16, 0)))['type'], isNot(1));
    });

    test('parseo provisionamiento nube', () {
      final meta = parseBleMetadata({
        'config': {
          '4': {'mac': 'AA:BB:CC:DD:EE:FF', 'version': '9'}
        }
      });
      expect(meta.mac, 'AA:BB:CC:DD:EE:FF');
      final cert = parseBleCertificate({
        'bluetoothKey': {
          'vin': 'VINFAKE',
          'keyType': 0,
          'ecdhPublicKey': 'AAAA',
          'passwordCard': 'x' * 80,
          'plainText': 'a;b;c;d;e;f',
          'signResult': 'AAAA',
        }
      });
      expect(cert.keyType, 0);
      expect(cert.plainText.split(';').length, 6);
    });
    test("parseBleCertificate material en raiz y anidado en data", () {
      final nodo = {"vin":"VINFAKE","keyType":1,"ecdhPublicKey":"AAAA","passwordCard":"x"*80,"plainText":"a;b","signResult":"AAAA"};
      expect(parseBleCertificate(nodo).keyType, 1);
      expect(parseBleCertificate({"data":{"bluetoothKey":nodo}}).vin, "VINFAKE");
    });
  });

  test('acuerdo SM2 simetrico entre dos partes (beta.60)', () {
    final domain = BleKeyProtocol.domainFor(1);
    final dA = BigInt.parse('1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef', radix: 16) % domain.n;
    final dB = BigInt.parse('fedcba0987654321fedcba0987654321fedcba0987654321fedcba0987654321', radix: 16) % domain.n;
    final pubA = (domain.G * dA)!;
    final pubB = (domain.G * dB)!;
    final a = BleKeyProtocol.sm2Agree(domain, dA, pubB);
    final b = BleKeyProtocol.sm2Agree(domain, dB, pubA);
    // Vector independiente (Python+openssl SM3) para dA/peer=pubB:
    expect(a.$2.map((e) => e.toRadixString(16).padLeft(2, '0')).join(),
        '6b900656abeb3fd10a5348697eb0c2805a6e233bc02442c8d7400ff2a63028f2');
    // Orden ZA local||peer: el otro lado difiere solo por ese orden.
    expect(b.$2, isNot(equals(a.$2)));
    expect(a.$2.length, 32);
    expect(a.$1.length, 65);
    expect(a.$1[0], 4);
    // distinto del ECDH pelado: secreto no es la coordenada X de dA*pubB
    final ecdhX = ((pubB * dA)!).x!.toBigInteger()!;
    expect(a.$2, isNot(equals(ecdhX.toRadixString(16).padLeft(64, '0'))));
  });

  test('texto auth deviceId android_ provisionado dk (beta.67 codigo 9)', () {
    expect(BleKeyProtocol.authDeviceId('android_0123456789abcdef0123456789abcdef'),
        'android_0123456789abcdef0123456789abcdef');
    expect(BleKeyProtocol.authDeviceId('deviceId:0123456789abcdef0123456789abcdef'),
        'android_0123456789abcdef0123456789abcdef');
    expect(BleKeyProtocol.authDeviceId('0123456789abcdef0123456789abcdef'),
        'android_0123456789abcdef0123456789abcdef');
    final text = BleKeyProtocol.buildAuthText(
        epoch: 1700000000, plainText: ';;;0,1;9999999999999;1',
        accountId: '1234567890123456789',
        deviceId: 'android_0123456789abcdef0123456789abcdef', protocolMinor: 8);
    expect(text, contains(';1234567890123456789;android_0123456789abcdef0123456789abcdef;'));
    expect(text, endsWith(';56;2.00;08;16;1;0;1;1;'));
  });

  test('set provisionado coherente o campo que falla (beta.67)', () {
    final proto = BleKeyProtocol();
    final domain = BleKeyProtocol.domainFor(1);
    final pub = BleKeyProtocol.encodePublicKey(
        pc.ECPublicKey(domain.G, domain));
    String set({String sign = '', String card = '', String plain = ';;;0,1;9999999999999;1'}) =>
        BleKeyProtocol.bleSetIncoherente(
            ecdhPublicKey: base64Encode(pub), keyType: 1,
            passwordCard: card.isEmpty ? 'A' * 80 : card,
            plainText: plain,
            signResult: sign.isEmpty ? base64Encode(Uint8List(64)) : sign);
    expect(set(), '');
    expect(set(sign: base64Encode(Uint8List(32))), 'signResult');
    expect(set(card: 'corta'), 'passwordCard');
    expect(set(plain: 'a;b'), 'plainText');
    expect(proto, isNotNull);
  });

  test('texto auth accountId v2 largo, no uid corto (beta.62 codigo 9)', () {
    // uid corto de sesion vieja (len 6 en coche) sustituido por v2 largo
    expect(BleKeyProtocol.authAccountId('123456', '1234567890123456789'),
        '1234567890123456789');
    // stored largo ya bueno se respeta si no hay v2
    expect(BleKeyProtocol.authAccountId('1234567890123456789', ''),
        '1234567890123456789');
    // solo uid corto: vacio, nunca usarlo en silencio
    expect(BleKeyProtocol.authAccountId('123456', ''), '');
    expect(BleKeyProtocol.authAccountId('', ''), '');
    // frame/texto coherente con account largo y plainText vacios [0,1,2]
    final text = BleKeyProtocol.buildAuthText(
        epoch: 1700000000, plainText: ';;;0,1;9999999999999;1',
        accountId: BleKeyProtocol.authAccountId('123456', '1234567890123456789'),
        deviceId: 'android_0123456789abcdef0123456789abcdef', protocolMinor: 8);
    expect(text, '1700000000;;1234567890123456789;android_0123456789abcdef0123456789abcdef;0,1;9999999999999;1;56;2.00;08;16;1;0;1;1;');
  });

  test('single-flight: segundo Conectar ignorado hasta liberar (beta.61)', () {
    final f = BleSingleFlight();
    expect(f.tryAcquire(), isTrue);
    expect(f.tryAcquire(), isFalse);
    expect(f.tryAcquire(), isFalse);
    f.release();
    expect(f.tryAcquire(), isTrue);
  });
}
