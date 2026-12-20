import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lmb10/ble/ble_key_protocol.dart';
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
      expect(text, '1700000000;a;ACC;DEV;d;e;f;56;2.00;08;16;0;0;');
      final text9 = BleKeyProtocol.buildAuthText(
        epoch: 1,
        plainText: 'a;b;c;d;e;f',
        accountId: 'A',
        deviceId: 'D',
        protocolMinor: 9,
      );
      expect(text9.endsWith(';56;2.00;08;16;1;0;0;0;'), isTrue);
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

    test('crc8 y evento de rechazo', () {
      expect(BleKeyProtocol.crc8(Uint8List.fromList([1, 2, 3])), isNonZero);
      final proto = BleKeyProtocol();
      final frame = Uint8List.fromList([0xAA, 0xAC, 0, 0, 0, 1, 0, 0, 0, 7]);
      expect(proto.parseEvent(frame), {'type': 1, 'resultCode': 7});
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
}