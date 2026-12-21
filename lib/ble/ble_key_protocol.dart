// Llave BLE Leapmotor - nucleo de protocolo (extraido de stephenwang1011/leapauto)
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as c;
import 'package:pointycastle/export.dart' as pc;
import 'package:pointycastle/ecc/ecc_fp.dart' as fp;

class BleKeyCertificate {
  final String vin;
  final int keyType; // 1 = SM2 (国密), 2 = EC/P-256
  final String ecdhPublicKey; // PEM CERTIFICATE (871 chars canon) o base64 65B 0x04+X+Y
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
  final _rand = pc.FortunaRandom()
    ..seed(pc.KeyParameter(Uint8List.fromList(List.generate(32, (_) => Random.secure().nextInt(256)))));

  Uint8List _sessionHash(int keyType, Uint8List data) =>
      keyType == 1 ? _sm3.process(data) : Uint8List.fromList(c.sha256.convert(data).bytes);

  static Uint8List le4(int v) => Uint8List(4)..buffer.asByteData().setInt32(0, v, Endian.little);

  Uint8List _ownPublicKey = Uint8List(65);
  Uint8List get ownPublicKey => _ownPublicKey;

  // pointycastle 4.0.0 no registra sm2p256v1 (RegistryFactoryException en
  // coche, beta.56): dominio propio con parametros oficiales GB/T 32918
  // (verificados contra IETF draft COSE SM y kernel Linux crypto/sm2.c).
  static pc.ECDomainParameters domainFor(int keyType) {
    if (keyType != 1) return pc.ECDomainParameters('secp256r1');
    BigInt h(String x) => BigInt.parse(x, radix: 16);
    final curve = fp.ECCurve(
      h('fffffffeffffffffffffffffffffffffffffffff00000000ffffffffffffffff'),
      h('fffffffeffffffffffffffffffffffffffffffff00000000fffffffffffffffc'),
      h('28e9fa9e9d9f5e344d5a9e4bcf6509a7f39789f515ab8f92ddbcbd414d940e93'),
    );
    final g = curve.createPoint(
      h('32c4ae2c1f1981195f9904466a39c9948fe30bbff2660be1715a4589334c74c7'),
      h('bc3736a2f4f6779c59bdcee36b692153d0a9877cc62a474002df32e52139f0a0'),
    );
    return pc.ECDomainParametersImpl('sm2p256v1', curve, g,
        h('fffffffeffffffffffffffffffffffff7203df6b21c6052b53bbf40939d54123'),
        BigInt.one);
  }

  Uint8List agree(BleKeyCertificate cert) {
    final domain = domainFor(cert.keyType);
    final carPub = decodePublicKey(cert.ecdhPublicKey, domain);
    if (cert.keyType == 1) {
      // Acuerdo de clave SM2 (GB/T 32918.3), no ECDH pelado: LeapControl
      // BleSm2Crypto.agree. beta.59 mandaba ECDH y el coche rechazaba la
      // auth con codigo 18 (no consta en LeapControl; encaja con que el
      // coche no puede descifrar el frame).
      final d = _randomScalar(domain.n);
      final r = sm2Agree(domain, d, carPub.Q!);
      _ownPublicKey = r.$1;
      return r.$2;
    }
    final kp = _generateKeyPair(domain);
    final agreement = pc.ECDHBasicAgreement()..init(kp.privateKey);
    final secret = agreement.calculateAgreement(carPub);
    var bytes = secret.toUnsignedBigIntBytes();
    if (bytes.length > 32) bytes = bytes.sublist(bytes.length - 32);
    while (bytes.length < 32) bytes = Uint8List.fromList([0] + bytes.toList());
    _ownPublicKey = encodePublicKey(kp.publicKey);
    return bytes;
  }

  BigInt _randomScalar(BigInt n) {
    final rnd = Random.secure();
    while (true) {
      final b = Uint8List.fromList(List.generate(32, (_) => rnd.nextInt(256)));
      final d = _big(b) % (n - BigInt.one) + BigInt.one;
      if (d > BigInt.zero && d < n) return d;
    }
  }

  static BigInt _xBar(BigInt x) =>
      (x & ((BigInt.one << 127) - BigInt.one)) | (BigInt.one << 127);

  /// ZA SM2 con userId por defecto 1234567812345678 (LeapControl).
  static Uint8List _sm2Za(pc.ECDomainParameters domain, dynamic point) {
    final uid = utf8.encode('1234567812345678');
    final g = domain.G;
    final material = <int>[
      (uid.length * 8) >> 8, (uid.length * 8) & 0xFF,
      ...uid,
      ..._bigBytes(domain.curve.a!.toBigInteger()!),
      ..._bigBytes(domain.curve.b!.toBigInteger()!),
      ..._bigBytes(g.x!.toBigInteger()!),
      ..._bigBytes(g.y!.toBigInteger()!),
      ..._bigBytes(point.x!.toBigInteger()!),
      ..._bigBytes(point.y!.toBigInteger()!),
    ];
    return pc.SM3Digest().process(Uint8List.fromList(material));
  }

  /// Acuerdo SM2: devuelve (clave publica propia 65B, secreto 32B).
  /// Cada parte usa su punto en ambos roles (protocolo recuperado).
  static (Uint8List, Uint8List) sm2Agree(
      pc.ECDomainParameters domain, BigInt d, dynamic peer) {
    final n = domain.n;
    final local = (domain.G * d)!;
    final t = ((_xBar(local.x!.toBigInteger()!) + BigInt.one) * d) % n;
    final peerFactor = (_xBar(peer.x!.toBigInteger()!) + BigInt.one) % n;
    final shared = ((peer * peerFactor)! * t)!;
    if (shared.isInfinity) throw ArgumentError('acuerdo SM2 invalido');
    final material = <int>[
      ..._bigBytes(shared.x!.toBigInteger()!),
      ..._bigBytes(shared.y!.toBigInteger()!),
      ..._sm2Za(domain, local),
      ..._sm2Za(domain, peer),
      0, 0, 0, 1,
    ];
    final secret = pc.SM3Digest().process(Uint8List.fromList(material));
    final pub = Uint8List.fromList([4] +
        _bigBytes(local.x!.toBigInteger()!) +
        _bigBytes(local.y!.toBigInteger()!));
    return (pub, secret);
  }

  pc.AsymmetricKeyPair<pc.ECPublicKey, pc.ECPrivateKey> _generateKeyPair(pc.ECDomainParameters domain) {
    final gen = pc.ECKeyGenerator()..init(pc.ParametersWithRandom(pc.ECKeyGeneratorParameters(domain), _rand));
    return gen.generateKeyPair();
  }


  /// Normaliza material base64/PEM (beta.58: en coche el certificado
  /// guardado es PEM CERTIFICATE y base64Decode pelado explotaba en el
  /// caracter 11). Quita cabeceras BEGIN/END, espacios y saltos, acepta
  /// base64url y relleno ausente. Error con campo y longitud, sin valor.
  static Uint8List decodeBleBase64(String campo, String valor) {
    var t = valor.trim();
    t = t.replaceAll(RegExp(r'-----BEGIN [^-]+-----'), '');
    t = t.replaceAll(RegExp(r'-----END [^-]+-----'), '');
    t = t.replaceAll(RegExp(r'\s+'), '').replaceAll('-', '+').replaceAll('_', '/');
    if (t.isEmpty) {
      throw ArgumentError('campo $campo vacio (len=${valor.length})');
    }
    t += '=' * ((4 - t.length % 4) % 4);
    try {
      return base64Decode(t);
    } on FormatException {
      throw ArgumentError('campo $campo no es base64/PEM valido (len=${valor.length})');
    }
  }

  /// Punto EC sin comprimir desde: 65B pelados, SPKI DER o certificado
  /// X.509 DER (PEM ya normalizado). En DER el punto vive en un BIT
  /// STRING 03 42 00 04||X||Y; se valida contra la ecuacion de la curva.
  static Uint8List extractEcPoint(String campo, Uint8List der, pc.ECDomainParameters domain) {
    bool enCurva(Uint8List pt) {
      if (pt.length != 65 || pt[0] != 4) return false;
      final x = _big(pt.sublist(1, 33)), y = _big(pt.sublist(33, 65));
      final curve = domain.curve;
      final q = BigInt.parse(domain.domainName == 'sm2p256v1'
          ? 'fffffffeffffffffffffffffffffffffffffffff00000000ffffffffffffffff'
          : 'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff', radix: 16);
      final lhs = (y * y) % q;
      final rhs = (x * x * x + curve.a!.toBigInteger()! * x + curve.b!.toBigInteger()!) % q;
      return lhs == rhs;
    }
    if (der.length == 65 && enCurva(der)) return der;
    for (var i = 0; i + 4 + 65 <= der.length; i++) {
      if (der[i] == 0x03 && der[i + 1] == 0x42 && der[i + 2] == 0x00 && der[i + 3] == 0x04) {
        final pt = Uint8List.sublistView(der, i + 3, i + 3 + 65);
        if (enCurva(pt)) return Uint8List.fromList(pt);
      }
    }
    // Ultimo recurso acotado: cualquier 0x04||X||Y que cumpla la curva.
    for (var i = 0; i + 65 <= der.length; i++) {
      if (der[i] == 0x04) {
        final pt = Uint8List.sublistView(der, i, i + 65);
        if (enCurva(pt)) return Uint8List.fromList(pt);
      }
    }
    throw ArgumentError('campo $campo sin punto EC valido en la curva (derLen=${der.length})');
  }

  pc.ECPublicKey decodePublicKey(String b64, pc.ECDomainParameters domain) {
    final bytes = extractEcPoint('ecdhPublicKey', decodeBleBase64('ecdhPublicKey', b64), domain);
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
    if (card.length < offset + 5) throw ArgumentError('campo passwordCard demasiado corto (len=${cert.passwordCard.length})');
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
    if (s.keyType == 1) return _sm4Cbc(s, data, encrypt);
    final cbc = pc.CBCBlockCipher(pc.AESEngine());
    cbc.init(encrypt, pc.ParametersWithIV(pc.KeyParameter(s.key), s.iv));
    final out = Uint8List(input.length);
    var off = 0;
    while (off < input.length) { off += cbc.processBlock(input, off, out, off); }
    if (!encrypt) return out.sublist(0, out.length - pad.padCount(out));
    return out;
  }


  // SM4 estandar (GB/T 32907) para certificados keyType=1; pointycastle
  // de esta version no trae SM4Engine. CBC + PKCS7 como el resto.
  static const _sm4Sbox = [
    0xD6,0x90,0xE9,0xFE,0xCC,0xE1,0x3D,0xB7,0x16,0xB6,0x14,0xC2,0x28,0xFB,0x2C,0x05,
    0x2B,0x67,0x9A,0x76,0x2A,0xBE,0x04,0xC3,0xAA,0x44,0x13,0x26,0x49,0x86,0x06,0x99,
    0x9C,0x42,0x50,0xF4,0x91,0xEF,0x98,0x7A,0x33,0x54,0x0B,0x43,0xED,0xCF,0xAC,0x62,
    0xE4,0xB3,0x1C,0xA9,0xC9,0x08,0xE8,0x95,0x80,0xDF,0x94,0xFA,0x75,0x8F,0x3F,0xA6,
    0x47,0x07,0xA7,0xFC,0xF3,0x73,0x17,0xBA,0x83,0x59,0x3C,0x19,0xE6,0x85,0x4F,0xA8,
    0x68,0x6B,0x81,0xB2,0x71,0x64,0xDA,0x8B,0xF8,0xEB,0x0F,0x4B,0x70,0x56,0x9D,0x35,
    0x1E,0x24,0x0E,0x5E,0x63,0x58,0xD1,0xA2,0x25,0x22,0x7C,0x3B,0x01,0x21,0x78,0x87,
    0xD4,0x00,0x46,0x57,0x9F,0xD3,0x27,0x52,0x4C,0x36,0x02,0xE7,0xA0,0xC4,0xC8,0x9E,
    0xEA,0xBF,0x8A,0xD2,0x40,0xC7,0x38,0xB5,0xA3,0xF7,0xF2,0xCE,0xF9,0x61,0x15,0xA1,
    0xE0,0xAE,0x5D,0xA4,0x9B,0x34,0x1A,0x55,0xAD,0x93,0x32,0x30,0xF5,0x8C,0xB1,0xE3,
    0x1D,0xF6,0xE2,0x2E,0x82,0x66,0xCA,0x60,0xC0,0x29,0x23,0xAB,0x0D,0x53,0x4E,0x6F,
    0xD5,0xDB,0x37,0x45,0xDE,0xFD,0x8E,0x2F,0x03,0xFF,0x6A,0x72,0x6D,0x6C,0x5B,0x51,
    0x8D,0x1B,0xAF,0x92,0xBB,0xDD,0xBC,0x7F,0x11,0xD9,0x5C,0x41,0x1F,0x10,0x5A,0xD8,
    0x0A,0xC1,0x31,0x88,0xA5,0xCD,0x7B,0xBD,0x2D,0x74,0xD0,0x12,0xB8,0xE5,0xB4,0xB0,
    0x89,0x69,0x97,0x4A,0x0C,0x96,0x77,0x7E,0x65,0xB9,0xF1,0x09,0xC5,0x6E,0xC6,0x84,
    0x18,0xF0,0x7D,0xEC,0x3A,0xDC,0x4D,0x20,0x79,0xEE,0x5F,0x3E,0xD7,0xCB,0x39,0x48,
  ];
  static int _rotl(int v, int b) => ((v << b) | (v >> (32 - b))) & 0xFFFFFFFF;
  static int _sm4Tau(int v) =>
      (_sm4Sbox[(v >> 24) & 0xFF] << 24) | (_sm4Sbox[(v >> 16) & 0xFF] << 16) |
      (_sm4Sbox[(v >> 8) & 0xFF] << 8) | _sm4Sbox[v & 0xFF];
  static int _u32(Uint8List b, int o) => (b[o] << 24) | (b[o+1] << 16) | (b[o+2] << 8) | b[o+3];
  static List<int> _sm4RoundKeys(Uint8List key) {
    const fk = [0xA3B1BAC6, 0x56AA3350, 0x677D9197, 0xB27022DC];
    final k = List<int>.generate(36, (i) => i < 4 ? _u32(key, i * 4) ^ fk[i] : 0);
    final rk = <int>[];
    for (var i = 0; i < 32; i++) {
      // CK bytes: (4i+j)*7 mod 256
      final ckReal = (((4*i)*7 & 0xFF) << 24) | (((4*i+1)*7 & 0xFF) << 16) |
          (((4*i+2)*7 & 0xFF) << 8) | ((4*i+3)*7 & 0xFF);
      final t = _sm4Tau(k[i+1] ^ k[i+2] ^ k[i+3] ^ ckReal);
      k[i+4] = k[i] ^ t ^ _rotl(t, 13) ^ _rotl(t, 23);
      rk.add(k[i+4]);
    }
    return rk;
  }
  static Uint8List _sm4Block(Uint8List block, List<int> rk, bool encrypt) {
    var x = List<int>.generate(4, (i) => _u32(block, i * 4));
    for (var i = 0; i < 32; i++) {
      final key = rk[encrypt ? i : 31 - i];
      final t = _sm4Tau(x[1] ^ x[2] ^ x[3] ^ key);
      final nx = x[0] ^ t ^ _rotl(t, 2) ^ _rotl(t, 10) ^ _rotl(t, 18) ^ _rotl(t, 24);
      x = [x[1], x[2], x[3], nx & 0xFFFFFFFF];
    }
    final out = Uint8List(16);
    for (var i = 0; i < 4; i++) {
      final v = x[3 - i];
      out[i*4] = (v >> 24) & 0xFF; out[i*4+1] = (v >> 16) & 0xFF;
      out[i*4+2] = (v >> 8) & 0xFF; out[i*4+3] = v & 0xFF;
    }
    return out;
  }
  Uint8List _sm4Cbc(BleKeySession s, Uint8List data, bool encrypt) {
    final pad = pc.PKCS7Padding();
    final input = encrypt ? _pad(data, 16, pad) : data;
    final rk = _sm4RoundKeys(s.key);
    final out = Uint8List(input.length);
    var prev = Uint8List.fromList(s.iv);
    for (var off = 0; off < input.length; off += 16) {
      final block = Uint8List.sublistView(input, off, off + 16);
      if (encrypt) {
        final xored = Uint8List.fromList(List.generate(16, (i) => block[i] ^ prev[i]));
        final enc = _sm4Block(xored, rk, true);
        out.setRange(off, off + 16, enc);
        prev = enc;
      } else {
        final dec = _sm4Block(Uint8List.fromList(block), rk, false);
        out.setRange(off, off + 16, List.generate(16, (i) => dec[i] ^ prev[i]));
        prev = Uint8List.fromList(block);
      }
    }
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

  /// MAC normalizada sin separadores, mayusculas ('' si no es MAC).
  static String normalizeMac(String mac) {
    final m = mac.toUpperCase().replaceAll(RegExp(r'[^0-9A-F]'), '');
    return RegExp(r'^[0-9A-F]{12}$').hasMatch(m) ? m : '';
  }

  /// MAC enmascarada para Estado/log: solo ultimos 2 hex (beta.68).
  static String maskMac(String mac) {
    final m = normalizeMac(mac);
    return m.isEmpty ? 'MAC-sin-fijar' : 'MAC-***' + m.substring(10);
  }

  /// Enmascara cualquier MAC (con o sin ':') dentro de un texto libre.
  static String maskMacsIn(String text) => text.replaceAllMapped(
      RegExp(r'\b(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}\b|\b[0-9A-Fa-f]{12}\b'),
      (m) => maskMac(m.group(0)!));

  /// Motivo de candidato Leapmotor en un anuncio (beta.68): la MAC
  /// conocida es una senal, no filtro excluyente; tambien vale el
  /// servicio FFFE o el UUID de minor 000001XX. '' = no candidato.
  static String scanCandidateReason({required String remoteId, required String wantedMac, required Iterable<String> serviceUuids}) {
    final wanted = normalizeMac(wantedMac);
    if (wanted.isNotEmpty && normalizeMac(remoteId) == wanted) return 'mac';
    final uuids = serviceUuids.map((u) => u.toLowerCase()).toList();
    if (uuids.contains('0000fffe-0000-1000-8000-00805f9b34fb')) return 'servicio';
    if (advertisedProtocolMinor(uuids) != null) return 'minor';
    return '';
  }

  /// Minor anunciado en el UUID de servicio 000001XX-... (LeapControl).
  static int? advertisedProtocolMinor(Iterable<String> uuids) {
    final re = RegExp(r'^000001([0-9a-f]{2})-0000-1000-8000-00805f9b34fb$');
    for (final u in uuids) {
      final m = re.firstMatch(u.toLowerCase());
      if (m != null) return int.parse(m.group(1)!, radix: 16);
    }
    return null;
  }

  /// Texto de autenticacion segun LeapControl (perfil legacy):
  /// epoch;plainText con [1]=accountId y [2]=deviceId;calibracion;flags;
  /// Calibracion 56;2.00;08;16. Flags beta.69: 4 con enabled=1
  /// (1;0;1;1) segun yipao/LeapMore CN, canon Z243. Antes minor<9
  /// mandaba 0;0 y minor>=9 1;0;0;0; yipao documenta que el 1 final
  /// isSupportBtn y el campo vacio tras los flags causan resultCode=9
  /// si faltan. Ultima hipotesis a ciegas: si repite 9, captura
  /// oficial o aparcar.
  /// Identidad deviceId para el texto auth (beta.67): la misma con la
  /// que la dk emitio signResult, android_<hex> oficial EU (beta.56).
  /// LeapControl CN provisiona y autentica con hex32 pelado, coherente
  /// en ambas capas; nosotros provisionamos android_ y desde beta.61
  /// autenticabamos con hex pelado: el signResult no casa con el texto
  /// y el coche rechaza codigo 9. Combinaciones ya probadas en coche:
  /// corto+android_ (beta.60), corto+hex (beta.61), uid largo+hex
  /// (beta.66), todas codigo 9; queda uid largo+android_.
  /// Identidad account para el texto auth: el accountId largo de la
  /// sesion v2 (el que firmo la dk al emitir signResult, beta.45 lo
  /// guarda en secure storage), NO el uid corto de la sesion vieja
  /// que la pantalla rellenaba desde client.userId y persistia en
  /// ble_acc. En coche beta.61: accountLen=6 y rechazo codigo 9.
  /// Devuelve '' si solo hay uid corto: el llamante debe pedir
  /// relogin v2, nunca usar el uid en silencio.
  static String authAccountId(String stored, String v2AccountId) {
    bool largo(String v) => v.trim().length >= 10;
    if (largo(v2AccountId)) return v2AccountId.trim();
    if (largo(stored)) return stored.trim();
    return '';
  }

  static String authDeviceId(String deviceId) {
    var d = deviceId.trim();
    if (d.startsWith('deviceId:')) d = 'android_' + d.substring(9);
    if (RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(d)) d = 'android_' + d;
    return d;
  }

  /// Coherencia del set provisionado antes de sobrescribir el guardado
  /// (beta.67): signResult decodifica a firma SM2/EC de 64 B,
  /// passwordCard >=80 ASCII, plainText 6 campos, ecdh con punto en
  /// curva. Devuelve '' si coherente o el campo que falla, sin valores.
  static String bleSetIncoherente({required String ecdhPublicKey, required int keyType, required String passwordCard, required String plainText, required String signResult}) {
    try {
      if (decodeBleBase64('signResult', signResult).length != 64) return 'signResult';
    } catch (_) { return 'signResult'; }
    if (passwordCard.length < 80 || passwordCard.codeUnits.any((u) => u > 127)) return 'passwordCard';
    if (plainText.split(';').length < 6) return 'plainText';
    try {
      extractEcPoint('ecdhPublicKey', decodeBleBase64('ecdhPublicKey', ecdhPublicKey), domainFor(keyType));
    } catch (_) { return 'ecdhPublicKey'; }
    return '';
  }

  /// Flags auth por minor (beta.70): la tabla oficial iOS 1.22.66 en
  /// yipao y lingpaozhikong mandan 2 switches si minor<9
  /// (legacyPassive=enabled&&autoUnlock, autoLock) y 4 si minor>=9
  /// (+autoUnlock, +isSupportBtn). Beta.68 minor8 con 0;0 dio codigo 9
  /// (error parseo parametros) y beta.69 con 1;0;1;1 dio codigo 1
  /// (validacion timestamp): el coche minor8 no espera los 2 campos
  /// extra de 1.9. Hipotesis beta.70: 1;0 en minor8.
  static String authFlagsFor(int protocolMinor) =>
      protocolMinor < 9 ? '1;0' : '1;0;1;1';

  static String buildAuthText({required int epoch, required String plainText, required String accountId, required String deviceId, required int protocolMinor}) {
    final fields = plainText.split(';').toList();
    if (fields.length < 6) throw ArgumentError('plainText incompleto: se esperan >=6 campos, hay ${fields.length}');
    fields[1] = accountId;
    fields[2] = authDeviceId(deviceId);
    return '$epoch;${fields.join(';')};56;2.00;08;16;${authFlagsFor(protocolMinor)};';
  }

  /// Evento 0xAC (LeapControl BleKeyProtocol.parseEvent): cabecera de
  /// 10 B, subtipo en frame[5], payload desde frame[10]. Subtipo 1 =
  /// rechazo, codigo de resultado en el ultimo byte del payload;
  /// subtipo 2 = accion de cierre (crc8, trigger, action en payload).
  /// beta.58 reconstruia [AA,AC]+payload perdiendo frame[2..9], asi que
  /// el subtipo leido era payload[3] y el rechazo nunca se mostraba:
  /// la app quedaba esperando tras el 0xAC len=16 del coche.
  Map<String, int> parseEvent(Uint8List frame) {
    if (frame.length < 10 || frame[0] != 0xAA || frame[1] != BleFrame.typeEvent) {
      return {'type': -1};
    }
    final subtype = frame[5];
    final payload = frame.sublist(10);
    if (subtype == 1) {
      if (payload.isEmpty) return {'type': -1, 'subtype': 1};
      return {'type': 1, 'subtype': 1, 'resultCode': payload.last};
    }
    if (subtype == 2) {
      if (payload.length < 3) return {'type': -1, 'subtype': 2};
      return {'type': 2, 'subtype': 2, 'crc8': payload[0], 'trigger': payload[1], 'action': payload[2]};
    }
    return {'type': subtype, 'subtype': subtype};
  }

  /// Tabla oficial handleResultCode 0..18 (app iOS 1.22.66, via yipao
  /// LeapBLEAuthenticationResult, beta.70). La tabla anterior era de
  /// LeapControl y estaba desplazada: 9 no es firma, es parseo de
  /// parametros (los flags); 1 es validacion de timestamp; 2 firma.
  static String resultCodeLabel(int code) => switch (code) {
        0 => 'autenticacion correcta',
        1 => 'validacion de timestamp no superada',
        2 => 'verificacion de firma no superada',
        3 => 'token caducado',
        4 => 'verificacion de token no superada',
        5 => 'timeout 5 s sin datos de la app',
        6 => 'codigo de comando invalido',
        7 => 'generacion de token fallida',
        8 => 'formato de paquete anomalo',
        9 => 'error de parseo de parametros',
        10 => 'parametros parseados pero invalidos',
        11 => 'descifrado de datos fallido',
        12 => 'negociacion de clave ECDH/SM2 fallida',
        13 => 'generacion de clave de sesion fallida',
        14 => 'tipo de paquete no parseable',
        15 => 'longitud de texto plano anomala',
        16 => 'version de protocolo inferior a 1.7',
        17 => 'chip de cifrado sin respuesta',
        18 => 'respuesta erronea del chip de cifrado',
        _ => 'codigo desconocido',
      };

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

/// Single-flight del camino scan/connect/auth (beta.61): en coche se
/// solaparon tres Conectando/Autenticando y el rechazo paso de 9 a 18.
class BleSingleFlight {
  bool _busy = false;
  bool get busy => _busy;
  bool tryAcquire() {
    if (_busy) return false;
    _busy = true;
    return true;
  }
  void release() => _busy = false;
}
