// Llave BLE Leapmotor - nucleo de protocolo (extraido de stephenwang1011/leapauto)
import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as c;
import 'package:pointycastle/export.dart' as pc;

class BleKeyCertificate {
  final String vin;
  final int keyType; // 1 = SM2 (国密), 2 = EC/P-256
  final String ecdhPublicKey; // base64, 65 bytes sin comprimir (0x04+X+Y)
  final String passwordCard; // >=80 chars ASCII
  final String plainText;
  BleKeyCertificate({required this.vin, required this.keyType, required this.ecdhPublicKey, required this.passwordCard, this.plainText = ''});
}

class BleKeySession {
  final int sessionId;
  final Uint8List publicKey;
  final Uint8List key;
  final Uint8List iv;
  final String fingerprint;
  final int keyType;
  BleKeySession(this.sessionId, this.publicKey, this.key, this.iv, this.fingerprint, this.keyType);
}

class BleFrame {
  static const int typeEncrypted = 0xAB;
  static const int typeEvent = 0xAC;
  static const int typeAuth = 0xAE;
  static const int typeReconnect = 0xEE;
  static const int chunkLimit = 160; // hardcodeado por el MCU del coche
}

class BleCommand { static const int unlock = 1; static const int lock = 2; }

class BleKeyProtocol {
  final _sm3 = pc.SM3Digest();
  final _rand = pc.FortunaRandom()..seed(pc.KeyParameter(Uint8List.fromList(List.generate(32, (i) => i * 7 + 3))));

  Uint8List _sessionHash(int keyType, Uint8List data) =>
      keyType == 1 ? _sm3.process(data) : Uint8List.fromList(c.sha256.convert(data).bytes);

  static Uint8List le4(int v) => Uint8List(4)..buffer.asByteData().setInt32(0, v, Endian.little);

  Uint8List _ownPublicKey = Uint8List(65);
  Uint8List get ownPublicKey => _ownPublicKey;

  Uint8List agree(BleKeyCertificate cert) {
    final curveName = cert.keyType == 1 ? 'sm2p256v1' : 'secp256r1';
    final domain = pc.ECDomainParameters(curveName);
    final carPub = decodePublicKey(cert.ecdhPublicKey, domain);
    final kp = _generateKeyPair(domain);
    final agreement = pc.ECDHBasicAgreement()..init(kp.privateKey as pc.ECPrivateKey);
    final secret = agreement.calculateAgreement(carPub);
    var bytes = secret.toUnsignedBigIntBytes();
    if (bytes.length > 32) bytes = bytes.sublist(bytes.length - 32);
    while (bytes.length < 32) bytes = Uint8List.fromList([0] + bytes.toList());
    _ownPublicKey = encodePublicKey(kp.publicKey as pc.ECPublicKey);
    return bytes;
  }

  pc.AsymmetricKeyPair<pc.ECPublicKey, pc.ECPrivateKey> _generateKeyPair(pc.ECDomainParameters domain) {
    final gen = pc.ECKeyGenerator()..init(pc.ParametersWithRandom(pc.ECKeyGeneratorParameters(domain), _rand));
    return gen.generateKeyPair();
  }

  pc.ECPublicKey decodePublicKey(String b64, pc.ECDomainParameters domain) {
    final bytes = base64Decode(b64);
    if (bytes.length != 65 || bytes[0] != 4) throw ArgumentError('pubkey BLE invalida (se esperan 65B 0x04...)');
    final x = _big(bytes.sublist(1, 33)), y = _big(bytes.sublist(33, 65));
    return pc.ECPublicKey(domain.curve.createPoint(x, y), domain);
  }

  static Uint8List encodePublicKey(pc.ECPublicKey k) {
    return Uint8List.fromList([4] + _bigBytes(k.Q!.x!.toBigInteger()!) + _bigBytes(k.Q!.y!.toBigInteger()!));
  }

  static BigInt _big(Uint8List b) => BigInt.parse(b.map((e) => e.toRadixString(16).padLeft(2, '0')).join(), radix: 16);
  static Uint8List _bigBytes(BigInt v) {
    var hex = v.toRadixString(16).padLeft(64, '0');
    if (hex.length > 64) hex = hex.substring(hex.length - 64);
    return Uint8List.fromList(List.generate(32, (i) => int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16)));
  }

  BleKeySession createSession(BleKeyCertificate cert, String vin, int sessionId, Uint8List sharedSecret) {
    final vinRev = Uint8List.fromList(utf8.encode(vin).reversed.toList());
    final selector = _sessionHash(cert.keyType, Uint8List.fromList(le4(sessionId).toList() + vinRev));
    final offset = ((selector[0] & 0xFF) >> 4) * 5;
    final card = utf8.encode(cert.passwordCard);
    if (card.length < offset + 5) throw ArgumentError('passwordCard demasiado corto');
    final material = Uint8List.fromList(card.sublist(offset, offset + 5).toList() + sharedSecret.toList());
    final digest = _sessionHash(cert.keyType, material);
    final hex = digest.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
    final key = utf8.encode(hex.substring(0, 16));
    final iv = utf8.encode(hex.substring(48, 64));
    return BleKeySession(sessionId, ownPublicKey, Uint8List.fromList(key), Uint8List.fromList(iv), certificateDigest(cert), cert.keyType);
  }

  String certificateDigest(BleKeyCertificate cert) {
    var h = c.sha256.convert(utf8.encode(cert.ecdhPublicKey)).bytes;
    h = c.sha256.convert(Uint8List.fromList(h + utf8.encode('${cert.keyType}'))).bytes;
    h = c.sha256.convert(Uint8List.fromList(h + utf8.encode(cert.passwordCard))).bytes;
    h = c.sha256.convert(Uint8List.fromList(h + utf8.encode(cert.plainText))).bytes;
    h = c.sha256.convert(Uint8List.fromList(h + utf8.encode(cert.vin))).bytes;
    return h.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
  }

  /// Cifrado AES-CBC de sesion (expuesto para el servicio GATT)
  Uint8List aesForSession(BleKeySession s, Uint8List data, bool encrypt) => _aes(s, data, encrypt);

  Uint8List buildEncrypted(BleKeySession s, Uint8List payload) {
    final enc = _aes(s, payload, true);
    final out = Uint8List(6 + enc.length);
    out[0] = 0xAA; out[1] = BleFrame.typeEncrypted;
    out.buffer.asByteData().setInt32(2, enc.length, Endian.little);
    out.setRange(6, 6 + enc.length, enc);
    return out;
  }

  List<Uint8List> chunk(Uint8List frame, int mtu) {
    final limit = mtu < 23 ? 20 : (mtu - 3 > BleFrame.chunkLimit ? BleFrame.chunkLimit : mtu - 3);
    final parts = <Uint8List>[];
    for (var i = 0; i < frame.length; i += limit) {
      parts.add(Uint8List.view(frame.buffer, i, frame.length - i < limit ? frame.length - i : limit));
    }
    return parts;
  }

  Uint8List _aes(BleKeySession s, Uint8List data, bool encrypt) {
    final pad = pc.PKCS7Padding();
    final input = encrypt ? _pad(data, 16, pad) : data;
    final cbc = pc.CBCBlockCipher(pc.AESEngine());
    cbc.init(encrypt, pc.ParametersWithIV(pc.KeyParameter(s.key), s.iv));
    final out = Uint8List(input.length);
    var off = 0;
    while (off < input.length) { off += cbc.processBlock(input, off, out, off); }
    if (!encrypt) return out.sublist(0, out.length - pad.padCount(out));
    return out;
  }

  Uint8List _pad(Uint8List data, int block, pc.PKCS7Padding p) {
    p.init();
    final out = Uint8List(data.length + block - (data.length % block));
    out.setRange(0, data.length, data);
    final n = p.addPadding(out, data.length);
    return out.sublist(0, data.length + n);
  }

  Map<String, int> parseEvent(Uint8List frame) {
    if (frame.length < 10) return {'type': -1};
    final type = frame[5];
    if (type == 1) return {'type': 1, 'resultCode': frame[frame.length - 1]};
    if (type == 2 && frame.length >= 13) return {'type': 2, 'crc8': frame[6], 'trigger': frame[7], 'action': frame[8]};
    return {'type': type};
  }

  static int crc8(Uint8List bytes) {
    var crc = 0;
    for (final b in bytes) {
      crc ^= (b & 0xFF);
      for (var i = 0; i < 8; i++) { crc = ((crc << 1) ^ ((crc & 0x80) != 0 ? 0x07 : 0)) & 0xFF; }
    }
    return crc;
  }
}

extension on BigInt {
  Uint8List toUnsignedBigIntBytes() {
    var hex = toRadixString(16);
    if (hex.length % 2 == 1) hex = '0' + hex;
    return Uint8List.fromList(List.generate(hex.length ~/ 2, (i) => int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16)));
  }
}
