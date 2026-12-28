import 'ble/ble_key_provision.dart';
import 'windows_position.dart';
import 'tsp_sharecar.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart' as pc;
import 'car_log_bridge.dart';
import 'cert_store.dart';

// ============================================================
// Constantes reales, extraídas de leapmotor_api/const.py (pip)
// ============================================================
const String kBaseUrl = 'https://appgateway.leapmotor-international.de';
const String kAppVersion = '1.12.3';
const String kChannel = '1';
const String kDeviceType = '1';
const String kLanguage = 'en-GB';
const String kSource = 'leapmotor';
const String kP12EncAlg = '1';
const String kPolicyId = '20260204';
const String kOperpwdAesKey = 'f1cf0c025baec0e2';
const String kOperpwdAesIv = '6b6a1fe94e133fd7';

// ============================================================
// Nombres de las abilities del vehicle list (ability IDs).
// Mapeo tomado de markoceri/leapmotor-api (models.py, enum VehicleAbility),
// cruzado con el analisis de la APK oficial 1.15.3 (18/09/2026).
// ============================================================
const Map<int, String> kAbilityNames = {
  1: 'BASE',
  2: 'STATUS_DATA',
  3: 'TRUNK',
  4: 'AUTOPARK',
  5: 'GPS',
  6: 'AC_ON',
  7: 'BATTERY_DETAIL',
  8: 'AC_CYCLE',
  9: 'AC_PRESET',
  10: 'LOCK_UNLOCK',
  11: 'FIND_CAR',
  12: 'WINDOWS_C10',
  13: 'CHARGE_RELATED_1',
  14: 'SEAT_HEATING',
  15: 'STEERING_WHEEL',
  16: 'BLE_KEY',
  17: 'CLIMATE_ADVANCED',
  18: 'WINDSHIELD_DEFROST',
  19: 'REAR_HEAT',
  20: 'WINDOWS_T03_ALT',
  21: 'FRONT_SEAT_HEAT',
  22: 'REAR_SEAT_HEAT',
  23: 'SCREEN_SAVER',
  24: 'TRUNK_SPECIAL',
  25: 'CYCLIC_CHARGE',
  26: 'CHARGE_REPEAT_WEEKLY',
  27: 'CAR_TPMS',
  28: 'WINDSHIELD_DEFROST_TRIGGER',
  29: 'DRIVER_COPILOT',
  30: 'GPS_SHARING',
  31: 'MILEAGE_ENERGY',
  32: 'CALENDAR_SYNC',
  34: 'SPEED_LIMIT',
  35: 'CHARGE_LIMIT',
  36: 'WINDOWS_T03',
  37: 'AIR_CYCLE',
  38: 'PREPARE',
  40: 'FUEL_HEATING',
  42: 'DRIVER_SEAT_VENTILATION',
  43: 'PASSENGER_SEAT_VENTILATION',
  45: 'MOBILE_CONTROL',
  46: 'ON3_STRAIGHT_CALL',
  47: 'CYCLIC_CHARGE_TRIGGER',
  // 48 y 53: conflicto documentado. leapmotor-api los etiqueta
  // UNLOCK_CHARGE_GUN=48 y BLE_KEY_RESTART=53, pero kerniger/leapmotor-ha y
  // leapmotor-mate demostraron EMPIRICAMENTE (T03 sin 53: boton desbloquear
  // cable inerte y oculto en la app oficial; B10 con 53: funciona) que
  // 53 = UNLOCK_CHARGE_GUN. El 48 queda sin verificar (en T03 y B10 van
  // siempre juntos, no hay dump publico que los separe). La etiqueta
  // BLE_KEY_RESTART de leapmotor-api para la ability 53 era un error: el
  // reinicio de la llave BT es el cmdId 430 (verificado en el B10, v165),
  // que es del tier de comandos/rights, no de abilities.
  48: 'UNLOCK_CHARGE_GUN_ALT',
  49: 'PARKING_PHOTO',
  50: 'SENTINEL',
  51: 'WEEKLY_CHARGE_REPEAT',
  52: 'NAVIGATION',
  53: 'UNLOCK_CHARGE_GUN',
  // 57/59/60/69/70: solo las declara el B10 (plataforma LEAP 3.5), ausentes
  // en los volcados publicos del T03. Nadie las ha identificado (18/09/2026).
  // Deducciones: una es casi seguro el centinela (el B10 tiene centinela
  // funcional pero NO declara 50 SENTINEL: lo re-declara con codigo nuevo) y
  // otra probablemente V2L (vehicle-to-load, ausente en el T03).
  // 61: comun al T03 y al B10, significado desconocido.
  57: 'B10_NUEVA_57',
  59: 'B10_NUEVA_59',
  60: 'B10_NUEVA_60',
  61: 'COMUN_61',
  69: 'B10_NUEVA_69',
  70: 'B10_NUEVA_70',
};

/// Informe legible de la lista `abilities` del vehicle list.
/// Funcion pura (testeable sin red). Acepta la lista cruda del JSON, que
/// puede traer ints o strings, o cualquier otra cosa (entonces lo dice).
String abilitiesReport(dynamic abilities) {
  final buf = StringBuffer();
  if (abilities is! List || abilities.isEmpty) {
    buf.writeln('abilities: ausente o vacia (' + abilities.toString() + ')');
    return buf.toString();
  }
  final ids = <int>[];
  for (final a in abilities) {
    final id = a is num ? a.toInt() : int.tryParse(a.toString());
    if (id != null) ids.add(id);
  }
  ids.sort();
  buf.writeln('abilities (' + ids.length.toString() + '):');
  for (final id in ids) {
    final nombre = kAbilityNames[id] ?? 'DESCONOCIDA';
    buf.writeln('  ' + id.toString() + ' = ' + nombre);
  }
  return buf.toString();
}

// ============================================================
// SM4 (tablas y claves de ronda fijas, de leapmotor_api/crypto.py)
// ============================================================
const List<int> _sm4Sbox = [
  0xD6, 0x90, 0xE9, 0xFE, 0xCC, 0xE1, 0x3D, 0xB7, 0x16, 0xB6, 0x14, 0xC2, 0x28, 0xFB, 0x2C, 0x05,
  0x2B, 0x67, 0x9A, 0x76, 0x2A, 0xBE, 0x04, 0xC3, 0xAA, 0x44, 0x13, 0x26, 0x49, 0x86, 0x06, 0x99,
  0x9C, 0x42, 0x50, 0xF4, 0x91, 0xEF, 0x98, 0x7A, 0x33, 0x54, 0x0B, 0x43, 0xED, 0xCF, 0xAC, 0x62,
  0xE4, 0xB3, 0x1C, 0xA9, 0xC9, 0x08, 0xE8, 0x95, 0x80, 0xDF, 0x94, 0xFA, 0x75, 0x8F, 0x3F, 0xA6,
  0x47, 0x07, 0xA7, 0xFC, 0xF3, 0x73, 0x17, 0xBA, 0x83, 0x59, 0x3C, 0x19, 0xE6, 0x85, 0x4F, 0xA8,
  0x68, 0x6B, 0x81, 0xB2, 0x71, 0x64, 0xDA, 0x8B, 0xF8, 0xEB, 0x0F, 0x4B, 0x70, 0x56, 0x9D, 0x35,
  0x1E, 0x24, 0x0E, 0x5E, 0x63, 0x58, 0xD1, 0xA2, 0x25, 0x22, 0x7C, 0x3B, 0x01, 0x21, 0x78, 0x87,
  0xD4, 0x00, 0x46, 0x57, 0x9F, 0xD3, 0x27, 0x52, 0x4C, 0x36, 0x02, 0xE7, 0xA0, 0xC4, 0xC8, 0x9E,
  0xEA, 0xBF, 0x8A, 0xD2, 0x40, 0xC7, 0x38, 0xB5, 0xA3, 0xF7, 0xF2, 0xCE, 0xF9, 0x61, 0x15, 0xA1,
  0xE0, 0xAE, 0x5D, 0xA4, 0x9B, 0x34, 0x1A, 0x55, 0xAD, 0x93, 0x32, 0x30, 0xF5, 0x8C, 0xB1, 0xE3,
  0x1D, 0xF6, 0xE2, 0x2E, 0x82, 0x66, 0xCA, 0x60, 0xC0, 0x29, 0x23, 0xAB, 0x0D, 0x53, 0x4E, 0x6F,
  0xD5, 0xDB, 0x37, 0x45, 0xDE, 0xFD, 0x8E, 0x2F, 0x03, 0xFF, 0x6A, 0x72, 0x6D, 0x6C, 0x5B, 0x51,
  0x8D, 0x1B, 0xAF, 0x92, 0xBB, 0xDD, 0xBC, 0x7F, 0x11, 0xD9, 0x5C, 0x41, 0x1F, 0x10, 0x5A, 0xD8,
  0x0A, 0xC1, 0x31, 0x88, 0xA5, 0xCD, 0x7B, 0xBD, 0x2D, 0x74, 0xD0, 0x12, 0xB8, 0xE5, 0xB4, 0xB0,
  0x89, 0x69, 0x97, 0x4A, 0x0C, 0x96, 0x77, 0x7E, 0x65, 0xB9, 0xF1, 0x09, 0xC5, 0x6E, 0xC6, 0x84,
  0x18, 0xF0, 0x7D, 0xEC, 0x3A, 0xDC, 0x4D, 0x20, 0x79, 0xEE, 0x5F, 0x3E, 0xD7, 0xCB, 0x39, 0x48,
];

const List<int> _p12Sm4RoundKeys = [
  0x818FA553, 0xEBA3318D, 0x5FC3C93A, 0xBD1DADD9,
  0xBB61CAB9, 0x000FD7EA, 0xDC6E0166, 0xDA937279,
  0x607EE786, 0xB548754C, 0x107330E4, 0xEA17C186,
  0x0F56F74B, 0xB21E443C, 0xE1210FE2, 0x009995C8,
  0xE7529A48, 0x6EF474F6, 0x2AB06DF6, 0x43B11BE8,
  0x359D4A14, 0xC29E2CDE, 0x30CF6A3E, 0x79D1C806,
  0x7C502387, 0xAAAB9BC6, 0xF0FE744B, 0x1CAFC872,
  0x95A9D075, 0x88070D58, 0x22800475, 0x8391938B,
];

int _rotl32(int v, int bits) {
  v &= 0xFFFFFFFF;
  return ((v << bits) | (v >> (32 - bits))) & 0xFFFFFFFF;
}

int _u32be(Uint8List b, int offset) =>
    (b[offset] << 24) | (b[offset + 1] << 16) | (b[offset + 2] << 8) | b[offset + 3];

void _writeU32be(BytesBuilder out, int value) {
  out.add([(value >> 24) & 0xFF, (value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF]);
}

Uint8List _sm4EncryptBlock(Uint8List block) {
  int x0 = _u32be(block, 0), x1 = _u32be(block, 4), x2 = _u32be(block, 8), x3 = _u32be(block, 12);
  for (final roundKey in _p12Sm4RoundKeys) {
    final t = (x1 ^ x2 ^ x3 ^ roundKey) & 0xFFFFFFFF;
    final b = ((_sm4Sbox[(t >> 24) & 0xFF] << 24) |
            (_sm4Sbox[(t >> 16) & 0xFF] << 16) |
            (_sm4Sbox[(t >> 8) & 0xFF] << 8) |
            _sm4Sbox[t & 0xFF]) &
        0xFFFFFFFF;
    final newX = (x0 ^ b ^ _rotl32(b, 2) ^ _rotl32(b, 10) ^ _rotl32(b, 18) ^ _rotl32(b, 24)) & 0xFFFFFFFF;
    x0 = x1; x1 = x2; x2 = x3; x3 = newX;
  }
  final out = BytesBuilder();
  _writeU32be(out, x3); _writeU32be(out, x2); _writeU32be(out, x1); _writeU32be(out, x0);
  return out.toBytes();
}

Uint8List _p12MemoryEncode(Uint8List data) {
  final padLen = 16 - (data.length % 16);
  final padded = Uint8List(data.length + padLen);
  padded.setRange(0, data.length, data);
  for (int i = data.length; i < padded.length; i++) {
    padded[i] = padLen;
  }
  final out = BytesBuilder();
  for (int offset = 0; offset < padded.length; offset += 16) {
    out.add(_sm4EncryptBlock(padded.sublist(offset, offset + 16)));
  }
  return out.toBytes();
}

String _everyNth(String s, int step, int start) {
  final buf = StringBuffer();
  for (int i = start; i < s.length; i += step) {
    buf.write(s[i]);
  }
  return buf.toString();
}

String deriveAccountP12Password(String accountId, String uid) {
  final cn = crypto.md5.convert(ascii.encode(accountId)).toString();
  final cnEven = _everyNth(cn, 2, 0);
  final uidOdd = _everyNth(uid, 2, 1);
  final digest = crypto.sha256.convert(ascii.encode('$cn$cnEven$uidOdd')).bytes;
  final encoded = _p12MemoryEncode(Uint8List.fromList(digest));
  final b64 = base64.encode(encoded.sublist(0, 12));
  return b64.substring(0, b64.length < 15 ? b64.length : 15);
}

Uint8List hkdfSha256(Uint8List ikm, Uint8List salt, Uint8List info, int length) {
  final hmac = crypto.Hmac(crypto.sha256, salt.isEmpty ? Uint8List(32) : salt);
  final prk = hmac.convert(ikm).bytes;
  final t = <int>[];
  int blockIndex = 1;
  while (t.length < length) {
    final tBlock = crypto.Hmac(crypto.sha256, prk).convert(Uint8List.fromList([...t, ...info, blockIndex])).bytes;
    t.addAll(tBlock);
    blockIndex++;
  }
  return Uint8List.fromList(t.sublist(0, length));
}

String deriveSessionDeviceId(String? token, String fallbackDeviceId) {
  if (token == null || token.isEmpty) return fallbackDeviceId;
  try {
    final parts = token.split('.');
    if (parts.length < 2) return fallbackDeviceId;
    var payloadB64 = parts[1];
    payloadB64 += '=' * ((4 - payloadB64.length % 4) % 4);
    final payload = json.decode(utf8.decode(base64Url.decode(payloadB64))) as Map<String, dynamic>;
    final userName = (payload['user_name'] ?? '').toString();
    final segments = userName.split(',');
    if (segments.length >= 4 && segments[2].isNotEmpty) return segments[2];
  } catch (_) {}
  return fallbackDeviceId;
}

/// accountId largo desde claims del JWT v2, sin login nuevo:
/// claims directos o user_name "accountId:<v>,...,deviceID:...".
/// Solo valores largos (>=10): el uid corto no vale para auth BLE.
String deriveJwtAccountId(String? token) {
  if (token == null || token.isEmpty) return '';
  try {
    final parts = token.split('.');
    if (parts.length < 2) return '';
    var b = parts[1];
    b += '=' * ((4 - b.length % 4) % 4);
    final payload = json.decode(utf8.decode(base64Url.decode(b)));
    if (payload is! Map) return '';
    for (final k in const ['accountId', 'account_id', 'userId', 'user_id', 'id', 'sub']) {
      final v = payload[k]?.toString().trim() ?? '';
      if (v.length >= 10) return v;
    }
    final un = (payload['user_name'] ?? '').toString();
    for (final seg in un.split(',')) {
      final t = seg.trim();
      if (t.toLowerCase().startsWith('accountid:')) {
        final v = t.substring('accountId:'.length).trim();
        if (v.length >= 10) return v;
      }
    }
  } catch (_) {}
  return '';
}

/// Resolucion accountId largo BLE beta.64. El JWT v2 solo trae el
/// uid corto en user_name (accountId:<uid6>,...): derivar de el no
/// puede dar el largo. El largo vive en la sesion vieja
/// (loginData['id'], restaurado en _accountId/userId) y en la
/// respuesta v2login (data.accountId/id). Orden: v2 guardado,
/// sesion, JWT. Solo >=10; uid corto nunca.
(String, String) resolveBleAccountId(
    String? v2Stored, String? sessionAccountId, String? jwtToken,
    [List<(String?, String)> candidatos = const []]) {
  bool largo(String? v) => (v?.trim().length ?? 0) >= 10;
  if (largo(v2Stored)) return (v2Stored!.trim(), 'stored');
  if (largo(sessionAccountId)) return (sessionAccountId!.trim(), 'session');
  // Beta.65: el largo puede venir en uid (login viejo/v2), no en
  // accountId/id (EU: accountId numerico corto en JWT, canon Z3).
  for (final (v, src) in candidatos) {
    if (largo(v)) return (v!.trim(), src);
  }
  final jwt = deriveJwtAccountId(jwtToken);
  if (jwt.isNotEmpty) return (jwt, 'jwt');
  return ('', 'none');
}

/// Candidatos identidad de una respuesta login (viejo/v2): nombres
/// con evidencia canon/mate, solo largos. Diag sin valores.
(String, String) bleAccountFromLoginData(Map data) {
  for (final k in const ['accountId', 'id', 'uid', 'userId']) {
    final v = data[k]?.toString().trim() ?? '';
    if (v.length >= 10) return (v, 'login.' + k);
  }
  return ('', 'none');
}

/// accountId CORTO de certificado (beta.66): la password del p12 se
/// deriva de (accountId corto, uid largo). Beta.65 metio el uid largo
/// en _v2AccountId (identidad auth BLE) y _v2AccountClient derivo la
/// password con el: INCORRECT_PASSWORD. Identidades separadas:
/// auth = larga, cert/header userId = corta.
String certAccountIdFromLoginData(Map data) {
  for (final k in const ['accountId', 'id']) {
    final v = data[k]?.toString().trim() ?? '';
    if (v.isNotEmpty && v.length < 10) return v;
  }
  return '';
}

/// accountId corto desde user_name del JWT v2 (accountId:<corto>,...).
String deriveJwtCertAccountId(String? token) {
  if (token == null || token.isEmpty) return '';
  try {
    final parts = token.split('.');
    if (parts.length < 2) return '';
    var b = parts[1];
    b += '=' * ((4 - b.length % 4) % 4);
    final payload = json.decode(utf8.decode(base64Url.decode(b)));
    if (payload is! Map) return '';
    final un = (payload['user_name'] ?? '').toString();
    for (final seg in un.split(',')) {
      final t = seg.trim();
      if (t.toLowerCase().startsWith('accountid:')) {
        final v = t.substring('accountId:'.length).trim();
        if (v.isNotEmpty && v.length < 10) return v;
      }
    }
  } catch (_) {}
  return '';
}

/// Primera pareja (accountCorto, uid) que abre el p12, o null.
/// Pura con opener inyectado para tests sinteticos.
(String, String)? pickCertPair(
    List<(String?, String?)> candidatos, bool Function(String, String) abre) {
  final vistos = <String>{};
  for (final (acct, uid) in candidatos) {
    final a = acct?.trim() ?? '';
    final u = uid?.trim() ?? '';
    if (a.isEmpty || a.length >= 10 || u.isEmpty) continue;
    if (!vistos.add('$a|$u')) continue;
    if (abre(a, u)) return (a, u);
  }
  return null;
}

/// true si el p12 abre con la password derivada de (accountCorto, uid).
bool certPairOpens(String base64Cert, String accountCorto, String uid) {
  try {
    final p12 = base64.decode(base64Cert);
    final pw = deriveAccountP12Password(accountCorto, uid);
    final ctx = SecurityContext(withTrustedRoots: true);
    ctx.useCertificateChainBytes(p12, password: pw);
    ctx.usePrivateKeyBytes(p12, password: pw);
    return true;
  } catch (_) {
    return false;
  }
}

/// Nombres de claims del JWT (sin valores) para diag saneado.
List<String> jwtClaimNames(String? token) {
  if (token == null || token.isEmpty) return const [];
  try {
    final parts = token.split('.');
    if (parts.length < 2) return const [];
    var b = parts[1];
    b += '=' * ((4 - b.length % 4) % 4);
    final payload = json.decode(utf8.decode(base64Url.decode(b)));
    if (payload is Map) return payload.keys.map((k) => k.toString()).toList()..sort();
  } catch (_) {}
  return const [];
}

(String, String) deriveOperpwdKeyIv(String? token) {
  if (token == null || token.length < 64) {
    return (kOperpwdAesKey, kOperpwdAesIv);
  }
  final keySource = token.substring(0, 32);
  final ivSource = token.substring(32, 64);
  final keyText = crypto.md5.convert(utf8.encode(keySource)).toString().substring(8, 24);
  final ivText = crypto.md5.convert(utf8.encode(ivSource)).toString().substring(8, 24);
  return (keyText, ivText);
}

Uint8List _pkcs7Pad(Uint8List data, int blockSize) {
  final padLen = blockSize - (data.length % blockSize);
  final padded = Uint8List(data.length + padLen);
  padded.setRange(0, data.length, data);
  for (int i = data.length; i < padded.length; i++) {
    padded[i] = padLen;
  }
  return padded;
}

String encryptOperatePassword(String pin, String? token) {
  final (keyText, ivText) = deriveOperpwdKeyIv(token);
  final keyBytes = Uint8List.fromList(utf8.encode(keyText));
  final ivBytes = Uint8List.fromList(utf8.encode(ivText));
  final padded = _pkcs7Pad(Uint8List.fromList(utf8.encode(pin)), 16);
  final cipher = pc.CBCBlockCipher(pc.AESEngine())
    ..init(true, pc.ParametersWithIV(pc.KeyParameter(keyBytes), ivBytes));
  final output = Uint8List(padded.length);
  for (int offset = 0; offset < padded.length; offset += 16) {
    cipher.processBlock(padded, offset, output, offset);
  }
  return base64.encode(output);
}

const Map<String, String> kSignalToNamed = {
  '47': 'acInputSlowCharge', '1204': 'soc', '100003': 'preciseSoc', '1200': 'chargeRemainTime',
  '1178': 'batteryCurrent', '1177': 'batteryVoltage', '1197': 'dcInputFastCharge', '1149': 'chargeState',
  '1182': 'minBatteryTemp', '1186': 'batteryThermalRequest', '3736': 'chargeCompleted', '48': 'healthyChargeEnabled',
  '3260': 'expectedMileage', '2188': 'liveRemainingRange', '3257': 'maxRange', '3262': 'rangeMode',
  '3261': 'combinedRange', '3259': 'fuelRange', '3235': 'fuelLevel',
  '1319': 'speed', '1318': 'totalMileage', '1010': 'gearStatus', '1944': 'vehicleState',
  '1480': 'parkingBrakeState', '6048': 'speedLimit', '6047': 'speedLimitUnit', '12054': 'speedLimitActive',
  '1938': 'acSwitch', '2183': 'acSetting', '2184': 'acSettingRight', '1349': 'interiorTemp',
  '1943': 'recirculationMode', '1945': 'windshieldDefrost', '1946': 'rearWindowHeating', '3713': 'climateMode',
  '2669': 'rapidCooling', '2681': 'rapidHeating', '1939': 'acOperateMode', '1941': 'acAirVolume',
  '1298': 'driverDoorLockStatus', '1277': 'lbcmDriverDoorStatus', '1278': 'rbcmDriverDoorStatus',
  '1279': 'lbcmLeftRearDoorStatus', '1280': 'rbcmRightRearDoorStatus', '1281': 'bbcmBackDoorStatus',
  // v266: estado de ventanas (bits) + porcentaje como respaldo (nota LeapCo).
  '1693': 'windowFlState', '1694': 'windowFrState', '1695': 'windowRlState', '1696': 'windowRrState',
  '644': 'windowFlPercent', '645': 'windowFrPercent', '865': 'windowRlPercent', '866': 'windowRrPercent',
  '1256': 'bcmKeyPositionOn1', '1257': 'bcmKeyPositionOn2', '1258': 'bcmKeyPositionOn3',
  '2100': 'driverSeatHeating', '2101': 'driverSeatVentilation', '2118': 'passengerSeatHeating',
  '2119': 'passengerSeatVentilation', '1816': 'steeringWheelHeating', '1624': 'steeringWheelHeaterMinutes',
  '1255': 'vehicleSecurityActive', '3636': 'sentryMode', '49': 'leftMirrorHeating', '50': 'rightMirrorHeating',
  '1724': 'roofOpening',
  '2667': 'rightRearTirePressure',
  '2653': 'rightFrontTirePressure',
  '2646': 'leftFrontTirePressure',
  '2660': 'leftRearTirePressure',
  '2641': 'leftFrontTirePressureState',
  '2648': 'rightFrontTirePressureState',
  '2655': 'leftRearTirePressureState',
  '2662': 'rightRearTirePressureState',
};

Map<String, dynamic> mergeSignalToNamed(Map<String, dynamic> statusData) {
  final signal = statusData['signal'];
  if (signal is! Map) return statusData;
  final merged = Map<String, dynamic>.from(statusData);
  kSignalToNamed.forEach((signalId, namedField) {
    if (signal.containsKey(signalId) && !merged.containsKey(namedField)) {
      merged[namedField] = signal[signalId];
    }
  });
  // El backend manda las senales 3724/2191 y 3725/2190 en VALOR ABSOLUTO.
  // Verificado en el snapshot del 29/07: senal 2 = -2.987649 y senal 3724 =
  // 2.987649, el mismo numero hasta el ultimo decimal, sin signo. En longitud
  // oeste (toda Espana) tirar de un fallback situaria el coche en el hemisferio
  // equivocado, a unos 500 km de distancia.
  //
  // No se corrige nada a proposito: el signo correcto no se puede deducir del
  // propio snapshot cuando falta la senal 2, haria falta la ultima posicion
  // conocida y esta funcion es pura. La senal 2 va primera y hasta hoy nunca ha
  // faltado. Se deja traza para saber si eso llega a pasar alguna vez; si el
  // log nunca lo registra, no hay nada que arreglar.
  if (!merged.containsKey('longitude')) {
    for (final lonSignal in ['2', '3724', '2191']) {
      if (signal.containsKey(lonSignal)) {
        merged['longitude'] = signal[lonSignal];
        if (lonSignal != '2') {
          CarLogBridge.log('GPS lon por fallback senal ' + lonSignal +
              ' = ' + signal[lonSignal].toString() + ' (signo NO fiable)');
        }
        break;
      }
    }
  }
  if (!merged.containsKey('latitude')) {
    for (final latSignal in ['3', '3725', '2190']) {
      if (signal.containsKey(latSignal)) {
        merged['latitude'] = signal[latSignal];
        if (latSignal != '3') {
          CarLogBridge.log('GPS lat por fallback senal ' + latSignal +
              ' = ' + signal[latSignal].toString());
        }
        break;
      }
    }
  }
  return merged;
}

double? _asDouble(dynamic v) => v == null ? null : (v is num ? v.toDouble() : double.tryParse(v.toString()));
int? _asInt(dynamic v) => v == null ? null : (v is num ? v.toInt() : int.tryParse(v.toString()));
int? _rangePositivo(dynamic v) { final n = _asInt(v); return (n != null && n > 0) ? n : null; }
bool? _asBool(dynamic v) {
  if (v == null) return null;
  if (v is bool) return v;
  if (v is num) return v != 0;
  return v.toString() == '1' || v.toString().toLowerCase() == 'true';
}

class VehicleStatus {
  final int? soc;
  final double? preciseSoc;
  final int? chargeState;
  final bool? acInputSlowCharge;
  final bool? dcInputFastCharge;
  final int? batteryThermalRequest;
  final int? liveRemainingRange;
  final double? latitude;
  final double? longitude;
  final bool? acSwitch;
  final bool? driverDoorLockStatus;
  final bool? bbcmBackDoorStatus;
  final int? sentryMode;
  final int? windowFlState, windowFrState, windowRlState, windowRrState;
  final int? windowFlPercent, windowFrPercent, windowRlPercent, windowRrPercent;
  final int? totalMileage;
  final double? speed;
  final bool? chargeCompleted;
  final int? minBatteryTemp;
  final double? interiorTemp;
  final int? leftFrontTireKpa;
  final int? rightFrontTireKpa;
  final int? leftRearTireKpa;
  final int? rightRearTireKpa;
  final Map<String, dynamic> raw;

  VehicleStatus({
    this.soc, this.preciseSoc, this.chargeState, this.acInputSlowCharge, this.dcInputFastCharge,
    this.batteryThermalRequest, this.liveRemainingRange, this.latitude, this.longitude, this.acSwitch,
    this.driverDoorLockStatus, this.bbcmBackDoorStatus, this.sentryMode, this.totalMileage,
    this.windowFlState, this.windowFrState, this.windowRlState, this.windowRrState,
    this.windowFlPercent, this.windowFrPercent, this.windowRlPercent, this.windowRrPercent,
    this.speed, this.chargeCompleted, this.minBatteryTemp, this.interiorTemp,
    this.leftFrontTireKpa, this.rightFrontTireKpa, this.leftRearTireKpa, this.rightRearTireKpa,
    required this.raw,
  });

  int? get chargeLimitPercent {
    final config = raw['config'];
    if (config is! Map) return null;
    for (final v in config.values) {
      if (v is Map && v.containsKey('percent') && v.containsKey('cycles')) {
        final p = v['percent'];
        if (p is num) return p.toInt();
      }
    }
    return null;
  }

  bool get isLocked => driverDoorLockStatus ?? false;
  /// Cargando de verdad: chargeState activo Y enchufado Y carga no
  /// completada. chargeState != 0 tambien se da con la regeneracion al
  /// conducir y con la carga terminada: causaba falsos "Cargando" y
  /// sesiones fantasma en el historial.
  /// Derivacion por potencia medida (issue #13): algunos coches (p. ej.
  /// Reev) no ponen chargeState != 0 al cargar en AC a maxima potencia.
  /// Regla: enchufado (descartando V2L, senal 47 == 2, que tambien reporta
  /// enchufado) y potencia de bateria <= -1 kW (negativa = entrando).
  /// Umbral 1 kW: el standby enchufado ronda 0,1-0,5 kW y las cargas AC
  /// empiezan en ~1,4 kW.
  /// Modo del puerto AC (senal 47): 0 reposo / 1 carga AC / 2 V2L.
  /// El raw puede traerlo como num o como String segun el payload.
  int? get modoPuertoAc {
    final v = raw['acInputSlowCharge'];
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }

  bool get _cargandoPorPotencia {
    if (!isPluggedIn) return false;
    if (modoPuertoAc == 2) return false; // V2L, no carga
    final kw = batteryPowerKw;
    if (kw == null) return false;
    if (kw <= -1.0) return true;
    // Issue #37 (B10 Reev, beta.39): cargando en AC a 6,3 kW con el tile
    // en "Sin carga". chargeState venia a 0 y la potencia medida no
    // cumplia kw <= -1 (signo de batteryCurrent no fiable en ese coche).
    // Si el puerto AC declara modo carga (47 == 1) y hay >= 1 kW en
    // valor absoluto, es carga aunque el signo venga al reves. El umbral
    // descarta el standby enchufado (0,1-0,5 kW) y el 47 == 2 de arriba
    // sigue descartando V2L.
    return modoPuertoAc == 1 && kw.abs() >= 1.0;
  }

  bool get isCharging =>
      ((chargeState ?? 0) != 0 || _cargandoPorPotencia) &&
      isPluggedIn &&
      (chargeCompleted != true);
  /// Ruedas con estado de presion anomalo (no normal). Lee los *PressureState
  /// del raw. Convencion habitual: 0/1 = normal, otro valor = alerta. Devuelve
  /// las etiquetas legibles de las ruedas afectadas (vacio = todo normal).
  List<String> get tirePressureAlerts {
    final map = {
      'leftFrontTirePressureState': 'Del. izq.',
      'rightFrontTirePressureState': 'Del. der.',
      'leftRearTirePressureState': 'Tras. izq.',
      'rightRearTirePressureState': 'Tras. der.',
    };
    final out = <String>[];
    map.forEach((key, label) {
      final v = raw[key];
      final n = v is num ? v.toInt() : (v is String ? int.tryParse(v) : null);
      if (n != null && n > 1) out.add(label);
    });
    return out;
  }

  /// Potencia instantanea de la bateria en kW (corriente x voltaje / 1000).
  /// Positivo = saliendo (consumo/carga), negativo = entrando por regeneracion.
  /// Unidades del coche confirmadas en A y V (p. ej. 19,8 A x 422,1 V = 8,4 kW).
  double? get batteryPowerKw {
    final c = raw['batteryCurrent'];
    final v = raw['batteryVoltage'];
    final cn = c is num ? c.toDouble() : (c is String ? double.tryParse(c) : null);
    final vn = v is num ? v.toDouble() : (v is String ? double.tryParse(v) : null);
    if (cn == null || vn == null) return null;
    return cn * vn / 1000.0;
  }

  bool get isPluggedIn => (acInputSlowCharge ?? false) || (dcInputFastCharge ?? false);

  factory VehicleStatus.fromRaw(Map<String, dynamic> statusData) {
    final m = mergeSignalToNamed(statusData);
    return VehicleStatus(
      soc: _asInt(m['soc']), preciseSoc: _asDouble(m['preciseSoc']), chargeState: _asInt(m['chargeState']),
      acInputSlowCharge: _asBool(m['acInputSlowCharge']), dcInputFastCharge: _asBool(m['dcInputFastCharge']),
      batteryThermalRequest: _asInt(m['batteryThermalRequest']),
      // Fallback a expectedMileage (senal 3260): confirmado en un T03 que
      // liveRemainingRange (senal 2188) no llega, dejando la autonomia
      // siempre vacia. expectedMileage SI llega y es coherente (concuerda
      // con su propio campo expectedMileageMile del mismo snapshot), pero
      // no esta confirmado al 100% que sea el mismo concepto exacto que
      // "autonomia en vivo" en todos los modelos -- se usa solo como ultimo
      // recurso, cuando la senal principal no esta disponible.
      // #45 REEV: 2188 puede venir a 0 (presente, no ausente) y el ??
      // no caia al fallback: autonomia clavada en 0. Un 0 no es autonomia
      // creible con bateria; se prueba combinada 3261 y electrica 3260
      // (Mate, B10 REEV real: 3260 electrica, 3261 combinada, 3259 gasolina).
      liveRemainingRange: _rangePositivo(m['liveRemainingRange']) ??
          _rangePositivo(m['combinedRange']) ??
          _rangePositivo(m['expectedMileage']),
      latitude: _asDouble(m['latitude']), longitude: _asDouble(m['longitude']), acSwitch: _asBool(m['acSwitch']),
      driverDoorLockStatus: _asBool(m['driverDoorLockStatus']), bbcmBackDoorStatus: _asBool(m['bbcmBackDoorStatus']),
      sentryMode: _asInt(m['sentryMode']), totalMileage: _asInt(m['totalMileage']),
      windowFlState: _asInt(m['windowFlState']), windowFrState: _asInt(m['windowFrState']),
      windowRlState: _asInt(m['windowRlState']), windowRrState: _asInt(m['windowRrState']),
      windowFlPercent: _asInt(m['windowFlPercent']), windowFrPercent: _asInt(m['windowFrPercent']),
      windowRlPercent: _asInt(m['windowRlPercent']), windowRrPercent: _asInt(m['windowRrPercent']),
      speed: _asDouble(m['speed']), chargeCompleted: _asBool(m['chargeCompleted']),
      minBatteryTemp: _asInt(m['minBatteryTemp']), interiorTemp: _asDouble(m['interiorTemp']),
      leftFrontTireKpa: _asInt(m['leftFrontTirePressure']), rightFrontTireKpa: _asInt(m['rightFrontTirePressure']),
      leftRearTireKpa: _asInt(m['leftRearTirePressure']), rightRearTireKpa: _asInt(m['rightRearTirePressure']),
      raw: m,
    );
  }
}

class Vehicle {
  final String vin;
  final String carType;
  final String? nickName;
  final String? carId;

  Vehicle({required this.vin, required this.carType, this.nickName, this.carId});

  String get statusPath =>
      (const {'b10', 'b11', 'b05'}.contains(carType.toLowerCase()))
          ? 'c10'
          : carType.toLowerCase();

  /// v3.60.207: el T03 (y otros modelos) reportan un carType que NO coincide
  /// con su ruta de estado (un T03 reporta 'a10' y /status/get/a10 es 404:
  /// visto en el carlog de un usuario). Se prueba una cadena de candidatos
  /// y se usa la primera que responda; la buena se recuerda por VIN.
  List<String> get statusPathCandidates {
    final t = carType.toLowerCase();
    // v3.60.215: el B05 tambien responde por C10 (markoceri/leapmotor-api,
    // oct 2026: "map B05 vehicle status requests to the C10 endpoint").
    if (t == 'b10' || t == 'b11' || t == 'b05') return ['c10'];
    final list = <String>[t];
    // v3.60.208: mas candidatos para modelos como el T03/B03X (carType
    // 'a10'). 't03' existe en el servidor pero devolvio code 100 "No data
    // found" para un VIN de T03: los datos estan en otra ruta aun por
    // identificar. Cada intento queda registrado en el error final.
    for (final c in ['t03', 'c10', 'c11', 'b03']) {
      if (!list.contains(c)) list.add(c);
    }
    return list;
  }

  factory Vehicle.fromDict(Map<String, dynamic> d) => Vehicle(
        vin: d['vin']?.toString() ?? '',
        carType: d['carType']?.toString() ?? '',
        nickName: d['nickName']?.toString(),
        carId: d['carId']?.toString(),
      );
}

/// Ventana lunes-domingo de la semana anterior en UTC (epoch en segundos).
/// Replica previous_week_window_seconds() de la libreria Python de referencia:
/// la API de getLastweekEC espera exactamente esa ventana.
(int, int) previousWeekWindowSeconds([DateTime? now]) {
  final n = (now ?? DateTime.now()).toUtc();
  final hoyUtc = DateTime.utc(n.year, n.month, n.day);
  final esteLunes = hoyUtc.subtract(Duration(days: n.weekday - DateTime.monday));
  final inicio = esteLunes.subtract(const Duration(days: 7));
  final fin = esteLunes.subtract(const Duration(seconds: 1));
  return (inicio.millisecondsSinceEpoch ~/ 1000, fin.millisecondsSinceEpoch ~/ 1000);
}

double _toDoubleSafe(dynamic v) =>
    v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0.0;

int _toIntSafe(dynamic v) =>
    v is num ? v.toInt() : int.tryParse(v?.toString() ?? '') ?? 0;

/// cmdContent de send_destination (cmdId=180): JSON compacto con las claves
/// en el orden exacto de la referencia Python (address, addressname,
/// latitude, linenum, longitude) y coordenadas como STRING.
String destinationCmdContent({
  required String address,
  required String addressName,
  required double latitude,
  required double longitude,
}) =>
    json.encode({
      'address': address,
      'addressname': addressName,
      'latitude': latitude.toString(),
      'linenum': '0',
      'longitude': longitude.toString(),
    });

/// Una semana de consumo oficial (getLastNweeks100kmECAndRank).
class WeeklyConsumption {
  final String weekStart, weekEnd;
  final double hundredKmEC, hundredMiKwhEC;
  const WeeklyConsumption({
    required this.weekStart,
    required this.weekEnd,
    required this.hundredKmEC,
    required this.hundredMiKwhEC,
  });

  factory WeeklyConsumption.fromMap(Map<String, dynamic> m) => WeeklyConsumption(
        weekStart: m['weekStart']?.toString() ?? '',
        weekEnd: m['weekEnd']?.toString() ?? '',
        hundredKmEC: _toDoubleSafe(m['hundredKmEC']),
        hundredMiKwhEC: _toDoubleSafe(m['hundredMiKwhEC']),
      );
}

/// Ranking oficial de consumo frente a otros conductores.
class ConsumptionRank {
  final int result;
  final String rank;
  final double hundredKmEC, hundredMiKwhEC;
  const ConsumptionRank({
    required this.result,
    required this.rank,
    required this.hundredKmEC,
    required this.hundredMiKwhEC,
  });

  factory ConsumptionRank.fromMap(Map<String, dynamic> m) => ConsumptionRank(
        result: (m['result'] as num?)?.toInt() ?? int.tryParse(m['result']?.toString() ?? '') ?? 0,
        rank: m['rank']?.toString() ?? '',
        hundredKmEC: _toDoubleSafe(m['hundredKmEC']),
        hundredMiKwhEC: _toDoubleSafe(m['hundredMiKwhEC']),
      );
}

/// Respuesta de getLastNweeks100kmECAndRank: ranking + hasta 6 semanas.
class ConsumptionWeeklyRank {
  final ConsumptionRank rank;
  final List<WeeklyConsumption> weekly;
  const ConsumptionWeeklyRank({required this.rank, required this.weekly});

  factory ConsumptionWeeklyRank.fromMap(Map<String, dynamic> m) => ConsumptionWeeklyRank(
        rank: ConsumptionRank.fromMap(
            Map<String, dynamic>.from(m['rankResult'] as Map? ?? const {})),
        weekly: [
          for (final w in (m['weeklyEC'] as List? ?? const []))
            WeeklyConsumption.fromMap(Map<String, dynamic>.from(w as Map)),
        ],
      );
}

/// Desglose oficial de la semana pasada (getLastweekEC), en kWh.
/// OJO: la API devuelve los valores como STRINGS.
class ConsumptionLastWeekBreakdown {
  final double driverEC, acEC, otherEC;
  const ConsumptionLastWeekBreakdown({
    required this.driverEC,
    required this.acEC,
    required this.otherEC,
  });

  double get totalEC =>
      ((driverEC + acEC + otherEC) * 100).roundToDouble() / 100;

  factory ConsumptionLastWeekBreakdown.fromMap(Map<String, dynamic> m) =>
      ConsumptionLastWeekBreakdown(
        driverEC: _toDoubleSafe(m['driverEC']),
        acEC: _toDoubleSafe(m['acEC']),
        otherEC: _toDoubleSafe(m['otherEC']),
      );
}

/// Detalle oficial de kilometraje (mileage/energy/detail).
/// OJO: los valores pueden venir como STRINGS, como en getLastweekEC.
class MileageEnergyDetail {
  final double totalMileageKm, totalMileageMile;
  final int deliveryDays;
  const MileageEnergyDetail({
    required this.totalMileageKm,
    required this.totalMileageMile,
    required this.deliveryDays,
  });

  factory MileageEnergyDetail.fromMap(Map<String, dynamic> m) => MileageEnergyDetail(
        totalMileageKm: _toDoubleSafe(m['totalmileage']),
        totalMileageMile: _toDoubleSafe(m['totalmileageMile']),
        deliveryDays: _toIntSafe(m['deliveryDays']),
      );
}

/// Version de software/firmware instalada y OTA pendiente (hotspot/fetch,
/// v216). OJO: la respuesta trae campos sensibles (downloadURL, sign, md5,
/// sha256) que el parser DESCARTA deliberadamente; nunca deben llegar al
/// carlog ni a la UI.
class SoftwareInfo {
  final String currentVersion;
  final DateTime? currentInstalledAt;
  final bool updateAvailable;
  final String? newVersion;
  final String? releaseNotes;
  final int packageCount;
  final int totalBytes;
  final List<SoftwarePackage> packages;
  const SoftwareInfo({
    required this.currentVersion,
    required this.currentInstalledAt,
    required this.updateAvailable,
    required this.newVersion,
    required this.releaseNotes,
    required this.packageCount,
    required this.totalBytes,
    required this.packages,
  });

  String get totalSizeLabel => formatBytes(totalBytes);

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'kB', 'MB', 'GB'];
    var v = bytes.toDouble();
    var u = 0;
    while (v >= 1024 && u < units.length - 1) {
      v /= 1024;
      u++;
    }
    return '${v.toStringAsFixed(v >= 100 || u == 0 ? 0 : 1)} ${units[u]}';
  }
}

/// Un paquete de la OTA pendiente (una ECU/ modulo).
class SoftwarePackage {
  final String product, softversion, softNumber, hardware;
  final int fileSize;
  const SoftwarePackage({
    required this.product,
    required this.softversion,
    required this.softNumber,
    required this.hardware,
    required this.fileSize,
  });

  factory SoftwarePackage.fromMap(Map<String, dynamic> m) => SoftwarePackage(
        product: (m['product'] as String? ?? '').trim(),
        softversion: (m['softversion'] as String? ?? '').trim(),
        softNumber: (m['softNumber'] as String? ?? '').trim(),
        hardware: (m['hardware'] as String? ?? '').trim(),
        fileSize: _toIntSafe(m['fileSize']),
      );

  String get sizeLabel => SoftwareInfo.formatBytes(fileSize);
}

/// Invitacion de comparticion de coche recibida (getsharemsg, v217).
class ShareInvitation {
  final int msgId;
  final String shareUserId;
  final String vin;
  final String carId;
  final String carType;
  final String carAlias;
  final String ownerName;
  final String moduleRights;
  final int shareTimeMs;
  const ShareInvitation({
    required this.msgId,
    required this.shareUserId,
    required this.vin,
    required this.carId,
    required this.carType,
    required this.carAlias,
    required this.ownerName,
    required this.moduleRights,
    required this.shareTimeMs,
  });

  bool get hasBasic => moduleRights.split(',').contains('100');
  bool get hasVehicleControl => moduleRights.split(',').contains('200');
  bool get hasPositioning => moduleRights.split(',').contains('300');
  bool get hasMileageEnergy => moduleRights.split(',').contains('400');

  DateTime? get shareTime =>
      shareTimeMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(shareTimeMs, isUtc: true)
              .toLocal()
          : null;
}

/// Parser puro y testeable de getsharemsg (v217). Tolerante con campos
/// ausentes o con tipos distintos.
List<ShareInvitation> parseShareInvitations(dynamic data) {
  // v244: el sobre de getsharemsg puede variar: data, data.list, data.data,
  // data.records. Normalizar a la lista de items.
  if (data is Map) {
    final d = data['data'];
    if (d is List) data = d;
    else if (d is Map) {
      data = d['list'] ?? d['data'] ?? d['records'] ?? const [];
    } else {
      data = const [];
    }
  }
  if (data is! List) return const [];
  final out = <ShareInvitation>[];
  for (final e in data) {
    if (e is! Map) continue;
    final m = Map<String, dynamic>.from(e);
    out.add(ShareInvitation(
      msgId: _toIntSafe(m['msgid']),
      shareUserId: (m['shareUserid']?.toString() ?? '').trim(),
      vin: (m['carCode']?.toString() ?? '').trim(),
      carId: (m['carId']?.toString() ?? '').trim(),
      carType: (m['carType']?.toString() ?? '').trim(),
      carAlias: (m['carAlias']?.toString() ?? '').trim(),
      ownerName: (m['nickName'] ?? m['email'] ?? m['mobileNumber'] ?? '')
          .toString()
          .trim(),
      moduleRights: (m['moduleRights']?.toString() ?? '').trim(),
      shareTimeMs: _toIntSafe(m['shareTime']),
    ));
  }
  return out;
}

/// Usuario con acceso compartido a un coche de ESTA cuenta (owner-side,
/// v218). Campos defensivos: la API aun no esta confirmada.
class SharedUser {
  final String shareUserId;
  final String nickName;
  final String email;
  final String mobileNumber;
  final String moduleRights;
  final int expireTimeMs;
  const SharedUser({
    required this.shareUserId,
    required this.nickName,
    required this.email,
    required this.mobileNumber,
    required this.moduleRights,
    required this.expireTimeMs,
  });

  String get displayName => nickName.isNotEmpty
      ? nickName
      : (email.isNotEmpty ? email : (mobileNumber.isNotEmpty ? mobileNumber : '?'));

  bool get hasBasic => moduleRights.split(',').contains('100');
  bool get hasVehicleControl => moduleRights.split(',').contains('200');
  bool get hasPositioning => moduleRights.split(',').contains('300');
  bool get hasMileageEnergy => moduleRights.split(',').contains('400');
}

/// Parser tolerante del listado owner-side (v218).
List<SharedUser> parseSharedUsers(dynamic data) {
  // v234: el server devuelve el sobre completo {"code":0,"data":[...]}.
  // Aceptar sobre o lista directa (los mocks antiguos pasaban la lista).
  if (data is Map) data = data['data'];
  if (data is! List) return const [];
  final out = <SharedUser>[];
  for (final e in data) {
    if (e is! Map) continue;
    final m = Map<String, dynamic>.from(e);
    out.add(SharedUser(
      shareUserId: (m['shareUserid'] ?? m['shareUserId'] ?? m['shareuserid'] ?? m['userid'] ?? m['userId'] ?? '')
          .toString(),
      nickName: (m['nickName'] ?? m['nickname'] ?? '').toString(),
      email: (m['email'] ?? '').toString(),
      mobileNumber: (m['mobileNumber'] ?? m['mobile'] ?? '').toString(),
      moduleRights: (m['moduleRights'] ?? '').toString(),
      expireTimeMs: _toIntSafe(m['expireTime']),
    ));
  }
  return out;
}

/// Parametros de invitacion owner-side (v218). Puro y testeable.
Map<String, String> buildShareInviteParams({
  required String vin,
  required String userId,
  required String invitee,
  String moduleRights = '100,200,300,400',
  int durationType = 0,
}) =>
    {
      'carCode': vin,
      'durationType': '$durationType',
      'email': invitee,
      'moduleRights': moduleRights,
      'userId': userId,
    };

/// Candidatos owner-side de comparticion (v219). Se prueban en orden
/// hasta que uno no devuelva HTTP 404; el ganador se cachea en sesion.
/// Confirmado el 17/10: getsharelist -> 404 (el gateway enruta, el
/// nombre no existe). La respuesta cruda de cada intento va al carlog.
/// Candidatos owner-side (v220): rutas RELATIVAS completas bajo
/// /carownerservice/oversea/. Formato "ruta" o "ruta|extra=valor"
/// (para variantes del endpoint EXISTENTE getsharemsg con parametros
/// de direccion: el listado owner-side podria salir del mismo endpoint
/// que el de invitaciones recibidas). v219 confirmo que 7 nombres bajo
/// sharecar/ dan 404; la familia de nombres debe ser otra.
/// Candidatos owner-side (v221): tras 20 intentos 404 en sharecar/ sin
/// v232: getsharevechiclelist CONFIRMADO (respondio del server, code 112).
/// versionar, se prueba el versionado estilo casa (vehicle/v1/list ->
/// sharecar/v1/...), la inversion carshare/, y paginacion. Si todo falla,
/// el owner-side no es REST descubrible y toca la captura de la app
/// oficial (RPI/Waydroid) o la issue a markoceri.
const List<String> kShareListCandidates = [
  // SIN /v1/ (getsharemsg funciona asi, v217). Nombres del DEX.
  'sharecar/getsharevechiclelist', 'sharecar/getsharevehiclelist',
  'sharecar/getsharelist', 'sharecar/getlist', 'sharecar/list',
  'sharecar/query', 'sharecar/page',
];
const List<String> kShareFindEmailCandidates = [
  // v235: CONFIRMADO en dump caliente (el TSP usaba payload 'email=').
  'sharecar/email/find',
];

const List<String> kShareInviteCandidates = [
  // v232: nombre CONFIRMADO en strings del DEX.
  'sharecar/sendshare',
  'sharecar/v1/addshare', 'sharecar/v1/invite', 'sharecar/v1/create',
  'sharecar/v1/addsharemsg', 'sharecar/v1/sendmsg', 'sharecar/v1/add',
  'carshare/v1/addshare', 'carshare/v1/invite', 'carshare/v1/create',
  'share/v1/addshare', 'sharedcar/v1/addshare', 'carshare/addshare',
];
const List<String> kShareRevokeCandidates = [
  // v232: nombres CONFIRMADOS en strings del DEX (canon Z10).
  'sharecar/deletesharecar',
  'sharecar/v1/cancelshare', 'sharecar/v1/delshare', 'sharecar/v1/delete',
  'sharecar/v1/remove', 'sharecar/v1/cancel',
  'carshare/v1/cancelshare', 'carshare/v1/delshare', 'carshare/cancelshare',
  'share/v1/cancelshare', 'sharedcar/v1/cancelshare',
];

/// Parametros de revocacion owner-side (v218). Puro y testeable.
Map<String, String> buildShareRevokeParams({
  required String vin,
  required String userId,
  required String shareUserId,
}) =>
    {'carcode': vin, 'shareuserid': shareUserId, 'userid': userId}; // v235d: case real del bean DeleteShareCarBean

DateTime? _epochMsToLocal(dynamic v) {
  final ms = _toIntSafe(v);
  if (ms <= 0) return null;
  return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toLocal();
}

String? _pickReleaseNotes(dynamic logJsonMultiLang, String language) {
  final list = (logJsonMultiLang as List?) ?? const [];
  Map<String, dynamic>? first, match;
  for (final e in list) {
    final em = Map<String, dynamic>.from(e as Map);
    if (first == null) first = em;
    final lang = (em['language'] as String? ?? '').toLowerCase();
    if (language.isNotEmpty && lang.startsWith(language.toLowerCase())) {
      match = em;
      break;
    }
  }
  final sel = match ?? first;
  if (sel == null) return null;
  final sb = StringBuffer();
  for (final d in (sel['data'] as List? ?? const [])) {
    final dm = Map<String, dynamic>.from(d as Map);
    final t = (dm['title'] as String? ?? '').trim();
    final c = (dm['content'] as String? ?? '').trim();
    if (t.isNotEmpty) sb.writeln('## $t');
    if (c.isNotEmpty) sb.writeln(c);
  }
  final s = sb.toString().trim();
  return s.isEmpty ? null : s;
}

/// Parser puro y testeable de hotspot/fetch (v216). [language] elige las
/// notas de version en ese idioma, con fallback al primero disponible.
SoftwareInfo parseSoftwareInfo(Map<String, dynamic> m,
    {String language = 'es'}) {
  final cur = Map<String, dynamic>.from(m['currentVersion'] as Map? ?? const {});
  final newV = m['newVersion'] == null
      ? null
      : Map<String, dynamic>.from(m['newVersion'] as Map);
  final pkgs = <SoftwarePackage>[
    if (newV != null)
      for (final p in (newV['updateItemList'] as List? ?? const []))
        SoftwarePackage.fromMap(Map<String, dynamic>.from(p as Map)),
  ];
  return SoftwareInfo(
    currentVersion: (cur['generalVersion'] as String? ?? '').trim(),
    currentInstalledAt: _epochMsToLocal(cur['time']),
    updateAvailable: newV != null,
    newVersion: (newV?['generalVersion'] as String? ?? '').trim(),
    releaseNotes: _pickReleaseNotes(
        newV?['logJsonMultiLang'] ?? cur['logJsonMultiLang'], language),
    packageCount: pkgs.length,
    totalBytes: pkgs.fold(0, (a, p) => a + p.fileSize),
    packages: pkgs,
  );
}

class LeapmotorApiException implements Exception {
  final int statusCode;
  final String message;
  LeapmotorApiException(this.statusCode, this.message);
  @override
  String toString() => 'API Error $statusCode: $message';
}

/// True si el error es de sesion/token y merece un refresco + reintento.
///
/// El servidor NO siempre escribe 'token' en el mensaje: el codigo 17 es su
/// "sesion invalida / token caducado" generico (visto en produccion
/// 18/09/2026: el mensaje no contenia 'token', con lo que withTokenRetry
/// nunca disparaba el refresco y el usuario tenia que cerrar y abrir la app
/// a mano). A partir de ese reporte el codigo 17 se trata siempre como
/// error de token.
bool esErrorDeToken(LeapmotorApiException e) =>
    e.statusCode == 17 || e.message.toLowerCase().contains('token');

/// True si ante este fallo hay que BORRAR la sesion guardada.
///
/// Regla (v172): solo se borra cuando el servidor confirma que la sesion
/// esta muerta (error de token tras el reintento con refresh). Un corte de
/// red, un timeout o un 500 en el arranque NO borran nada: la sesion sigue
/// siendo valida y el proximo arranque entra solo. Antes de la v172,
/// cualquier excepcion en el auto-login borraba la sesion entera y el
/// usuario tenia que meter usuario+contrasena+PIN cada pocas horas
/// (reporte real 21/09/2026).
bool debeBorrarSesion(Object error) =>
    error is LeapmotorApiException && esErrorDeToken(error);

/// Decide si el fallo de autologin purga la sesion, con umbral de fallos
/// consecutivos de token (v213).
///
/// El 17 "Token generation error" NO siempre significa sesion muerta: la
/// madrugada del 14->15/10/2026 el servidor devolvio ese error durante ~7 h
/// seguidas (todas las tareas de background fallaron) y al arrancar la app
/// el autologin borro una sesion que era VALIDA: el re-login manual funciono
/// a la primera. Con [umbral] fallos consecutivos se da margen a que el
/// servidor se recupere; el contador lo lleva el llamador y se resetea a 0
/// en cada autologin con exito. Los errores que no son de token nunca purgan.
bool debeBorrarSesionContado(Object error, int fallosConsecutivos,
        {int umbral = 5}) =>
    debeBorrarSesion(error) && fallosConsecutivos >= umbral;

const String kCmdLock = '110';
const String kCmdTrunk = '130';
const String kCmdFindCar = '120';
const String kCmdBatteryPreheat = '160';
const String kCmdSentryMode = '220';
const String kCmdSteeringWheelHeat = '320';
const String kCmdSeatHeat = '301';
const String kCmdSeatVentilation = '370';
const String kCmdClimate = '170';

/// Payload del AC off (v214). Antes se enviaba operate='close': en el T03 el
/// coche lo ignoraba (la nube responde code=0 igual) y en el B10 solo
/// cambiaba el HVAC a AUTO en vez de apagarlo. La API espera operate='off'.
/// Referencia: markoceri/leapmotor-api (fix "send operate=off for AC off
/// commands", oct 2026).
const String kAcOffPayload =
    '{"circle":"out","mode":"wind","operate":"off","position":"all","temperature":"26","windlevel":"3","wshld":"0"}';

/// AC off para la familia C10 (B10/B11/B05/C10/C11/B03): cuerpo DESNUDO.
/// La documentacion de la API (markoceri) indica que el B10/C10 ignoran el
/// cuerpo completo; solo aceptan {"operate":"off"}.
const String kAcOffPayloadBare = '{"operate":"off"}';

/// Modelos que usan el AC off desnudo (familia de endpoint C10).
const Set<String> kBareAcOffCarTypes = {'b10', 'b11', 'b05', 'c10', 'c11', 'b03'};

const String kCmdChargePlan = '190';
const String kCmdUnlockCharger = '192';
const String kCmdSunshade = '240';
const String kCmdWindows = '230';
// cmdId 430 = BLE_KEY_RESTART: reinicia el modulo de llave Bluetooth del
// coche. Documentado en markoceri/leapmotor-api y confirmado en el B10 real
// Util cuando la llave BT de la app oficial deja de responder.
const String kCmdBleKeyRestart = '430';
// cmdId 440 = REARVIEW_MIRROR_HEAT (calefaccion de retrovisores).
const String kCmdMirrorHeat = '440';

/// Datos de sesión exportables para persistir el login (evita re-login completo).
class SessionData {
  final String userId, token, refreshToken, deviceId;
  final String signIkm, signSalt, signInfo;
  final String accountId, uid, base64Cert;

  SessionData({
    required this.userId, required this.token, required this.refreshToken, required this.deviceId,
    required this.signIkm, required this.signSalt, required this.signInfo,
    required this.accountId, required this.uid, required this.base64Cert,
  });

  Map<String, String> toMap() => {
        'userId': userId, 'token': token, 'refreshToken': refreshToken, 'deviceId': deviceId,
        'signIkm': signIkm, 'signSalt': signSalt, 'signInfo': signInfo,
        'accountId': accountId, 'uid': uid, 'base64Cert': base64Cert,
      };

  factory SessionData.fromMap(Map<String, String> m) => SessionData(
        userId: m['userId']!, token: m['token']!, refreshToken: m['refreshToken']!, deviceId: m['deviceId']!,
        signIkm: m['signIkm']!, signSalt: m['signSalt']!, signInfo: m['signInfo']!,
        accountId: m['accountId']!, uid: m['uid']!, base64Cert: m['base64Cert']!,
      );
}


/// Recorte seguro para diagnosticos: nunca lanza aunque el texto sea corto.
/// (El substring(0,120) anterior lanzaba RangeError con errores cortos y el
/// catch exterior lo tragaba: el diag salia sin la causa, beta.43.)
String bleDiagCorta(String texto, [int max = 160]) =>
    texto.length <= max ? texto : texto.substring(0, max);

/// Firma del login v2: SHA-256 plano en MAYUSCULAS sobre los valores
/// ordenados por clave (8 campos base + body). Receta mate/canon Z205.
String v2LoginSign(Map<String, String> campos) {
  final claves = campos.keys.toList()..sort();
  final msg = claves.map((k) => campos[k]!).join();
  return crypto.sha256.convert(utf8.encode(msg)).toString().toUpperCase();
}

/// Host del login v2 EU (canon Z205/Z207): global-master .de.
/// El .com rechaza cuentas internacionales (302010102) y appgateway.de
/// es para recursos autenticados, no para este login.
const String kV2LoginHost = 'https://app-gw-global-master.leapmotor-international.de';
/// Beta.54: v2login SOLO al host internacional .de. El fallback al
/// .com (beta.44-53) rechazaba la cuenta EU con 302010102 y, como
/// solo se guardaba el ultimo error, ocultaba el fallo real del .de.
const List<String> kV2LoginHosts = [kV2LoginHost];

/// 302010102 = cuenta no existe EN ESA REGION/host, no credenciales
/// malas: en beta.53 salio del .com tras fallar el .de en silencio.
String bleV2LoginHelp(Object? code) {
  if (code.toString() == '302010102') {
    return ' | code=302010102: host/region equivocados para esta cuenta '
        '(no es fallo de credenciales); el v2login EU va a '
        'app-gw-global-master.leapmotor-international.de';
  }
  if (code.toString() == '302010108') {
    // Beta.55: auditoria beta.45->54, la peticion v2login es identica
    // salvo host .de unico y deviceId android_ (no-op si el formato de
    // sesion es otro). Este codigo es credencial rechazada por el
    // servidor: verificar con el ojo en el dialogo y en la app oficial.
    return ' | code=302010108: el servidor rechaza email/contrasena. '
        'Verifica la contrasena con el ojo del dialogo y que entra en '
        'la app oficial; NO reintentes en bucle (riesgo de bloqueo), '
        'un solo intento por pulsacion.';
  }
  return '';
}

/// Email enmascarado para confirmacion visual sin exponerlo entero.
String bleEmailEnmascarado(String email) {
  final t = email.trim();
  final at = t.indexOf('@');
  if (at <= 0) return t.isEmpty ? '(vacio)' : t[0] + '***';
  final local = t.substring(0, at);
  final dom = t.substring(at + 1);
  final l = local.length <= 2 ? local[0] + '*' : local[0] + '***' + local[local.length - 1];
  return l + '@' + dom;
}

/// Ruta oficial EU del certificado BLE (canon Z19/Z23/Z35, captura de la
/// app oficial): host GLOBAL + servicePath /app/app-global-service +
/// /v3/api/dk/combine/syncBluetoothKeys, body unico {vin}. La ruta
/// carownerservice/.../bluetoothkey/combine/... es la de las referencias
/// CN (LeapControl/leapauto, sesion vieja + form legacy): en EU responde
/// http=200 code=-1 «Error occurred» (prueba owner beta.45).
const String kBleSyncDkUrl =
    'https://app-gw-global-master.leapmotor-international.de/app/app-global-service/v3/api/dk/combine/syncBluetoothKeys';
const String kBleSyncLegacyUrl =
    'https://appgateway.leapmotor-international.de/carownerservice/v3/api/bluetoothkey/combine/syncBluetoothKeys';

/// signStr legacy (canon Z201 / LeapControl oldSignedParams):
/// md5 hex de los valores concatenados en orden de clave, recorte [8..24].
String bleLegacySignStr(Map<String, String> campos) {
  final claves = campos.keys.toList()..sort();
  final msg = claves.map((k) => campos[k]!).join();
  return crypto.md5.convert(utf8.encode(msg)).toString().substring(8, 24);
}

/// Nonce legacy exacto LeapControl Crypto.randomNonce:
/// 10000 + random*10_000_000 (5-8 cifras). Beta.48 usaba 5 cifras fijas.
String bleLegacyNonce([Random? rnd]) =>
    (10000 + (rnd ?? Random()).nextInt(10000000)).toString();

/// Form legacy oldSignedParams (LeapControl): timespan ms, nonce,
/// deviceID de la sesion vieja, vin; el token firma pero no viaja.
Map<String, String> bleLegacyForm({
  required String vin,
  required String deviceID,
  required String token,
  required String timespan,
  required String nonce,
}) {
  final form = <String, String>{
    'timespan': timespan,
    'nonce': nonce,
    'deviceID': deviceID,
    'vin': vin,
  };
  form['signStr'] = bleLegacySignStr({...form, 'token': token});
  return form;
}

/// URL legacy en el appCenter de la cuenta (LeapControl: la oficial usa
/// el dominio appCenter asignado por cuenta + firma vieja; el gateway
/// publico es el fallback). Solo https y host leapmotor.
/// Host Leapmotor de infraestructura (appCenter/gateway/global).
/// Unico alcance de la excepcion TLS del appCenter (beta.51).
bool bleHostLeapmotor(String host) =>
    host.endsWith('.leapmotor-international.de') ||
    host.endsWith('.leapmotor.com') ||
    host.endsWith('.leapmotor.cn');

String? bleAppCenterSyncUrl(String? appCenter) {
  if (appCenter == null || appCenter.isEmpty) return null;
  final uri = Uri.tryParse(appCenter);
  if (uri == null || uri.scheme != 'https') return null;
  final host = uri.host;
  if (!bleHostLeapmotor(host)) return null;
  return 'https://$host/carownerservice/v3/api/bluetoothkey/combine/syncBluetoothKeys';
}

/// Texto de ayuda del sync BLE segun los codigos reales de cada variante.
/// 302000002 (dk, msg vacio) no consta en canon ni en codigo abierto:
/// no es firma (302002002), ni token (302002003/004), que ya pasaron
/// en commonConfig; es rechazo de negocio del servicio dk para esta
/// dispositivo/sesion no registrado (la llave del owner ya esta activa en la oficial, 19-dic).
String bleSyncHelp(int codeDk, int codeLegacy) {
  final notaLegacy = codeLegacy == 39
      ? ' Legacy result=39: firma/sesion vieja rechazada (canon Z201).'
      : '';
  if (codeDk == 302000002) {
    return ' | code=302000002 en ruta dk: rechazo de negocio para este dispositivo/sesion de LMB10 (no es firma ni token: commonConfig ya paso; y no es falta de activacion si la llave ya esta activa en la app oficial). Probable deviceId no registrado como llave o falta registro dk previo: trae este error completo.' + notaLegacy;
  }
  if (codeDk == -1 && codeLegacy == -1) {
    return ' | Ambas rutas dan code=-1: activa la llave Bluetooth en la '
        'app oficial Leapmotor (Ajustes del coche > llave digital/'
        'Bluetooth) y reintenta.';
  }
  return ' | Trae este error completo para seguir el diagnostico.' + notaLegacy;
}

/// Familia token v2: 302002003 verify / 302002004 not available
/// (token caducado, TTL 7200 s medido en mate). Ante esto commonConfig
/// cae a sesion vieja y el sync dk refresca/reloguea una vez; nunca
/// bloquea las variantes legacy, que van con la sesion vieja.
bool bleEsFalloTokenV2(int code) => code == 302002003 || code == 302002004;

/// Orden de provisionamiento beta.50: legacy (sesion vieja, sin v2)
/// primero; dk solo si legacy falla; refresh/relogin una vez solo si
/// dk cae por token. Sin credenciales si legacy ya provisiono.
String bleProvisionPaso({
  required bool legacyOk,
  required bool v2Ready,
  required bool dkFalloToken,
  required bool refreshOk,
  required bool credencialesDadas,
}) {
  if (legacyOk) return 'listo-legacy';
  if (v2Ready && !dkFalloToken) return 'dk';
  if (dkFalloToken && refreshOk) return 'dk-tras-refresh';
  if (credencialesDadas) return 'dk-tras-login';
  return 'pedir-credenciales';
}

/// JWT v2 caducado segun su exp (TTL 7200 s). Sin exp legible: false,
/// manda el codigo del servidor (302002004).
bool bleJwtCaducado(String? jwt, int ahoraSeg) {
  final parts = (jwt ?? '').split('.');
  if (parts.length != 3) return false;
  try {
    var payload = parts[1].replaceAll('-', '+').replaceAll('_', '/');
    payload += '=' * ((4 - payload.length % 4) % 4);
    final map = json.decode(utf8.decode(base64.decode(payload)));
    final exp = map is Map ? map['exp'] : null;
    return exp is num && ahoraSeg >= exp.toInt();
  } catch (_) {
    return false;
  }
}

/// Codigo de negocio del envoltorio, en cualquiera de sus nombres:
/// la ruta dk/v2 usa code; la legacy XFX usa result (canon Z201:
/// result:39 = firma rechazada) y LeapControl acepta code/result/status
/// numerico o string. Beta.47 solo leia code: la legacy salia code=null
/// y su result real se perdia. result como Map es data, no codigo.
int? bleEnvelopeCode(Map<String, dynamic> env) {
  for (final k in const ['code', 'result', 'status', 'resultCode']) {
    final v = env[k];
    if (v == null) continue;
    if (v is num) return v.toInt();
    if (v is String) {
      final n = int.tryParse(v.trim());
      if (n != null) return n;
    }
  }
  return null;
}

String bleEnvelopeMsg(Map<String, dynamic> env) {
  for (final k in const ['message', 'msg', 'errorMessage', 'description']) {
    final v = env[k];
    if (v is String && v.isNotEmpty) return v;
  }
  return '';
}

/// data string -> mapa si es JSON o base64(base64url) de JSON.
/// Beta.51: legacy-gateway code=-1 con data:str(447). El material
/// completo no cabe ahi (canon Z35/Z39: ~1 KB, ecdhPublicKey PEM 871
/// chars solo) y LeapControl fromResponse descarta code!=0/200 y exige
/// data objeto: ese string no es material segun la referencia. Aun asi,
/// si decodifica a material valido completo se rescata (validado abajo);
/// si no, solo se diagnostica su estructura, nunca su valor.
Map<String, dynamic>? bleDataStringMap(String s) {
  final t = s.trim();
  Map<String, dynamic>? deJson(String x) {
    try {
      final d = json.decode(x);
      if (d is Map) return Map<String, dynamic>.from(d);
      if (d is String) return deJson(d);
    } catch (_) {}
    return null;
  }
  final directo = deJson(t);
  if (directo != null) return directo;
  if (t.length < 8 || !RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(t)) return null;
  try {
    var b = t.replaceAll('-', '+').replaceAll('_', '/');
    b += '=' * ((4 - b.length % 4) % 4);
    return deJson(utf8.decode(base64.decode(b)));
  } catch (_) {
    return null;
  }
}

/// Material de llave valido completo (criterio LeapControl
/// BleKeyCertificate: passwordCard >=80 ASCII, resto no vacio).
bool bleMaterialValido(Map<String, dynamic> data) {
  final nodo = data['bluetoothKey'] ?? data['bluetooth_key'];
  final bk = nodo is Map ? Map<String, dynamic>.from(nodo) : data;
  String campo(String a, String b) => (bk[a] ?? bk[b] ?? '').toString();
  final pc = campo('passwordCard', 'password_card');
  return campo('ecdhPublicKey', 'ecdh_public_key').isNotEmpty &&
      pc.length >= 80 &&
      pc.codeUnits.every((c) => c <= 127) &&
      campo('plainText', 'plain_text').isNotEmpty &&
      campo('signResult', 'sign_result').isNotEmpty;
}

/// Estructura de un data string sin valores: JSON/base64/hex/JWT,
/// longitud decodificada, % imprimible y presencia de palabras clave
/// del material (solo si/no). Para decidir que es sin exponerlo.
String bleDataStringDiag(String s) {
  final t = s.trim();
  final mapa = bleDataStringMap(t);
  final esB64 = t.length >= 8 &&
      RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(t) &&
      t.length % 4 != 1;
  var declen = -1;
  // printable sobre el propio string si no decodifica (beta.52: -1%).
  var imprimible = t.isEmpty
      ? 0
      : (100 * t.codeUnits.where((c) => c == 10 || c == 13 || (c >= 32 && c < 127)).length / t.length).round();
  if (esB64) {
    try {
      var b = t.replaceAll('-', '+').replaceAll('_', '/');
      b += '=' * ((4 - b.length % 4) % 4);
      final bytes = base64.decode(b);
      declen = bytes.length;
      if (bytes.isNotEmpty) {
        imprimible = (100 *
                bytes.where((c) => c == 10 || c == 13 || (c >= 32 && c < 127)).length /
                bytes.length)
            .round();
      }
    } catch (_) {}
  }
  final kw = [
    for (final k in const ['bluetoothKey', 'ecdhPublicKey', 'passwordCard', 'plainText', 'signResult'])
      if (t.contains(k)) k
  ];
  return 'dataStr len=${t.length} json=${mapa != null ? 'si' : 'no'}'
      '${mapa != null ? ' claves=${mapa.keys.join('/')}' : ''}'
      ' b64=${esB64 ? 'si' : 'no'} declen=$declen printable=$imprimible%'
      ' hex=${RegExp(r'^[0-9a-fA-F]+$').hasMatch(t) ? 'si' : 'no'}'
      ' jwtSegs=${t.split('.').length}' + bleJwtClaimNames(t) +
      ' kw=${kw.isEmpty ? 'ninguna' : kw.join('/')}';
}

/// Formato deviceId de la app oficial EU (canon Z23/Z35:
/// PhoneUtils.getPhoneID() = android_<32 hex>). La captura code:0
/// de syncBluetoothKeys fue con ese formato y sesion oficial completa;
/// LMB10 mandaba hex32 pelado derivado de la sesion vieja. En CN
/// LeapControl usa UUID hex sin prefijo, pero la ruta dk es EU.
String bleDeviceIdOficial(String id) {
  final t = id.trim();
  if (t.isEmpty) return t;
  // Beta.56: el formato otro de la sesion del owner es
  // deviceId:<32hex> (prefijo literal de 9 chars + hex32, visto en
  // pantalla). Beta.53 solo envolvia hex32 pelado, asi que con ese
  // formato era no-op y la hipotesis android_ nunca se probo.
  // Derivacion estable: mismo hex de la sesion, solo cambia el
  // envoltorio a android_<hex> en minusculas. No se crea un
  // dispositivo nuevo ni cambia el deviceId de la sesion vieja
  // fuera del provisionamiento BLE/v2login.
  var resto = t;
  if (resto.toLowerCase().startsWith('deviceid:')) {
    resto = resto.substring('deviceId:'.length).trim();
  }
  if (resto.toLowerCase().startsWith('android_')) {
    final hex = resto.substring('android_'.length);
    if (RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(hex)) {
      return 'android_' + hex.toLowerCase();
    }
    resto = hex;
  }
  if (RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(resto)) {
    return 'android_' + resto.toLowerCase();
  }
  // Sin hex32 aprovechable: receta determinista declarada, sha256
  // del identificador de sesion truncado a 32 hex. Estable entre
  // arranques mientras la sesion conserve su deviceId.
  return 'android_' +
      crypto.sha256.convert(utf8.encode(t)).toString().substring(0, 32);
}

/// Solo el formato/origen, nunca el valor, para el diagnostico.
String bleDeviceIdFormato(String id) {
  final t = id.trim();
  if (t.startsWith('android_')) return 'android_';
  if (RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(t)) return 'hex32';
  if (RegExp(r'^[dD]evice[iI]d:[0-9a-fA-F]{32}$').hasMatch(t)) {
    return 'deviceId:hex32';
  }
  return 'otro';
}

/// Nombres de claims de un JWT (header+payload), sin valores:
/// el data de legacy-gateway es un JWT de traza de 446 chars
/// (beta.52) y sus claim names dicen que es sin exponerlo.
String bleJwtClaimNames(String t) {
  final seg = t.trim().split('.');
  if (seg.length != 3) return '';
  final names = <String>[];
  for (final i in [0, 1]) {
    try {
      var b = seg[i].replaceAll('-', '+').replaceAll('_', '/');
      b += '=' * ((4 - b.length % 4) % 4);
      final d = json.decode(utf8.decode(base64.decode(b)));
      if (d is Map) names.addAll(d.keys.map((k) => k.toString()));
    } catch (_) {}
  }
  return names.isEmpty ? '' : ' jwtClaims=' + names.join('/');
}

/// appCenter == gateway publico (prueba owner beta.51: getCarRoute
/// devuelve appgateway...de): la variante appcenter con TLS plano sin
/// certificado siempre cierra (Connection closed) y la gateway ya
/// cubre ese host con headers combinados + cert v2. Saltarla.
bool bleAppCenterEsGateway(String? urlCenter) =>
    urlCenter != null &&
    Uri.tryParse(urlCenter)?.host == Uri.parse(kBleSyncLegacyUrl).host;

/// Datos utiles del envoltorio: data/result (objeto, JSON-string o
/// base64 de JSON), o la raiz si ya trae bluetoothKey/config/material.
Map<String, dynamic>? bleEnvelopeData(Map<String, dynamic> env) {
  Map<String, dynamic>? asMap(dynamic v) {
    if (v is Map) return Map<String, dynamic>.from(v);
    if (v is String) return bleDataStringMap(v);
    return null;
  }
  final data = asMap(env['data']) ?? asMap(env['result']);
  if (data != null) return data;
  if (env['bluetoothKey'] is Map ||
      env.containsKey('ecdhPublicKey') ||
      env.containsKey('config')) {
    return env;
  }
  return null;
}

String _bleTipo(dynamic v) {
  if (v == null) return 'null';
  if (v is String) return 'str(${v.length})';
  if (v is num) return 'num';
  if (v is bool) return 'bool';
  if (v is List) return 'list(${v.length})';
  if (v is Map) return 'map(${v.keys.join('/')})';
  return v.runtimeType.toString();
}

/// Diagnostico estructural seguro de una respuesta: content-type,
/// longitud y claves/tipos/longitudes. Nunca valores: el material de
/// llave, tokens y certificados no salen en pantalla ni en logs.
String bleBodyDiag(String body, String? contentType) {
  final ct = (contentType ?? 'sin-ct').split(';').first.trim();
  String forma;
  try {
    final d = json.decode(body);
    forma = d is Map
        ? 'claves=' +
            d.entries.map((e) => '${e.key}:${_bleTipo(e.value)}').join(',')
        : 'json-${d.runtimeType}';
  } catch (_) {
    forma = body.trimLeft().startsWith('<') ? 'HTML' : 'texto';
  }
  var extra = '';
  try {
    final d = json.decode(body);
    if (d is Map && d['data'] is String) {
      extra = ' ' + bleDataStringDiag(d['data'] as String);
    }
  } catch (_) {}
  return bleDiagCorta('ct=$ct len=${body.length} $forma$extra', 320);
}

class LeapmotorApiClient {
  final IOClient staticClient;
  IOClient? _accountClient;

  /// Callbacks anti-carrera del refreshToken (v174).
  ///
  /// La app tiene varios actores con la misma sesion (primer plano cada 90 s,
  /// WorkManager cada 15 min, widget). Cuando el token caduca, DOS pueden
  /// refrescar a la vez: el servidor ROTA el refreshToken en cada refresh, y
  /// el segundo en llegar recibe un 17 'Token generation error' por usar un
  /// refreshToken ya quemado (reporte real 22/09/2026).
  ///
  /// [onSesionRefrescada]: se llama tras CADA refresh con exito para
  /// persistir la sesion al instante (con el refreshToken nuevo).
  /// [onRecargarSesion]: si el refresh falla con error de token, se pide la
  /// sesion guardada (el otro proceso ya la roto) y se reintenta con ella.
  Future<void> Function(SessionData sesion)? onSesionRefrescada;
  Future<SessionData?> Function()? onRecargarSesion;

  String? userId;
  String? token;
  String? refreshToken;
  String deviceId = _generateDeviceId();
  Uint8List? _signKey;
  bool _remoteCertSynced = false;
  List<Vehicle> _vehicles = [];

  // Guardados tras login/restore para poder exportar la sesión
  String? _signIkmStr, _signSaltStr, _signInfoStr, _accountId, _uid, _base64Cert, _v2r2, _v2r3, _v2AccessToken, _v2Uid, _v2AccountId, _v2CertAccountId, _v2Base64Cert, _v2RefreshToken;
  // Beta.56: true si el ultimo v2login bueno ya envio deviceId
  // android_ (aunque el JWT devuelto traiga otro formato). Sin
  // esto, exigir android_ en el JWT dejaba ready=false para
  // siempre y nunca se llegaba a probar la dk tras el relogin.
  bool _v2LoginAndroid = false;
  IOClient? _v2Client;
  String _bleDiag = '';

  LeapmotorApiClient(this.staticClient);

  /// Cliente de demostracion. NO crea cliente HTTP ni necesita certificado:
  /// en una instalacion limpia createStaticClient() se queda colgado, que es
  /// justo lo que le pasaria al revisor de Google Play.
  LeapmotorApiClient.demo() : staticClient = IOClient() {
    modoDemo = true;
  }

  Map<String, String> _baseHeaders(String nonce, String timestamp, String sign) => {
        'acceptLanguage': kLanguage, 'channel': kChannel, 'deviceType': kDeviceType, 'source': kSource,
        'version': kAppVersion, 'nonce': nonce, 'deviceId': deviceId, 'timestamp': timestamp, 'sign': sign,
        'X-P12_ENC_ALG': kP12EncAlg, 'Content-Type': 'application/x-www-form-urlencoded',
      };

  String _nonce() => (Random().nextInt(9900000) + 100000).toString();
  String _ts() => DateTime.now().millisecondsSinceEpoch.toString();
  Map<String, String> _authHeaders() => {'userId': userId!, 'token': token!};

  Future<void> login(String email, String password) async {
    final nonce = _nonce();
    final timestamp = _ts();
    final signInput = [
      kLanguage, kDeviceType, deviceId, '1', email, '0', '1', nonce, password, kPolicyId, kSource, timestamp, kAppVersion,
    ].join('');
    final sign = crypto.sha256.convert(utf8.encode(signInput)).toString();
    final headers = _baseHeaders(nonce, timestamp, sign);
    final body = 'isRecoverAcct=0&password=${Uri.encodeComponent(password)}&policyId=$kPolicyId'
        '&loginMethod=1&email=${Uri.encodeComponent(email)}';

    final response =
        await staticClient.post(Uri.parse('$kBaseUrl/carownerservice/oversea/acct/v1/login'), headers: headers, body: body);
    final data = _parseBody(response.statusCode, response.body, 'login');
    final loginData = data['data'] as Map<String, dynamic>?;
    if (loginData == null) throw LeapmotorApiException(0, 'Missing login data');

    userId = loginData['id']?.toString();
    token = loginData['token']?.toString();
    refreshToken = loginData['refreshToken']?.toString() ?? '';
    _signIkmStr = loginData['signIkm']?.toString() ?? '';
    _signSaltStr = loginData['signSalt']?.toString() ?? '';
    _signInfoStr = loginData['signInfo']?.toString() ?? '';
    // Sin v2login aqui: la captura r2/r3 es bajo demanda desde la pantalla
    // BLE (canon Z205); hacerlo en cada login arriesga throttle/112.
    final sp = loginData['signParam'];
    if (sp is Map) {
      _v2r2 = sp['r2']?.toString() ?? _v2r2;
      _v2r3 = sp['r3']?.toString() ?? _v2r3;
    }
    _bleDiag = _bleDiag + ' || keys=[' + loginData.keys.join(",") + '] sp=' + (sp is Map ? 'OK' : 'MISSING') + ' tokSegs=' + (token ?? '').split('.').length.toString();
    _accountId = loginData['id']?.toString() ?? '';
    _uid = loginData['uid']?.toString() ?? '';
    _base64Cert = loginData['base64Cert']?.toString() ?? '';

    _signKey = hkdfSha256(
      Uint8List.fromList(utf8.encode(_signIkmStr!)),
      Uint8List.fromList(utf8.encode(_signSaltStr!)),
      Uint8List.fromList(utf8.encode(_signInfoStr!)),
      32,
    );
    deviceId = deriveSessionDeviceId(token, deviceId);
    _remoteCertSynced = false;
    await _loadAccountCertFromBase64(_base64Cert!, _accountId!, _uid!);
  }

  /// Restaura una sesión guardada sin volver a hacer login completo.
  Future<void> restoreSession(SessionData session) async {
    userId = session.userId;
    token = session.token;
    refreshToken = session.refreshToken;
    deviceId = session.deviceId;
    _signIkmStr = session.signIkm;
    _signSaltStr = session.signSalt;
    _signInfoStr = session.signInfo;
    _accountId = session.accountId;
    _uid = session.uid;
    _base64Cert = session.base64Cert;
    _signKey = hkdfSha256(
      Uint8List.fromList(utf8.encode(session.signIkm)),
      Uint8List.fromList(utf8.encode(session.signSalt)),
      Uint8List.fromList(utf8.encode(session.signInfo)),
      32,
    );
    _remoteCertSynced = false;
    await _loadAccountCertFromBase64(session.base64Cert, session.accountId, session.uid);
  }

  SessionData exportSession() {
    if (userId == null || token == null || _signIkmStr == null || _base64Cert == null) {
      throw StateError('No hay sesión activa para exportar.');
    }
    return SessionData(
      userId: userId!, token: token!, refreshToken: refreshToken ?? '', deviceId: deviceId,
      signIkm: _signIkmStr!, signSalt: _signSaltStr!, signInfo: _signInfoStr!,
      accountId: _accountId!, uid: _uid!, base64Cert: _base64Cert!,
    );
  }

  /// Refresca el token de acceso usando el refreshToken (evita pedir usuario/contraseña de nuevo).
  Future<void> tokenRefresh() async {
    if (refreshToken == null || refreshToken!.isEmpty) {
      throw LeapmotorApiException(0, 'No hay refreshToken disponible.');
    }
    final headers = _signedHeaders(bodyParams: {'refreshToken': refreshToken!})..addAll(_authHeaders());
    final data = 'refreshToken=${Uri.encodeComponent(refreshToken!)}';
    final response = await _accountClient!.post(
      Uri.parse('$kBaseUrl/carownerservice/oversea/acct/v1/token/refresh'),
      headers: headers,
      body: data,
    );
    final result = _parseBody(response.statusCode, response.body, 'token refresh');
    final refreshData = result['data'] as Map<String, dynamic>? ?? {};
    token = refreshData['token']?.toString();
    refreshToken = refreshData['refreshToken']?.toString() ?? '';
  }

  /// Intenta usar la sesión tal cual; si el token ha expirado, refresca y reintenta una vez.
  Future<T> withTokenRetry<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on LeapmotorApiException catch (e) {
      if (!esErrorDeToken(e)) rethrow;
      try {
        await tokenRefresh();
        // El refresh ROTA el refreshToken: se persiste al instante para que
        // ningun otro actor de la app use el viejo y se coma un 17.
        final cb = onSesionRefrescada;
        if (cb != null) {
          try {
            await cb(exportSession());
          } catch (_) {}
        }
      } on LeapmotorApiException catch (refreshError) {
        // Carrera: otro proceso ya refresco y roto el refreshToken; el
        // nuestro esta quemado. Se recarga la sesion guardada (si cambio) y
        // se reintenta la accion con ella una vez.
        final rl = onRecargarSesion;
        if (rl != null) {
          try {
            final s = await rl();
            if (s != null &&
                s.refreshToken.isNotEmpty &&
                s.refreshToken != refreshToken) {
              await restoreSession(s);
              return await action();
            }
          } catch (_) {}
        }
        throw refreshError;
      }
      return await action();
    }
  }

  Future<void> _loadAccountCertFromBase64(String base64Cert, String accountId, String uid) async {
    if (base64Cert.isEmpty) throw LeapmotorApiException(0, 'No base64Cert available');
    final p12Bytes = base64.decode(base64Cert);
    final password = deriveAccountP12Password(accountId, uid);
    final securityContext = SecurityContext(withTrustedRoots: true);
    securityContext.useCertificateChainBytes(p12Bytes, password: password);
    securityContext.usePrivateKeyBytes(p12Bytes, password: password);
    final httpClient = HttpClient(context: securityContext);
    httpClient.badCertificateCallback = (_, __, ___) => true;
    _accountClient = IOClient(httpClient);
  }

  Map<String, dynamic> _parseBody(int statusCode, String body, String label) {
    late Map<String, dynamic> data;
    try {
      data = json.decode(body) as Map<String, dynamic>;
    } catch (_) {
      throw LeapmotorApiException(statusCode, '$label returned non-JSON: ${body.substring(0, body.length < 200 ? body.length : 200)}');
    }
    if (statusCode != 200 || data['code'] != 0) {
      // v3.60.206: si el servidor devuelve un error SIN 'code' (otros
      // modelos como el T03/B03X responden con un sobre distinto), incluir
      // el cuerpo crudo en el mensaje: el carlog mostrara exactamente que
      // devuelve ese modelo y se podra mapear sin ir a ciegas.
      final code = data['code'] as int?;
      if (code == null) {
        final corte =
            body.substring(0, body.length < 300 ? body.length : 300);
        throw LeapmotorApiException(-1, '$label sin code: $corte');
      }
      throw LeapmotorApiException(code, data['message']?.toString() ?? '$label failed');
    }
    return data;
  }

  Map<String, String> _signedHeaders({String? vin, Map<String, String>? bodyParams, bool useHmac = true}) {
    final nonce = _nonce();
    final timestamp = _ts();
    final signFields = <String, String>{
      'acceptLanguage': kLanguage, 'channel': kChannel, 'deviceId': deviceId, 'deviceType': kDeviceType,
      'nonce': nonce, 'source': kSource, 'timestamp': timestamp, 'version': kAppVersion,
      if (vin != null) 'vin': vin,
      ...?bodyParams,
    };
    final sortedKeys = signFields.keys.toList()..sort();
    final signInput = sortedKeys.map((k) => signFields[k]!).join('');
    // v233: getAbroadRequestMap(map, false) usa sha256-UPPER (sin HMAC) para
    // endpoints como el find-email; el resto mantiene el HMAC con _signKey.
    final sign = useHmac
        ? crypto.Hmac(crypto.sha256, _signKey!).convert(utf8.encode(signInput)).toString()
        : crypto.sha256.convert(utf8.encode(signInput)).toString().toUpperCase();
    return _baseHeaders(nonce, timestamp, sign);
  }

  Future<List<Vehicle>> getVehicleList() => withTokenRetry(() async {
        if (_accountClient == null) throw Exception('Not logged in');
        final headers = _signedHeaders()..addAll(_authHeaders());
        final response = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/list'),
          headers: headers,
          body: '',
        );
        final data = _parseBody(response.statusCode, response.body, 'vehicle list');
        final listData = data['data'] as Map<String, dynamic>? ?? {};
        final vehicles = <Vehicle>[];
        for (final bucket in ['bindcars', 'sharedcars']) {
          for (final item in (listData[bucket] as List<dynamic>? ?? [])) {
            vehicles.add(Vehicle.fromDict(item as Map<String, dynamic>));
          }
        }
        _vehicles = vehicles;
        return vehicles;
      });

  /// v245: inyecta un vehiculo virtual (cuenta solo-compartida) para que
  /// _findVehicle no falle en el dashboard de una cuenta invitada.
  void injectVehicle(Vehicle v) {
    if (!_vehicles.any((x) => x.vin.toUpperCase() == v.vin.toUpperCase())) {
      _vehicles = [..._vehicles, v];
    }
  }

  Vehicle _findVehicle(String vin) =>
      _vehicles.firstWhere((v) => v.vin == vin, orElse: () => throw LeapmotorApiException(0, 'Vehicle not found for VIN $vin'));

  /// Modo demostracion, para que la revision de Google Play pueda ver la
  /// interfaz sin credenciales reales.
  ///
  /// Hace falta porque la app se bloquea DOS veces antes de mostrar nada: sin
  /// certificado de cliente ni siquiera intenta el login, y ese certificado es
  /// material de Leapmotor que no se puede facilitar a nadie.
  ///
  /// No persiste: al cerrar la app se pierde.
  bool modoDemo = false;

  static Map<String, dynamic> get datosDemo => {
        'soc': 72,
        'preciseSoc': 72.4,
        'totalMileage': 12480,
        'liveRemainingRange': 308,
        'maxRange': 308,
        'expectedMileage': 295,
        'batteryVoltage': 396.5,
        'batteryCurrent': 0.0,
        'minBatteryTemp': 24,
        'chargeState': 0,
        'chargeCompleted': 0,
        'acInputSlowCharge': 0,
        'dcInputFastCharge': 0,
        'driverDoorLockStatus': 1,
        'lbcmDriverDoorStatus': 0,
        'rbcmDriverDoorStatus': 0,
        'lbcmLeftRearDoorStatus': 0,
        'rbcmRightRearDoorStatus': 0,
        'bbcmBackDoorStatus': 0,
        'acSwitch': 0,
        'acSetting': 22.0,
        'interiorTemp': 25.0,
        'speed': 0.0,
        'gearStatus': 1,
        'vehicleState': 0,
        'leftFrontTirePressure': 240,
        'rightFrontTirePressure': 241,
        'leftRearTirePressure': 238,
        'rightRearTirePressure': 239,
        'leftFrontTirePressureState': 0,
        'rightFrontTirePressureState': 0,
        'leftRearTirePressureState': 0,
        'rightRearTirePressureState': 0,
        'sentryMode': 0,
      };


  // ---- Firma v2 estilo V1.16.4 (receta EXACTA de leapmotor-mate) ----
  /// Login v2 para capturar signParam.r2/r3 + accessToken (canon Z205/Z207).
  /// Host global-master .de y mTLS con cert de APP (staticClient), NO el
  /// cliente de cuenta ni appgateway: beta.43 usaba ambos mal y el error
  /// real se perdia en un substring(0,120) sobre textos cortos.
  Future<void> _fetchSignParamV2(String email, String password) async {
    final core = <String, String>{
      'source': 'leapmotor',
      'channel': '1',
      'acceptLanguage': 'en-US',
      'version': 'V1.16.4-1',
      'deviceType': 'android',
      'nonce': (10000 + DateTime.now().microsecondsSinceEpoch % 40000).toString() + '.0',
      'timestamp': DateTime.now().millisecondsSinceEpoch.toString(),
      // Beta.53: formato oficial android_<hex> (canon Z23/Z35), no el
      // hex32 pelado de la sesion vieja: la dk solo dio code:0 con
      // sesion oficial completa y ese phoneID.
      'deviceId': bleDeviceIdOficial(deviceId),
    };
    final body = {'identifier': email, 'identifierType': '2', 'security': password};
    final headers = <String, String>{
      ...core,
      'sign': v2LoginSign({...core, ...body}),
      'carvin': '',
      'cartype': '',
      'Content-Type': 'application/json',
      'x-region': 'EU',
      'x-api-signature-version': '2.0',
      'X-P12_ENC_ALG': '1',
    };
    final intentos = <String>[];
    for (final host in kV2LoginHosts) {
      try {
        final resp = await staticClient.post(
          Uri.parse(host + '/base/base-user/account/v1/login'),
          headers: headers,
          body: jsonEncode(body),
        ).timeout(const Duration(seconds: 25));
        Object? env;
        try { env = jsonDecode(resp.body); } catch (_) { env = null; }
        final data = env is Map ? env['data'] : null;
        if (data is Map && data['signParam'] is Map) {
          final sp = data['signParam'] as Map;
          _v2r2 = sp['r2']?.toString() ?? _v2r2;
          _v2r3 = sp['r3']?.toString() ?? _v2r3;
          _v2AccessToken = data['accessToken']?.toString() ?? _v2AccessToken;
          _v2RefreshToken = data['refreshToken']?.toString() ?? _v2RefreshToken;
          _v2Uid = data['uid']?.toString() ?? _v2Uid;
          // mate: header userId = accountId (NO uid) y el TLS autenticado
          // presenta el cert de cuenta de ESTA sesion v2 (base64Cert).
          final desdeData = bleAccountFromLoginData(data);
          _v2AccountId = resolveBleAccountId(
                  desdeData.$1,
                  _accountId,
                  _v2AccessToken,
                  [(userId, 'sessionUser'), (_uid, 'sessionUid'), (_v2Uid, 'v2uid')])
              .$1;
          _bleAcctDiag = 'acctSrc=' + desdeData.$2 +
              ' dataKeys=[' + data.keys.join(',') + ']' +
              ' idLen=' + (data['id']?.toString().length ?? -1).toString() +
              ' acctFieldLen=' + (data['accountId']?.toString().length ?? -1).toString() +
              ' uidLen=' + (data['uid']?.toString().length ?? -1).toString();
          if (_v2AccountId!.isEmpty) _v2AccountId = null;
          // Beta.66: pareja cert atomica. Cert nuevo solo se guarda si
          // abre con alguna pareja (accountCorto, uid) candidata; si
          // no abre, se conserva la pareja anterior intacta.
          final nuevoCert = data['base64Cert']?.toString() ?? '';
          final certAcctNuevo = certAccountIdFromLoginData(data);
          if (nuevoCert.isNotEmpty) {
            final pareja = pickCertPair([
              (certAcctNuevo, _v2Uid),
              (_accountId, _uid),
              (certAcctNuevo, _uid),
              (_accountId, _v2Uid),
              (deriveJwtCertAccountId(_v2AccessToken), _v2Uid),
            ], (a, u) => certPairOpens(nuevoCert, a, u));
            if (pareja != null) {
              _v2Base64Cert = nuevoCert;
              _v2CertAccountId = pareja.$1;
              _v2Uid = pareja.$2;
              _bleAcctDiag = _bleAcctDiag + ' certPair=ok certAcctLen=' +
                  pareja.$1.length.toString();
            } else {
              _bleAcctDiag = _bleAcctDiag + ' certPair=fail certNuevoDescartado=si';
            }
          } else if (certAcctNuevo.isNotEmpty) {
            _v2CertAccountId = certAcctNuevo;
          }
          _v2Client = null;
          _v2KeyCache = null;
          _v2LoginAndroid = true;
          await _persistV2();
          _bleDiag = 'v2login OK host=' + host +
              ' r2len=' + (_v2r2?.length ?? -1).toString() +
              ' r3len=' + (_v2r3?.length ?? -1).toString() +
              ' tokSegs=' + (_v2AccessToken ?? '').split('.').length.toString();
          return;
        }
        final code = env is Map ? env['code'] : null;
        final msg = env is Map ? (env['message'] ?? env['msg'] ?? '') : '';
        intentos.add(host + ' http=' + resp.statusCode.toString() +
            ' code=' + code.toString() + ' msg=' + bleDiagCorta(msg.toString(), 100) +
            bleV2LoginHelp(code));
      } catch (e) {
        intentos.add(host + ' EXC ' + e.runtimeType.toString() + ': ' + bleDiagCorta(e.toString(), 140));
      }
    }
    // Beta.54: todos los intentos en el diag, no solo el ultimo.
    _bleDiag = _bleDiag + ' | v2login FAIL intentos=' + intentos.length.toString() +
        ' [' + intentos.join(' || ') + ']';
  }

  static const _secureV2 = FlutterSecureStorage();

  /// r2/r3/accessToken solo en almacenamiento seguro; migra y borra prefs.
  Future<void> _persistV2() async {
    try {
      if (_v2r2 != null) await _secureV2.write(key: 'ble_v2r2', value: _v2r2);
      if (_v2r3 != null) await _secureV2.write(key: 'ble_v2r3', value: _v2r3);
      if (_v2AccessToken != null) await _secureV2.write(key: 'ble_v2token', value: _v2AccessToken);
      if (_v2Uid != null) await _secureV2.write(key: 'ble_v2uid', value: _v2Uid);
      if ((_v2AccountId?.isNotEmpty ?? false)) await _secureV2.write(key: 'ble_v2acct', value: _v2AccountId);
      if (_v2Base64Cert != null) await _secureV2.write(key: 'ble_v2cert', value: _v2Base64Cert);
      if ((_v2CertAccountId?.isNotEmpty ?? false)) await _secureV2.write(key: 'ble_v2certacct', value: _v2CertAccountId);
      if (_v2RefreshToken != null) await _secureV2.write(key: 'ble_v2refresh', value: _v2RefreshToken);
      await _secureV2.write(key: 'ble_v2devfmt', value: _v2LoginAndroid ? 'android_' : 'otro');
      final pr = await SharedPreferences.getInstance();
      await pr.remove('ble_v2r2');
      await pr.remove('ble_v2r3');
    } catch (_) {}
  }

  Future<void> _ensureV2Params() async {
    if ((_v2r2?.isNotEmpty ?? false) && (_v2r3?.isNotEmpty ?? false) &&
        (_v2AccessToken?.isNotEmpty ?? false) &&
        (_v2AccountId?.isNotEmpty ?? false) &&
        (_v2Base64Cert?.isNotEmpty ?? false) &&
        (_v2RefreshToken?.isNotEmpty ?? false) && _v2LoginAndroid) return;
    try {
      _v2r2 ??= await _secureV2.read(key: 'ble_v2r2');
      _v2r3 ??= await _secureV2.read(key: 'ble_v2r3');
      _v2AccessToken ??= await _secureV2.read(key: 'ble_v2token');
      _v2Uid ??= await _secureV2.read(key: 'ble_v2uid');
      _v2AccountId ??= await _secureV2.read(key: 'ble_v2acct');
      _v2Base64Cert ??= await _secureV2.read(key: 'ble_v2cert');
      _v2CertAccountId ??= await _secureV2.read(key: 'ble_v2certacct');
      _v2RefreshToken ??= await _secureV2.read(key: 'ble_v2refresh');
      _v2LoginAndroid = _v2LoginAndroid ||
          (await _secureV2.read(key: 'ble_v2devfmt')) == 'android_';
      if ((_v2r2?.isEmpty ?? true) || (_v2r3?.isEmpty ?? true)) {
        // Migracion: versiones anteriores guardaban r2/r3 en prefs en claro.
        final pr = await SharedPreferences.getInstance();
        _v2r2 ??= pr.getString('ble_v2r2');
        _v2r3 ??= pr.getString('ble_v2r3');
        if ((_v2r2?.isNotEmpty ?? false) && (_v2r3?.isNotEmpty ?? false)) {
          await _persistV2();
        }
      }
      if ((_v2AccountId?.isEmpty ?? true)) {
        final jwtAcct = deriveJwtAccountId(_v2AccessToken);
        if (jwtAcct.isNotEmpty) {
          _v2AccountId = jwtAcct;
          await _persistV2();
        }
      }
      if ((_v2r2?.isNotEmpty ?? false) && (_v2r3?.isNotEmpty ?? false)) {
        _v2KeyCache = null;
      }
    } catch (_) {}
  }

  Uint8List? _v2KeyCache;

  Uint8List _v2Key() {
    if (_v2KeyCache != null) return _v2KeyCache!;
    Uint8List dec(String raw, {bool url = false}) {
      final pad = '=' * ((4 - raw.length % 4) % 4);
      return url ? base64Url.decode(raw + pad) : base64.decode(raw + pad);
    }
    if (_v2r2 == null || _v2r3 == null) {
      throw StateError('r2/r3 no capturados (v2login fallo). ' + _bleDiag);
    }
    final parts = (_v2AccessToken ?? token ?? '').split('.');
    final sig = parts.length == 3 ? parts[2] : (_signIkmStr ?? '');
    final a = dec(sig, url: true);                 // firma JWT del token
    final b = dec(_v2r2 ?? _signSaltStr ?? '');    // r2 (signParam)
    final c = dec(_v2r3 ?? _signInfoStr ?? '');    // r3 (signParam)
    final n = [a.length, b.length, c.length].reduce((x, y) => x < y ? x : y);
    final out = Uint8List(n);
    for (var i = 0; i < n; i++) { out[i] = a[i] ^ b[i] ^ c[i]; }
    return _v2KeyCache = out;
  }

  Map<String, String> _v16Headers({required Map<String, String> params, required String vin}) {
    final nonce = (10000 + DateTime.now().microsecondsSinceEpoch % 90000).toString() + '.0';
    final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
    // SOLO los 8 campos base entran en la firma (carvin/cartype van como headers extra)
    final fields = <String, String>{
      'source': 'leapmotor',
      'channel': '1',
      'acceptLanguage': 'en-US',
      'version': 'V1.16.4-1',
      'deviceType': 'android',
      'nonce': nonce,
      'timestamp': timestamp,
      // mate session_device_id: el deviceId firmado es el ligado al
      // accessToken v2 (user_name[2] del JWT), no el de la sesion vieja.
      'deviceId': bleDeviceIdOficial(deriveSessionDeviceId(_v2AccessToken, deviceId)),
    };
    final signed = <String, String>{...fields, ...params};
    final sorted = signed.keys.toList()..sort();
    final input = sorted.map((k) => signed[k]!).join();
    final sign = crypto.Hmac(crypto.sha256, _v2Key()).convert(utf8.encode(input)).toString();
    return {
      ...fields,
      'sign': sign,
      'token': _v2AccessToken ?? token ?? '',
      // mate: userId = accountId CORTO; el largo es solo texto auth BLE.
      'userId': (_v2CertAccountId?.isNotEmpty ?? false)
          ? _v2CertAccountId!
          : ((_accountId?.isNotEmpty ?? false)
              ? _accountId!
              : (deriveJwtCertAccountId(_v2AccessToken).isNotEmpty
                  ? deriveJwtCertAccountId(_v2AccessToken)
                  : (userId ?? ''))),
      'carvin': vin,
      'cartype': 'B10',
      'Content-Type': 'application/json',
      'x-region': 'EU',
      'x-api-signature-version': '2.0',
      'X-P12_ENC_ALG': '1',
    };
  }

  /// true si r2/r3 disponibles (cargados de memoria o de prefs).
  Future<bool> bleV2Ready() async {
    await _ensureV2Params();
    final ok = _v2r2 != null && _v2r2!.isNotEmpty && _v2r3 != null && _v2r3!.isNotEmpty &&
        (_v2AccessToken?.isNotEmpty ?? false) && (_v2AccountId?.isNotEmpty ?? false) &&
        (_v2Base64Cert?.isNotEmpty ?? false);
    // Beta.53: un token v2 ligado a deviceId hex32 pelado no sirve
    // para la dk (302000002 en beta.46-52); ready=false fuerza el
    // relogin con formato android_ en la pantalla BLE.
    final devJwt = deriveSessionDeviceId(_v2AccessToken, '');
    // Beta.56: token ligado a formato otro/hex32 no cuenta como
    // listo para la dk: fuerza relogin una vez con deviceId
    // android_ de verdad (beta.53 era no-op en formato otro).
    // Tras ese relogin, _v2LoginAndroid evita el bucle si el JWT
    // devuelto sigue trayendo el formato del servidor.
    final devOk =
        bleDeviceIdFormato(devJwt) == 'android_' || _v2LoginAndroid;
    _bleDiag = 'ready=' + (ok && devOk).toString() + ' r2len=' + (_v2r2?.length ?? -1).toString() + ' r3len=' + (_v2r3?.length ?? -1).toString() + ' v2tok=' + ((_v2AccessToken?.isNotEmpty ?? false)).toString() + ' acct=' + ((_v2AccountId?.isNotEmpty ?? false)).toString() + ' cert=' + ((_v2Base64Cert?.isNotEmpty ?? false)).toString() + ' devJwtFmt=' + (devJwt.isEmpty ? 'sin' : bleDeviceIdFormato(devJwt)) + ' devSesionFmt=' + bleDeviceIdFormato(deviceId) + ' devLoginFmt=' + (_v2LoginAndroid ? 'android_' : 'sin');
    return ok && devOk;
  }

  /// accountId v2 guardado (beta.45, secure storage) para el texto
  /// auth BLE. '' si aun no hubo v2login: toca relogin una vez.
  String _bleAcctDiag = 'acctSrc=none acctLen=0 claims=[]';
  String get bleAcctDiag => _bleAcctDiag;

  Future<String> bleV2AccountId() async {
    await _ensureV2Params();
    final (acct, src) = resolveBleAccountId(
        _v2AccountId, _accountId, _v2AccessToken,
        [(userId, 'sessionUser'), (_uid, 'sessionUid'), (_v2Uid, 'v2uid')]);
    _bleAcctDiag = 'acctSrc=' + src + ' acctLen=' + acct.length.toString() +
        ' sessAcctLen=' + (_accountId?.length ?? -1).toString() +
        ' sessUserLen=' + (userId?.length ?? -1).toString() +
        ' sessUidLen=' + (_uid?.length ?? -1).toString() +
        ' v2UidLen=' + (_v2Uid?.length ?? -1).toString() +
        ' claims=[' + jwtClaimNames(_v2AccessToken).join(',') + ']';
    if (acct.isNotEmpty && _v2AccountId != acct) {
      _v2AccountId = acct;
      await _persistV2();
    }
    return acct;
  }

  Future<bool> bleV2TokenCaducado() async {
    await _ensureV2Params();
    return bleJwtCaducado(
        _v2AccessToken, DateTime.now().millisecondsSinceEpoch ~/ 1000);
  }

  /// Captura signParam.r2/r3 via login v2 con las credenciales dadas. Devuelve el diag.
  Future<String> captureV2SignParam(String email, String password) async {
    _bleDiag = _bleDiag + ' | capture(' + email.length.toString() + ') pwLen=' + password.length.toString() + ' email=' + bleEmailEnmascarado(email);
    await _fetchSignParamV2(email, password);
    _bleDiag = _bleDiag + ' | done r2len=' + (_v2r2?.length ?? -1).toString();
    return _bleDiag;
  }

  String get bleDiag => _bleDiag;

  /// Refresh v2 una sola vez (mate, medido 27-sep-2026): POST
  /// /base/base-user/token/v1/refresh {refreshToken}, firma HMAC
  /// autenticada + token/userId, cert de cuenta v2. Devuelve sesion
  /// nueva (accessToken+refreshToken+signParam; cert NO se reemite).
  /// Token TTL 7200 s: el de mediodia caduco a las 23:12 (302002004).
  Future<bool> refreshV2Once(String vin) async {
    await _ensureV2Params();
    if ((_v2RefreshToken?.isEmpty ?? true) ||
        (_v2r2?.isEmpty ?? true) || (_v2r3?.isEmpty ?? true)) {
      _bleDiag = _bleDiag + ' | v2refresh sin refreshToken guardado';
      return false;
    }
    try {
      final body = {'refreshToken': _v2RefreshToken!};
      final resp = await _v2AccountClient().post(
        Uri.parse(kV2LoginHost + '/base/base-user/token/v1/refresh'),
        headers: _v16Headers(params: body, vin: vin),
        body: jsonEncode(body),
      ).timeout(const Duration(seconds: 25));
      Object? env;
      try { env = jsonDecode(resp.body); } catch (_) { env = null; }
      final data = env is Map ? env['data'] : null;
      if (data is Map && (data['accessToken']?.toString().isNotEmpty ?? false)) {
        _v2AccessToken = data['accessToken'].toString();
        _v2RefreshToken = data['refreshToken']?.toString() ?? _v2RefreshToken;
        final sp = data['signParam'];
        if (sp is Map) {
          _v2r2 = sp['r2']?.toString() ?? _v2r2;
          _v2r3 = sp['r3']?.toString() ?? _v2r3;
        }
        _v2KeyCache = null;
        await _persistV2();
        _bleDiag = _bleDiag + ' | v2refresh OK http=' + resp.statusCode.toString();
        return true;
      }
      final code = env is Map ? bleEnvelopeCode(Map<String, dynamic>.from(env)) : null;
      _bleDiag = _bleDiag + ' | v2refresh FAIL http=' + resp.statusCode.toString() +
          ' code=' + code.toString();
      return false;
    } catch (e) {
      _bleDiag = _bleDiag + ' | v2refresh EXC ' + e.runtimeType.toString();
      return false;
    }
  }

  /// Cliente TLS con el cert de cuenta de la sesion v2: appgateway
  /// verifica el token contra ese cert (canon Z206); presentar el de la
  /// sesion vieja con token v2 = 302002003 TOKEN_VERIFY_FAILED.
  IOClient _v2AccountClient() {
    if (_v2Client != null) return _v2Client!;
    final cert = _v2Base64Cert ?? '';
    if (cert.isEmpty) return _accountClient!;
    // Autocuracion beta.66: pareja guardada desparejada tras relogins
    // beta.62-65 (ble_v2acct largo). Probar candidatas cortas y
    // persistir la que abre, sin tocar material BLE ni account largo.
    final pareja = pickCertPair([
      (_v2CertAccountId, _v2Uid),
      (_accountId, _uid),
      (deriveJwtCertAccountId(_v2AccessToken), _v2Uid),
      (_accountId, _v2Uid),
      (_v2CertAccountId, _uid),
    ], (a, u) => certPairOpens(cert, a, u));
    if (pareja == null) {
      throw StateError('Certificado de nube guardado no abre con ninguna '
          'pareja account/uid: pulsa Obtener de la nube una vez para '
          'recapturarlo con v2login. El material BLE y Conectar junto '
          'al coche no dependen de esto.');
    }
    if (_v2CertAccountId != pareja.$1 || _v2Uid != pareja.$2) {
      _v2CertAccountId = pareja.$1;
      _v2Uid = pareja.$2;
      _persistV2();
    }
    final p12 = base64.decode(cert);
    final pw = deriveAccountP12Password(pareja.$1, pareja.$2);
    final ctx = SecurityContext(withTrustedRoots: true);
    ctx.useCertificateChainBytes(p12, password: pw);
    ctx.usePrivateKeyBytes(p12, password: pw);
    final hc = HttpClient(context: ctx);
    hc.badCertificateCallback = (_, __, ___) => true;
    return _v2Client = IOClient(hc);
  }

  /// Una llamada BLE con diagnostico sin secretos: etiqueta, variante,
  /// http y code. Lanza LeapmotorApiException con ese texto.
  Future<Map<String, dynamic>> _bleJson(
      String label, String variante, Future<dynamic> Function() send) async {
    final resp = await send();
    final body = resp.body as String;
    final ct = (resp.headers as Map)['content-type']?.toString();
    Map<String, dynamic> env;
    try {
      env = json.decode(body) as Map<String, dynamic>;
    } catch (_) {
      throw LeapmotorApiException(-1,
          label + ' [' + variante + '] http=' + resp.statusCode.toString() +
              ' sin JSON ' + bleBodyDiag(body, ct));
    }
    // Envoltorios conocidos (LeapControl BleKeyCertificate.fromResponse):
    // codigo en code/result/status (0 o 200 = OK), success=false = fallo,
    // datos en data/result/bluetoothKey/raiz. Sin codigo pero con datos
    // y sin success=false tambien es exito: no perder un material valido.
    final code = bleEnvelopeCode(env);
    final data = bleEnvelopeData(env);
    // Rescate beta.52: code=-1 pero data (objeto/string/base64)
    // decodifica a material valido completo -> provisionar igual.
    final rescate = data != null && bleMaterialValido(data);
    if (rescate && code != 0 && code != 200) {
      _bleDiag = _bleDiag + ' | ' + label + ' material rescatado pese a code=' +
          code.toString();
    }
    final ok = resp.statusCode == 200 &&
        env['success'] != false &&
        (code == 0 || code == 200 || (code == null && data != null) || rescate);
    if (!ok) {
      throw LeapmotorApiException(
          code ?? -1,
          label + ' [' + variante + '] http=' + resp.statusCode.toString() +
              ' code=' + code.toString() + ' msg=' +
              bleDiagCorta(bleEnvelopeMsg(env), 80) +
              ' ' + bleBodyDiag(body, ct));
    }
    return data ?? <String, dynamic>{};
  }

  /// appCenter de la cuenta via getCarRoute (LeapControl, host global;
  /// en EU global-master .de como la ruta dk). Null si no consta.
  Future<String?> _bleAppCenter(String vin) async {
    try {
      final uri = Uri.parse(
              '$kV2LoginHost/app/app-global-service/v1/vehicle/getCarRoute')
          .replace(queryParameters: {'vin': vin});
      final resp = await _v2AccountClient()
          .get(uri, headers: _v16Headers(params: {'vin': vin}, vin: vin));
      final env = json.decode(resp.body) as Map<String, dynamic>;
      String? buscar(dynamic v) {
        if (v is Map) {
          final a = v['appCenter'];
          if (a is String && a.isNotEmpty) return a;
          for (final x in v.values) {
            final r = buscar(x);
            if (r != null) return r;
          }
        }
        return null;
      }
      final center = buscar(env);
      final hostCenter = center == null ? null : Uri.tryParse(center)?.host;
      _bleDiag = _bleDiag + ' | getCarRoute http=' + resp.statusCode.toString() +
          ' appCenter=' + (center == null ? 'no' : 'si') +
          (hostCenter == null || hostCenter.isEmpty
              ? ''
              : ' host=' + hostCenter);
      return center;
    } catch (err) {
      _bleDiag = _bleDiag + ' | getCarRoute fallo ' + err.runtimeType.toString();
      return null;
    }
  }

  /// Una variante legacy syncBluetoothKeys estilo LeapControl.
  /// gateway=false: appCenter + headers viejos + TLS plano.
  /// gateway=true: gateway .de + headers combinados + cert v2.
  Future<Map<String, dynamic>> _bleLegacySync(
      String label, String vin, String url,
      {required bool gateway, required String variante}) async {
    final devOficial = bleDeviceIdOficial(deviceId);
    final form = bleLegacyForm(
      vin: vin,
      deviceID: devOficial,
      token: token!,
      timespan: DateTime.now().millisecondsSinceEpoch.toString(),
      nonce: bleLegacyNonce(),
    );
    final headers = <String, String>{
      'User-Agent': 'okhttp/4.9.3',
      'APPPlatform': 'Android',
      'APPVersion': 'V1.16.4-1',
      'APPImei': devOficial,
      'C-VERSIONS': 'APP',
      'XFX-CDN-VRS': 'v4',
      'XFX-CDN-CROSS-NODE': token!,
    };
    if (gateway) {
      headers.addAll(_v16Headers(params: form, vin: vin));
    }
    headers['Content-Type'] = 'application/x-www-form-urlencoded';
    final vin4 = vin.length >= 4 ? vin.substring(vin.length - 4) : vin;
    final client = gateway ? _v2AccountClient() : _bleAppCenterClient();
    return _bleJson(
        label,
        variante + ' campos=timespan,nonce,deviceID,vin,signStr vin4=' + vin4 +
            ' dev=sesion-vieja/' + bleDeviceIdFormato(devOficial) + ' appVer=V1.16.4-1',
        () => client.post(Uri.parse(url), headers: headers, body: form));
  }

  /// Provisionamiento BLE con 2 variantes acotadas y solo ante
  /// TOKEN_VERIFY_FAILED: A) sesion v2 exacta a mate (token v2 +
  /// userId=accountId + deviceId del JWT + cert de cuenta v2, sin
  /// digest); B) sesion vieja (firma gateway + token viejo, como
  /// LeapControl hace con el certificado BLE). Sin bucles.
  Future<Map<String, dynamic>> _bleSyncDk(String vin) async {
    await _ensureV2Params();
    final vin4 = vin.length >= 4 ? vin.substring(vin.length - 4) : vin;
    return _bleJson('syncBluetoothKeys',
        'dk-v2 campos=vin vin4=$vin4 dev=jwt-v2/' +
            bleDeviceIdFormato(bleDeviceIdOficial(deriveSessionDeviceId(_v2AccessToken, deviceId))) +
            ' appVer=V1.16.4-1',
        () => _v2AccountClient().post(Uri.parse(kBleSyncDkUrl),
            headers: _v16Headers(params: {'vin': vin}, vin: vin),
            body: jsonEncode({'vin': vin})));
  }

  /// Cliente appCenter (beta.51): raices de confianza del sistema y,
  /// solo si la verificacion de cadena falla (el appCenter presenta
  /// cadena que Dart no completa: CERTIFICATE_VERIFY_FAILED beta.50,
  /// mientras LeapControl usa raices Android), excepcion acotada a
  /// hosts *.leapmotor-international.de/.com/.cn verificando el
  /// hostname pedido. Nada de aceptar cualquier certificado en el
  /// resto de la app por esta via.
  IOClient _bleAppCenterClient() {
    final hc = HttpClient(
        context: SecurityContext(withTrustedRoots: true));
    hc.badCertificateCallback =
        (cert, host, port) => bleHostLeapmotor(host);
    return IOClient(hc);
  }

  /// Variantes legacy con sesion vieja (LeapControl): A) appCenter de
  /// la cuenta + headers viejos + TLS plano; B) gateway + headers
  /// combinados. No necesitan token v2 vigente salvo getCarRoute y la
  /// firma combinada de B; un fallo ahi se registra y no aborta A.
  Future<Map<String, dynamic>> _bleSyncLegacy(String vin) async {
    await _ensureV2Params();
    if ((token?.isEmpty ?? true)) {
      throw Exception('legacy-vieja sin sesion vieja');
    }
    final errores = <String>[];
    var ultimoCode = -999;
    final appCenter = await _bleAppCenter(vin);
    final urlCenter = bleAppCenterSyncUrl(appCenter);
    if (bleAppCenterEsGateway(urlCenter)) {
      errores.add('legacy-appcenter saltada: appCenter=gateway ' +
          Uri.parse(urlCenter!).host);
    } else if (urlCenter != null) {
      try {
        return await _bleLegacySync('syncBluetoothKeys', vin, urlCenter,
            gateway: false,
            variante: 'legacy-appcenter host=' + Uri.parse(urlCenter).host);
      } catch (e2) {
        errores.add(e2.toString());
        if (e2 is LeapmotorApiException) ultimoCode = e2.statusCode;
      }
    } else {
      errores.add('legacy-appcenter sin ruta appCenter (getCarRoute)');
    }
    try {
      return await _bleLegacySync('syncBluetoothKeys', vin, kBleSyncLegacyUrl,
          gateway: true, variante: 'legacy-gateway');
    } catch (e3) {
      errores.add(e3.toString());
      if (e3 is LeapmotorApiException) ultimoCode = e3.statusCode;
    }
    throw Exception(errores.join(' || ') + bleSyncHelp(-999, ultimoCode));
  }

  /// commonConfig (MAC/version, opcional para provisionar): v2 si hay
  /// material, sesion vieja ante fallo de token v2 o sin material v2.
  /// Beta.49: 302002004 aqui abortaba todo, legacy incluida.
  Future<Map<String, dynamic>> _bleCommonConfig(
      String vin, Map<String, String> params) async {
    await _ensureV2Params();
    final campos = params.keys.join(',');
    final vin4 = vin.length >= 4 ? vin.substring(vin.length - 4) : vin;
    final uri = Uri.parse('$kBaseUrl/carownerservice/v3/api/vehicleinfo/commonConfig')
        .replace(queryParameters: params);
    Future<Map<String, dynamic>> vieja(String motivo) async {
      _bleDiag = _bleDiag + ' | commonConfig sesion vieja (' + motivo + ')';
      final headers = _signedHeaders(vin: vin, bodyParams: params)
        ..addAll(_authHeaders());
      return _bleJson('commonConfig', 'vieja campos=$campos vin4=$vin4',
          () => _accountClient!.get(uri, headers: headers));
    }
    final hayV2 = (_v2r2?.isNotEmpty ?? false) &&
        (_v2r3?.isNotEmpty ?? false) &&
        (_v2AccessToken?.isNotEmpty ?? false);
    if (!hayV2) return vieja('sin material v2');
    try {
      return await _bleJson('commonConfig', 'v2 campos=$campos vin4=$vin4',
          () => _v2AccountClient()
              .get(uri, headers: _v16Headers(params: params, vin: vin)));
    } on LeapmotorApiException catch (e) {
      if (!bleEsFalloTokenV2(e.statusCode)) rethrow;
      try {
        return await vieja('token v2 ' + e.statusCode.toString());
      } on LeapmotorApiException catch (e2) {
        throw Exception(e.message + ' || ' + e2.message);
      }
    }
  }

  /// Metadatos BLE: MAC del controlador + version de protocolo.
  Future<BleVehicleMetadata> getBleMetadata(String vin) async {
    final data = await _bleCommonConfig(
        vin, {'vin': vin, 'osType': 'Android', 'appVersion': 'V1.16.4-1'});
    return parseBleMetadata(data);
  }

  /// Metadatos best-effort: commonConfig solo aporta MAC/version y la
  /// MAC es opcional en scan; su fallo no bloquea el certificado.
  Future<BleVehicleMetadata?> getBleMetadataOptional(String vin) async {
    try {
      return await getBleMetadata(vin);
    } catch (e) {
      _bleDiag = _bleDiag + ' | commonConfig opcional fallo: ' +
          bleDiagCorta(e.toString(), 160);
      return null;
    }
  }

  Future<BleCertData> fetchBleCertificateLegacy(String vin) async =>
      parseBleCertificate(await _bleSyncLegacy(vin));

  Future<BleCertData> fetchBleCertificateDk(String vin) async =>
      parseBleCertificate(await _bleSyncDk(vin));

  /// Compat: dk y, si falla, legacy.
  Future<BleCertData> fetchBleCertificate(String vin) async {
    try {
      return await fetchBleCertificateDk(vin);
    } catch (e) {
      _bleDiag = _bleDiag + ' | sync dk fallo, pruebo legacy';
      return fetchBleCertificateLegacy(vin);
    }
  }

  Future<VehicleStatus> getVehicleStatus(String vin) async {
    if (modoDemo) {
      final m = Map<String, dynamic>.from(datosDemo);
      m['signal'] = {'sts': DateTime.now().millisecondsSinceEpoch};
      return VehicleStatus.fromRaw(m);
    }
    return _getVehicleStatusReal(vin);
  }

  /// Ruta de estado que funciono por VIN (v3.60.207): evita re-probar
  /// candidatos en cada ciclo una vez encontrada la buena.
  static final Map<String, String> _statusPathPorVin = {};

  Future<VehicleStatus> _getVehicleStatusReal(String vin) => withTokenRetry(() async {
        final vehicle = _findVehicle(vin);
        final headers = _signedHeaders(vin: vin)..addAll(_authHeaders());
        final buena = _statusPathPorVin[vin];
        final candidatos = <String>[
          if (buena != null) buena,
          ...vehicle.statusPathCandidates.where((p) => p != buena),
        ];
        Object? ultimoError;
        final intentos = <String>[];
        for (final path in candidatos) {
          final response = await _accountClient!.post(
            Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/status/get/$path'),
            headers: headers,
            body: 'vin=${Uri.encodeComponent(vin)}',
          );
          try {
            final data = _parseBody(response.statusCode, response.body, 'vehicle status');
            _statusPathPorVin[vin] = path;
            return VehicleStatus.fromRaw((data['data'] as Map<String, dynamic>?) ?? {});
          } catch (e) {
            ultimoError = e;
            // v3.60.208: 404 (ruta inexistente) Y code 100 "No data found"
            // (ruta valida pero sin datos de este VIN) = probar la siguiente.
            // Cualquier otro error se propaga como siempre.
            final sinDatos =
                e is LeapmotorApiException && e.statusCode == 100;
            intentos.add(
                '$path(${response.statusCode}${sinDatos ? '/code100' : ''})');
            if (response.statusCode != 404 && !sinDatos) rethrow;
          }
        }
        // El listado de intentos viaja al carlog: dice exactamente que
        // devolvio cada ruta para este modelo.
        throw Exception(
            'vehicle status agotado ${vehicle.carType}: ${intentos.join(", ")} | ultimo: $ultimoError');
      });

  /// Consulta el horario/limite de carga actual (cmd_id=190) sin ejecutar ningun comando.
  Future<Map<String, dynamic>> getChargeSchedule(String vin) => withTokenRetry(() async {
    final headers = _signedHeaders(vin: vin, bodyParams: {'cmdId': '190'})..addAll(_authHeaders());
    final response = await _accountClient!.post(
      Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/app/remote/ctl/getAppointment'),
      headers: headers,
      body: 'vin=${Uri.encodeComponent(vin)}&cmdId=190',
    );
    Map<String, dynamic> body;
    try {
      body = json.decode(response.body) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
    final resultCode = body['result'] ?? body['code'];
    if (response.statusCode != 200 || (resultCode != 0 && resultCode != null)) return {};
    final rawData = body['data'];
    if (rawData == null) return {};
    if (rawData is String) {
      try {
        return Map<String, dynamic>.from(json.decode(rawData) as Map);
      } catch (_) {
        return {};
      }
    }
    if (rawData is Map) return Map<String, dynamic>.from(rawData);
    return {};
  });

  /// Consumo oficial de las ultimas 6 semanas + ranking frente a otros
  /// conductores (getLastNweeks100kmECAndRank). Solo lectura, sin PIN.
  /// La firma usa el parametro 'carvin' (NO 'vin'): el orden alfabetico de
  /// campos firmados coincide con el builder dedicado de la libreria Python.
  Future<ConsumptionWeeklyRank> getConsumptionWeeklyRank(String vin) => withTokenRetry(() async {
        final headers = _signedHeaders(bodyParams: {'carvin': vin})..addAll(_authHeaders());
        final response = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/drivingRecord/v1/getLastNweeks100kmECAndRank'),
          headers: headers,
          body: 'carvin=${Uri.encodeComponent(vin)}',
        );
        final data = _parseBody(response.statusCode, response.body, 'consumo semanal oficial');
        return ConsumptionWeeklyRank.fromMap(_dataAsMap(data));
      });

  /// Desglose oficial de la semana pasada: conduccion / climatizador / otros
  /// (getLastweekEC). Solo lectura, sin PIN. La ventana lunes-domingo va en
  /// epoch segundos UTC, como en la libreria Python de referencia.
  Future<ConsumptionLastWeekBreakdown> getConsumptionLastWeekBreakdown(String vin) =>
      withTokenRetry(() async {
        final (begin, end) = previousWeekWindowSeconds();
        final headers = _signedHeaders(bodyParams: {
          'begintime': '$begin',
          'carvin': vin,
          'endtime': '$end',
        })
          ..addAll(_authHeaders());
        final response = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/drivingRecord/v1/getLastweekEC'),
          headers: headers,
          body: 'endtime=$end&begintime=$begin&carvin=${Uri.encodeComponent(vin)}',
        );
        final data = _parseBody(response.statusCode, response.body, 'desglose semana pasada');
        return ConsumptionLastWeekBreakdown.fromMap(_dataAsMap(data));
      });

  /// Kilometraje total oficial y dias desde la entrega (mileage/energy/detail).
  /// Solo lectura, sin PIN. Sirve para cruzar el odometro y el consumo
  /// oficial con el calculo local de la app.
  Future<MileageEnergyDetail> getMileageEnergyDetail(String vin) => withTokenRetry(() async {
        final headers = _signedHeaders(vin: vin)..addAll(_authHeaders());
        final response = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/drivingRecord/v1/mileage/energy/detail'),
          headers: headers,
          body: 'vin=${Uri.encodeComponent(vin)}',
        );
        final data = _parseBody(response.statusCode, response.body, 'kilometraje oficial');
        return MileageEnergyDetail.fromMap(_dataAsMap(data));
      });

  /// Versiones de software/firmware y OTA pendiente (hotspot/fetch).
  /// Solo lectura, sin PIN. code 40 = "No such permission": solo el
  /// propietario lo ve; la pantalla lo traduce. OJO: no loguear el JSON
  /// crudo (contiene downloadURL/sign/md5/sha256).
  Future<SoftwareInfo> getSoftwareInfo(String vin, {String language = 'es'}) =>
      withTokenRetry(() async {
        final headers = _signedHeaders(bodyParams: {'vin': vin})..addAll(_authHeaders());
        final response = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/hotspot/fetch'),
          headers: headers,
          body: 'vin=${Uri.encodeComponent(vin)}',
        );
        final data = _parseBody(response.statusCode, response.body, 'software del vehiculo');
        return parseSoftwareInfo(_dataAsMap(data), language: language);
      });

  /// Invitaciones pendientes de comparticion de coche recibidas por esta
  /// cuenta (sharecar/getsharemsg, v217). Devuelve la lista de invitaciones.
  /// Firma DOMESTICA (getRequestMap del oficial): mapa con
  /// timestamp+nonce+phoneID+token+params, sign=md5hex(concat valores
  /// ordenados), y el TOKEN SE ELIMINA del mapa enviado. La bandeja
  /// (getsharemsg) usa ESTE modo, no el abroad HMAC.
  Map<String, String> _domesticSignedParams(Map<String, String> params) {
    final map = <String, String>{
      'timestamp': _ts(),
      'nonce': (10000 + (DateTime.now().millisecondsSinceEpoch % 9000000)).toString(),
      'phoneID': deviceId,
      'token': token ?? '',
      ...params,
    };
    final sorted = map.keys.toList()..sort();
    final concat = sorted.map((k) => map[k]!).join();
    final sign = crypto.md5.convert(utf8.encode(concat)).toString().substring(8, 24);
    map.remove('token');
    map['sign'] = sign;
    return map;
  }

  Future<List<ShareInvitation>> getShareInvitations() => withTokenRetry(() async {
        // v244: HMAC (confirmado por captura: sign sha256 64hex en headers,
        // nonce double). El experimento domestico fue un desvio. Log RAW.
        final headers = _signedHeaders(bodyParams: {})..addAll(_authHeaders());
        final response = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/sharecar/getsharemsg'),
          headers: headers,
        );
        final raw = utf8.decode(response.bodyBytes, allowMalformed: true);
        CarLogBridge.log('SHARE-OWN getsharemsg HTTP ' + response.statusCode.toString() + ': ' + (raw.length > 400 ? raw.substring(0, 400) : raw));
        final data = _parseBody(
            response.statusCode, response.body, 'invitaciones de comparticion');
        return parseShareInvitations(data);
      });

  /// Acepta (accept=true) o rechaza (accept=false) una invitacion de
  /// comparticion (sharecar/setokmsg, v217). Solo lectura/escritura de la
  /// relacion de comparticion; no manda nada al coche.
    /// Fetch de detalle de invitacion (pantalla de permisos; la oficial lo
  /// hace antes del accept - prepara estado server-side).
  Future<ShareInvitation?> getShareInvitationDetail(int msgId) =>
      withTokenRetry(() async {
        final headers = _signedHeaders(bodyParams: {'msgid': msgId.toString()})
          ..addAll(_authHeaders());
        final resp = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/sharecar/getsharemsg'),
          headers: headers,
          body: 'msgid=${Uri.encodeComponent(msgId.toString())}',
        );
        final data = _parseBody(resp.statusCode, resp.body, 'detalle invitacion');
        final list = parseShareInvitations(data);
        return list.isEmpty ? null : list.first;
      });

Future<void> answerShareInvitation(ShareInvitation inv,
          {required bool accept, int durationType = 0, String moduleRights = ''}) =>
      withTokenRetry(() async {
        // v241: mapeo REAL (decompilado + trafico capturado): userId=INVITADOR,
        // shareUserId=cuenta actual (invitado), receive=1/0. Sign SHA256-UPPER.
        // v249: claves REALES resueltas en la tabla del dump tras el aceptar
        // oficial: inviterUserID + accountId + carCode + receive (HMAC).
                                // v256: HMAC-headers OK (domestico=39 descartado). El -1 con todo
        // correcto = el controller probablemente espera @RequestBody JSON.
        // Variantes: JSON body / form body, receive=true/1.
        final me = userId ?? '';
        final base = <String, String>{
          'inviterUserID': inv.shareUserId,
          'accountId': me,
          'carCode': inv.vin,
        };
        String last = '';
        for (final asJson in <bool>[true, false]) {
          for (final rcv in <String>[accept ? 'true' : 'false', accept ? '1' : '0']) {
            try {
              final body = <String, String>{...base, 'receive': rcv};
              final headers = _signedHeaders(bodyParams: body)..addAll(_authHeaders());
              late final String payload;
              if (asJson) {
                headers['Content-Type'] = 'application/json';
                payload = jsonEncode(body);
              } else {
                headers['Content-Type'] = 'application/x-www-form-urlencoded';
                payload = body.entries.map((x) => '${x.key}=${Uri.encodeComponent(x.value)}').join('&');
              }
              final resp = await _accountClient!.post(
                Uri.parse('$kBaseUrl/carownerservice/oversea/sharecar/setokmsg'),
                headers: headers,
                body: payload,
              );
              _parseBody(resp.statusCode, resp.body, 'answer json=$asJson receive=$rcv');
              CarLogBridge.log('SHARE-OWN answer OK json=$asJson receive=$rcv');
              return;
            } catch (err) {
              last = 'json=$asJson/$rcv: $err';
              CarLogBridge.log('SHARE-OWN answer fallo json=$asJson receive=$rcv: $err');
            }
          }
        }
        throw Exception('setokmsg: json y form fallaron. $last');
      });

  /// Motor de la cadena de candidatos owner-side (v219). Prueba cada path
  /// hasta que uno no devuelva HTTP 404 (el gateway enruta cualquier ruta
  /// sharecar/* y responde 404 JSON cuando el nombre no existe). Cada
  /// intento se registra crudo en el carlog para el descubrimiento.
  Future<String> _shareOwnCall(String label, List<String> candidates,
      String cacheKey, Map<String, String> bodyParams) async {
    final errors = <String>[];
    final cached = _shareOwnPaths[cacheKey];
    final paths = cached != null ? [cached] : candidates;
    for (final p in paths) {
      // Formato candidato: "ruta/relativa" o "ruta/relativa|extra=valor".
      final segs = p.split('|');
      final relPath = segs[0];
      final params = Map<String, String>.from(bodyParams);
      if (segs.length > 1) {
        for (final kv in segs[1].split('&')) {
          final i = kv.indexOf('=');
          if (i > 0) params[kv.substring(0, i)] = kv.substring(i + 1);
        }
      }
      final headers = _signedHeaders(bodyParams: params)
        ..addAll(_authHeaders());
      final response = await _accountClient!.post(
        Uri.parse('$kBaseUrl/carownerservice/oversea/$relPath'),
        headers: headers,
        body: params.entries
            .map((e) => '${e.key}=${Uri.encodeComponent(e.value)}')
            .join('&'),
      );
      CarLogBridge.log(
          'SHARE-OWN $label $p HTTP ${response.statusCode}: ${response.body.substring(0, response.body.length < 300 ? response.body.length : 300)}');
      if (response.statusCode == 404) {
        errors.add('$p:404');
        continue;
      }
      _shareOwnPaths[cacheKey] = p;
      return response.body;
    }
    throw LeapmotorApiException(
        404, '$label: sin endpoint valido (${errors.join(" | ")})');
  }

  static final Map<String, String> _shareOwnPaths = {};

  /// Invita a otro usuario a compartir un coche de ESTA cuenta (owner-side,
  /// v219). Endpoints candidatos en kShareInviteCandidates.
  /// v236: invite con el formato real (H4 del diagnostico v235d: el server
  /// respondio 'duplication' => params correctos). userid=invitado,
  /// shareUserid=propietario, type=0.
  Future<void> shareCarInvite(String vin, String invitee,
          {String moduleRights = '100,200,300,400', int durationType = 0, String opPin = ''}) =>
      withTokenRetry(() async {
        String? foundId;
        String? lastErr;
        for (final path in kShareFindEmailCandidates) {
          try {
            final headers = _signedHeaders(bodyParams: {'email': invitee})
              ..addAll(_authHeaders());
            final resp = await _accountClient!.post(
              Uri.parse('$kBaseUrl/carownerservice/oversea/$path'),
              headers: headers,
              body: 'email=${Uri.encodeQueryComponent(invitee)}',
            );
            final data = _parseBody(resp.statusCode, resp.body, 'buscar email $path');
            final d = data['data'];
            if (d is Map) {
              foundId = (d['id'] ?? d['userId'] ?? d['userid'] ?? d['shareUserid'] ?? d['shareUserId'] ?? d['accountId'])?.toString();
            } else if (d is List && d.isNotEmpty && d.first is Map) {
              foundId = (d.first['id'] ?? d.first['userId'] ?? d.first['userid'] ?? d.first['shareUserid'])?.toString();
            }
            if (foundId != null && foundId!.isNotEmpty) break;
          } catch (e) {
            lastErr = 'e:$e';
          }
        }
        if (foundId == null || foundId!.isEmpty) {
          throw Exception('No se encontro usuario con ese email ($lastErr)');
        }
        final body = <String, String>{
          'carCode': vin,
          'userid': foundId!,
          'type': '0',
          'shareUserid': userId ?? '',
          'moduleRights': moduleRights,
          'durationType': '$durationType',
          if (opPin.isNotEmpty) 'operatePassword': encryptOperatePassword(opPin, token),
        };
        final headers = _signedHeaders(bodyParams: body)..addAll(_authHeaders());
        final resp = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/sharecar/sendshare'),
          headers: headers,
          body: body.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&'),
        );
        _parseBody(resp.statusCode, resp.body, 'invitar a compartir');
      });

  Future<List<SharedUser>> getSharedUsers(String vin) => withTokenRetry(() async {
    final bodyParams = {'carCode': vin, 'userId': userId ?? ''};
    final headers = _signedHeaders(bodyParams: bodyParams)..addAll(_authHeaders());
    final response = await _accountClient!.post(
      Uri.parse('$kBaseUrl/carownerservice/oversea/sharecar/getsharevechiclelist'),
      headers: headers,
      body: bodyParams,
    );
    final data = _parseBody(response.statusCode, response.body, 'usuarios con acceso');
    return parseSharedUsers(data);
  });

  /// v240: revoke REAL capturado del trafico oficial (22-oct noche):
  /// 1) verifica el PIN: POST vehicle/v1/operPwd/verify (operatePassword+vin)
  /// 2) borra: POST sharecar/deletesharecar
  ///    body: carCode + userId=<OBJETIVO> + shareUserId=<PROPIETARIO>
  /// (ids INVERTIDOS vs lo intuitivo; camelCase; sin operatePassword aqui).
  Future<void> shareCarRevoke(String vin, String shareUserId, {String email = '', String mobileNumber = '', String opPin = ''}) =>
      withTokenRetry(() async {
        if (opPin.isNotEmpty) {
          final vbody = <String, String>{
            'operatePassword': encryptOperatePassword(opPin, token),
            'vin': vin,
          };
          final vheaders = _signedHeaders(bodyParams: vbody)..addAll(_authHeaders());
          final vresp = await _accountClient!.post(
            Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/operPwd/verify'),
            headers: vheaders,
            body: vbody.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&'),
          );
          _parseBody(vresp.statusCode, vresp.body, 'verificar PIN');
        }
        final body = <String, String>{
          'carCode': vin,
          'userId': shareUserId,
          'shareUserId': userId ?? '',
        };
        final headers = _signedHeaders(bodyParams: body)..addAll(_authHeaders());
        final resp = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/sharecar/deletesharecar'),
          headers: headers,
          body: body.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&'),
        );
        _parseBody(resp.statusCode, resp.body, 'revocar acceso');
      });

  /// URL de la imagen oficial del coche (carpicture/key): la misma foto
  /// que muestra la app oficial, con el color y la configuracion reales.
  /// Solo lectura, sin PIN. Variante de firma propia: deviceId va DOS veces
  /// y el vin al final (port de build_car_picture_headers de la referencia).
  Future<String?> getCarPictureUrl(String vin) => withTokenRetry(() async {
        final nonce = _nonce();
        final timestamp = _ts();
        final signInput = kLanguage +
            kChannel +
            deviceId +
            deviceId +
            kDeviceType +
            nonce +
            kSource +
            timestamp +
            kAppVersion +
            vin;
        final sign = crypto.Hmac(crypto.sha256, _signKey!).convert(utf8.encode(signInput)).toString();
        final headers = _baseHeaders(nonce, timestamp, sign)..addAll(_authHeaders());
        final response = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/carpicture/key'),
          headers: headers,
          body: 'deviceID=${Uri.encodeComponent(deviceId)}&vin=${Uri.encodeComponent(vin)}',
        );
        final data = _parseBody(response.statusCode, response.body, 'imagen del coche');
        final url = _dataAsMap(data)['shareBindUrl']?.toString() ?? '';
        return url.isEmpty ? null : url;
      });

  /// El campo data puede venir como objeto o como string JSON doblemente
  /// codificado (getAppointment hace lo segundo): se normaliza aqui.
  static Map<String, dynamic> _dataAsMap(Map<String, dynamic> body) {
    final raw = body['data'];
    if (raw is String) {
      try {
        return Map<String, dynamic>.from(json.decode(raw) as Map);
      } catch (_) {
        return {};
      }
    }
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return {};
  }

  Future<void> _ensureRemoteCertSync() async {
    if (_remoteCertSynced) return;
    final headers = _signedHeaders()..addAll(_authHeaders());
    final response = await staticClient.post(
      Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/cert/sync'),
      headers: headers,
      body: '',
    );
    _parseBody(response.statusCode, response.body, 'cert sync');
    _remoteCertSynced = true;
  }

  Future<Map<String, dynamic>> _remoteControlWithPin({
    required String vin, required String cmdId, required String cmdContent, required String pin, required String actionLabel,
  }) =>
      withTokenRetry(() async {
        if (token == null) throw LeapmotorApiException(0, 'Not logged in');
        final operatePassword = encryptOperatePassword(pin, token);
        await _ensureRemoteCertSync();

        final verifyHeaders =
            _signedHeaders(vin: vin, bodyParams: {'operatePassword': operatePassword})..addAll(_authHeaders());
        final verifyBody = 'operatePassword=${Uri.encodeComponent(operatePassword)}&vin=${Uri.encodeComponent(vin)}';
        final verifyResponse = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/operPwd/verify'),
          headers: verifyHeaders,
          body: verifyBody,
        );
        _parseBody(verifyResponse.statusCode, verifyResponse.body, 'remote verify');

        final ctlHeaders = _signedHeaders(
          vin: vin,
          bodyParams: {'cmdContent': cmdContent, 'cmdId': cmdId, 'operatePassword': operatePassword},
        )..addAll(_authHeaders());
        final ctlBody = 'cmdContent=${Uri.encodeComponent(cmdContent)}&vin=${Uri.encodeComponent(vin)}'
            '&cmdId=${Uri.encodeComponent(cmdId)}&operatePassword=${Uri.encodeComponent(operatePassword)}';
        final response = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/app/remote/ctl'),
          headers: ctlHeaders,
          body: ctlBody,
        );
        final result = _parseBody(response.statusCode, response.body, 'remote $actionLabel');

        final remoteData = result['data'] as Map<String, dynamic>? ?? {};
        final remoteCtlId = remoteData['remoteCtlId']?.toString();
        if (remoteCtlId != null) {
          await _pollRemoteControlResult(
            remoteCtlId: remoteCtlId,
            timeoutMs: _asInt(remoteData['queryRemoteCtlResultTimeout']) ?? 30000,
            intervalMs: _asInt(remoteData['queryInterval']) ?? 2000,
          );
        }
        return result;
      });

  /// Variante sin PIN del control remoto (p.ej. send_destination, cmdId=180):
  /// mismo flujo pero sin verify ni operatePassword.
  Future<Map<String, dynamic>> _remoteControlNoPin({
    required String vin, required String cmdId, required String cmdContent, required String actionLabel,
  }) =>
      withTokenRetry(() async {
        if (token == null) throw LeapmotorApiException(0, 'Not logged in');
        await _ensureRemoteCertSync();

        final ctlHeaders = _signedHeaders(
          vin: vin,
          bodyParams: {'cmdContent': cmdContent, 'cmdId': cmdId},
        )..addAll(_authHeaders());
        final ctlBody = 'cmdContent=${Uri.encodeComponent(cmdContent)}&vin=${Uri.encodeComponent(vin)}'
            '&cmdId=${Uri.encodeComponent(cmdId)}';
        final response = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/app/remote/ctl'),
          headers: ctlHeaders,
          body: ctlBody,
        );
        final result = _parseBody(response.statusCode, response.body, 'remote $actionLabel');

        final remoteData = result['data'] as Map<String, dynamic>? ?? {};
        final remoteCtlId = remoteData['remoteCtlId']?.toString();
        if (remoteCtlId != null) {
          await _pollRemoteControlResult(
            remoteCtlId: remoteCtlId,
            timeoutMs: _asInt(remoteData['queryRemoteCtlResultTimeout']) ?? 30000,
            intervalMs: _asInt(remoteData['queryInterval']) ?? 2000,
          );
        }
        return result;
      });

  /// Envia un destino de navegacion al coche (cmdId=180). NO requiere PIN.
  /// Port de send_destination de la referencia Python.
  Future<Map<String, dynamic>> sendDestination(
    String vin, {
    required String address,
    required String addressName,
    required double latitude,
    required double longitude,
  }) =>
      _remoteControlNoPin(
        vin: vin,
        cmdId: '180',
        cmdContent: destinationCmdContent(
          address: address, addressName: addressName, latitude: latitude, longitude: longitude),
        actionLabel: 'send_destination',
      );

  Future<void> _pollRemoteControlResult({required String remoteCtlId, required int timeoutMs, required int intervalMs}) async {
    final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs < 1000 ? 1000 : timeoutMs));
    while (DateTime.now().isBefore(deadline)) {
      final headers = _signedHeaders(bodyParams: {'remoteCtlId': remoteCtlId})..addAll(_authHeaders());
      final response = await _accountClient!.post(
        Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/app/remote/ctl/result/query'),
        headers: headers,
        body: 'remoteCtlId=${Uri.encodeComponent(remoteCtlId)}',
      );
      final result = _parseBody(response.statusCode, response.body, 'remote control result');
      if (result['data'] == 1) return;
      final sleepMs = intervalMs < 250 ? 250 : intervalMs;
      await Future.delayed(Duration(milliseconds: sleepMs));
    }
    throw LeapmotorApiException(0, 'Timed out waiting for remote control result');
  }

  Future<void> lockVehicle(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdLock, cmdContent: '{"value":"lock"}', pin: pin, actionLabel: 'lock');
  Future<void> unlockVehicle(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdLock, cmdContent: '{"value":"unlock"}', pin: pin, actionLabel: 'unlock');
  Future<void> findVehicle(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdFindCar, cmdContent: '{"value":"true"}', pin: pin, actionLabel: 'find_car');
  Future<void> openTrunk(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdTrunk, cmdContent: '{"value":"true"}', pin: pin, actionLabel: 'trunk_open');
  Future<void> closeTrunk(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdTrunk, cmdContent: '{"value":"false"}', pin: pin, actionLabel: 'trunk_close');
  Future<void> batteryPreheatOn(String vin, String pin) => _remoteControlWithPin(
      vin: vin, cmdId: kCmdBatteryPreheat, cmdContent: '{"value":"ptcon"}', pin: pin, actionLabel: 'battery_preheat_on');
  Future<void> batteryPreheatOff(String vin, String pin) => _remoteControlWithPin(
      vin: vin, cmdId: kCmdBatteryPreheat, cmdContent: '{"value":"ptcoff"}', pin: pin, actionLabel: 'battery_preheat_off');
  Future<void> sentryModeOn(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdSentryMode, cmdContent: '{"value":"1"}', pin: pin, actionLabel: 'sentry_mode_on');
  Future<void> sentryModeOff(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdSentryMode, cmdContent: '{"value":"0"}', pin: pin, actionLabel: 'sentry_mode_off');
  Future<void> bleKeyRestart(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdBleKeyRestart, cmdContent: '{"value":"restart"}', pin: pin, actionLabel: 'ble_key_restart');
  // Retrovisores calefactados (cmdId 440, {"value":"on"/"off"}). Identificado
  // gracias a la sonda de derechos v166: code 0 en la cuenta del dueno.
  Future<void> mirrorHeatOn(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdMirrorHeat, cmdContent: '{"value":"on"}', pin: pin, actionLabel: 'mirror_heat_on');
  Future<void> mirrorHeatOff(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdMirrorHeat, cmdContent: '{"value":"off"}', pin: pin, actionLabel: 'mirror_heat_off');
  Future<void> unlockCharger(String vin, String pin) => _remoteControlWithPin(
      vin: vin, cmdId: kCmdUnlockCharger, cmdContent: '{"operation":"unlock"}', pin: pin, actionLabel: 'unlock_charger');
  Future<void> steeringWheelHeatOn(String vin, String pin) => _remoteControlWithPin(
      vin: vin, cmdId: kCmdSteeringWheelHeat, cmdContent: '{"value":"on"}', pin: pin, actionLabel: 'steering_wheel_heat_on');
  Future<void> steeringWheelHeatOff(String vin, String pin) => _remoteControlWithPin(
      vin: vin, cmdId: kCmdSteeringWheelHeat, cmdContent: '{"value":"off"}', pin: pin, actionLabel: 'steering_wheel_heat_off');

  Future<void> seatHeat(String vin, String pin, {required int position, required int level}) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdSeatHeat, cmdContent: '{"value":"$position,$level"}', pin: pin, actionLabel: 'seat_heat');
  Future<void> seatVentilation(String vin, String pin, {required int position, required int level}) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdSeatVentilation, cmdContent: '{"value":"$position,$level"}', pin: pin, actionLabel: 'seat_ventilation');

  Future<void> quickCool(String vin, String pin) => _remoteControlWithPin(
      vin: vin, cmdId: kCmdClimate,
      cmdContent: json.encode({'circle': 'in', 'mode': 'cold', 'operate': 'manual', 'position': 'all', 'temperature': '18', 'windlevel': '7', 'wshld': '0'}),
      pin: pin, actionLabel: 'quick_cool');
  Future<void> quickHeat(String vin, String pin) => _remoteControlWithPin(
      vin: vin, cmdId: kCmdClimate,
      cmdContent: json.encode({'circle': 'in', 'mode': 'hot', 'operate': 'manual', 'position': 'all', 'temperature': '32', 'windlevel': '7', 'wshld': '0'}),
      pin: pin, actionLabel: 'quick_heat');
  Future<void> windshieldDefrost(String vin, String pin) => _remoteControlWithPin(
      vin: vin, cmdId: kCmdClimate,
      cmdContent: json.encode({'circle': 'in', 'mode': 'hot', 'operate': 'manual', 'position': 'all', 'temperature': '32', 'windlevel': '7', 'wshld': '1'}),
      pin: pin, actionLabel: 'windshield_defrost');
  /// AC off (v214 fix operate=off; v217: payload por modelo). Los de la
  /// familia C10 llevan cuerpo desnudo; el resto, el cuerpo completo.
  Future<void> acOff(String vin, String pin, {String carType = ''}) =>
      _remoteControlWithPin(
          vin: vin,
          cmdId: kCmdClimate,
          cmdContent: kBareAcOffCarTypes.contains(carType.toLowerCase())
              ? kAcOffPayloadBare
              : kAcOffPayload,
          pin: pin,
          actionLabel: 'ac_off');
  /// Clima normal PERMANENTE (cmd 170): sigue encendido hasta apagarlo con
  /// acOff. A diferencia de prepareCarNow (360), que se auto-apaga ~20 min.
  /// Mismo formato de payload que quickCool/quickHeat, con temperatura libre.
  Future<void> climateManual(String vin, String pin,
          {required bool heat, required String temperature}) =>
      _remoteControlWithPin(
          vin: vin,
          cmdId: kCmdClimate,
          cmdContent: json.encode({
            'circle': heat ? 'out' : 'in',
            'mode': heat ? 'hot' : 'cold',
            'operate': 'manual',
            'position': 'all',
            'temperature': temperature,
            'windlevel': '5',
            'wshld': '0'
          }),
          pin: pin,
          actionLabel: 'climate_manual');







  /// Establece el limite de carga. IMPORTANTE (experimental): se fuerza
  /// chargeEnable=1 con ventana 00:00-23:59 todos los dias, porque se observo
  /// que con chargeEnable=0 (valor por defecto anterior) el servidor acepta
  /// el comando pero el coche no aplica realmente el limite (el propio estado
  /// del vehiculo mostraba "isEnable": 0 tras enviarlo). Verificar con la
  /// pantalla de debug (snapshot/diff en 'config') tras usarlo.
  Future<void> setChargeLimit(String vin, String pin, int percent) async {
    Map<String, dynamic> schedule = {};
    try {
      schedule = await getChargeSchedule(vin);
    } catch (_) {}

    final cmdContent = json.encode({
      'chargeEnable': 1,
      'chargesoc': percent,
      'circulation': schedule['circulation'] ?? 0,
      'cycles': schedule['cycles'] ?? '1,2,3,4,5,6,7',
      'endtime': '23:59',
      'recharge': schedule['recharge'] ?? 0,
      'starttime': '00:00',
    });
    await _remoteControlWithPin(vin: vin, cmdId: kCmdChargePlan, cmdContent: cmdContent, pin: pin, actionLabel: 'set_charge_limit');
  }

  // -- Novedades v3.7.0: persiana, ventanillas, techo solar --
  // Nota: el B10 solo actúa realmente sobre 0/2/5/10 en la escala 0-10
  // (la nube acepta otros valores con code=0 pero el coche los ignora).
  Future<void> sunshadeOpen(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdSunshade, cmdContent: '{"value":"10"}', pin: pin, actionLabel: 'sunshade_open');
  Future<void> sunshadeClose(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdSunshade, cmdContent: '{"value":"0"}', pin: pin, actionLabel: 'sunshade_close');
  Future<void> windowsOpen(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdWindows, cmdContent: '{"value":"10"}', pin: pin, actionLabel: 'windows_open');
  Future<void> windowsClose(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: kCmdWindows, cmdContent: '{"value":"0"}', pin: pin, actionLabel: 'windows_close');
  /// Parada discreta 0/20/50/100% (#44/#36). Lanza si no es parada valida:
  /// mandar otro valor seria un OK falso, el coche lo ignora.
  Future<void> windowsToPercent(String vin, String pin, int percent) {
    final value = windowStopValue(percent);
    if (value == null) {
      throw ArgumentError.value(
          percent, 'percent', 'Solo paradas 0/20/50/100');
    }
    return _remoteControlWithPin(
        vin: vin,
        cmdId: kCmdWindows,
        cmdContent: '{"value":"$value"}',
        pin: pin,
        actionLabel: 'windows_$percent');
  }


  // -- Experimental: comando de "video" (cmd_id=290). Se sospecha que puede
  // controlar el interruptor de la grabadora de conducción en bucle (dashcam
  // nativa del B10), visto en el menu Ajustes de la propia pantalla del coche.
  // No confirmado; probar distintos valores de 'operation' con el snapshot/diff
  // de la pantalla de debug.
  Future<void> videoCommand(String vin, String pin, String operation) => _remoteControlWithPin(
      vin: vin, cmdId: '290', cmdContent: json.encode({'operation': operation}), pin: pin, actionLabel: 'video_$operation');


  // -- Experimental: ON3 / "modo acampada" (cmd_id=410).
  // No confirmado que sea realmente este modo, ni el valor exacto que espera
  // el servidor. Probar con el snapshot/diff de la pantalla de debug.
  Future<void> on3On(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: '410', cmdContent: '{"value":"1"}', pin: pin, actionLabel: 'on3_on');
  Future<void> on3Off(String vin, String pin) =>
      _remoteControlWithPin(vin: vin, cmdId: '410', cmdContent: '{"value":"0"}', pin: pin, actionLabel: 'on3_off');


  // ============================================================
  // Precondicionado (cmd_id=360 inmediato, cmd_id=361 programado).
  // El formato exacto de "datacontent" se infiere por simetria con la
  // lectura del horario (get_prepare_car_schedule), no esta 100% confirmado
  // desde el codigo fuente. Verificar sintiendo si el coche realmente
  // climatiza a la hora programada.
  // ============================================================

  Map<String, dynamic> _buildAirConditionBundle({
    required bool enable,
    required String mode, // 'hot', 'cold', 'nohotcold'
    required String temperature,
    int windlevel = 5,
  }) {
    return {
      'enable': enable,
      'mode': mode,
      'circle': mode == 'cold' ? 'in' : 'out',
      'windlevel': windlevel,
      'wshld': '0',
      // v214: la rama off tambien usa 'off' (mismo fix que acOff).
      'operate': enable ? 'manual' : 'off',

      'temperature': temperature,
      'position': 'all',
    };
  }

  /// Activa el precondicionado ahora mismo (climatizacion). El gateway lo
  /// detiene automaticamente pasados ~20 minutos, segun la documentacion
  /// de la version programada.
  Future<void> prepareCarNow(String vin, String pin, {
    required bool heat,
    required String temperature,
    bool steeringWheelHeat = false,
  }) async {
    final datacontent = <String, dynamic>{
      'air_condition': _buildAirConditionBundle(enable: true, mode: heat ? 'hot' : 'cold', temperature: temperature),
      if (steeringWheelHeat) 'steeringWheelHeatCtrl': {'enable': true, 'level': 2},
    };
    await _remoteControlWithPin(
      vin: vin, cmdId: '360', cmdContent: json.encode(datacontent), pin: pin, actionLabel: 'prepare_car_now',
    );
  }

  /// Consulta las entradas programadas de precondicionado (cmd_id=361).
  Future<List<Map<String, dynamic>>> getPrepareCarSchedule(String vin) => withTokenRetry(() async {
    final headers = _signedHeaders(vin: vin, bodyParams: {'cmdId': '361'})..addAll(_authHeaders());
    final response = await _accountClient!.post(
      Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/app/remote/ctl/getAppointment'),
      headers: headers,
      body: 'vin=${Uri.encodeComponent(vin)}&cmdId=361',
    );
    Map<String, dynamic> body;
    try {
      body = json.decode(response.body) as Map<String, dynamic>;
    } catch (_) {
      return [];
    }
    final resultCode = body['result'] ?? body['code'];
    if (response.statusCode != 200 || (resultCode != 0 && resultCode != null)) return [];
    final rawData = body['data'];
    if (rawData == null) return [];
    dynamic parsed = rawData;
    if (rawData is String) {
      try {
        parsed = json.decode(rawData);
      } catch (_) {
        return [];
      }
    }
    if (parsed is Map && parsed['controls'] is List) {
      return List<Map<String, dynamic>>.from((parsed['controls'] as List).map((e) => Map<String, dynamic>.from(e as Map)));
    }
    return [];
  });

  /// Sustituye TODAS las entradas programadas de precondicionado por la
  /// lista dada (reemplazo completo, no incremental). Pasa una lista vacia
  /// para cancelar todas.
  Future<void> setPrepareCarSchedule(String vin, String pin, List<Map<String, dynamic>> controls) async {
    final cmdContent = json.encode({'controls': controls});
    await _remoteControlWithPin(
      vin: vin, cmdId: '361', cmdContent: cmdContent, pin: pin, actionLabel: 'set_prepare_car_schedule',
    );
  }

  Future<void> cancelPrepareCarSchedule(String vin, String pin) => setPrepareCarSchedule(vin, pin, []);

  /// Construye una entrada de horario de precondicionado.
  Map<String, dynamic> buildPrepareCarEntry({
    required DateTime startTime,
    required List<int> days, // 0=domingo .. 6=sabado; vacio = una sola vez
    required bool heat,
    required String temperature,
    bool steeringWheelHeat = false,
    String? setId,
  }) {
    final dt = '${startTime.year.toString().padLeft(4, '0')}-'
        '${startTime.month.toString().padLeft(2, '0')}-'
        '${startTime.day.toString().padLeft(2, '0')} '
        '${startTime.hour.toString().padLeft(2, '0')}:'
        '${startTime.minute.toString().padLeft(2, '0')}:00';
    return {
      'datacontent': {
        'air_condition': _buildAirConditionBundle(enable: true, mode: heat ? 'hot' : 'cold', temperature: temperature),
        if (steeringWheelHeat) 'steeringWheelHeatCtrl': {'enable': true, 'level': 2},
      },
      'days': days,
      'enable': true,
      'set_id': setId ?? 'prepare_${DateTime.now().millisecondsSinceEpoch}',
      'start_time': dt,
    };
  }


  // ============================================================
  // Limite de velocidad (cmd_id=510, confirmado en models.py:
  // RemoteActionCtlSpeedLimit). Valor: velocidad en km/h como string.
  // ============================================================
  Future<void> setSpeedLimit(String vin, String pin, int kmh) => _remoteControlWithPin(
      vin: vin, cmdId: '510', cmdContent: json.encode({'value': kmh.toString()}), pin: pin, actionLabel: 'set_speed_limit');

  // ============================================================
  // Historial de mensajes de la app oficial (confirmado en client.py:
  // /carownerservice/oversea/message/v1/list y /message/v1/unread/count)
  // ============================================================
  Future<Map<String, dynamic>> getMessages(int pageNo, int pageSize) => withTokenRetry(() async {
    final bodyParams = {'pageNo': pageNo.toString(), 'pageSize': pageSize.toString()};
    final headers = _signedHeaders(bodyParams: bodyParams)..addAll(_authHeaders());
    final response = await _accountClient!.post(
      Uri.parse('$kBaseUrl/carownerservice/oversea/message/v1/list'),
      headers: headers,
      body: 'pageNo=$pageNo&pageSize=$pageSize',
    );
    final data = _parseBody(response.statusCode, response.body, 'message list');
    final list = data['data'] as Map<String, dynamic>? ?? {};
    return {
      'count': list['count'] ?? 0,
      'messages': List<Map<String, dynamic>>.from((list['list'] as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map))),
    };
  });

  Future<int> getUnreadMessageCount() => withTokenRetry(() async {
    final headers = _signedHeaders()..addAll(_authHeaders());
    final response = await _accountClient!.post(
      Uri.parse('$kBaseUrl/carownerservice/oversea/message/v1/unread/count'),
      headers: headers,
      body: '',
    );
    final data = _parseBody(response.statusCode, response.body, 'unread message count');
    return _asInt((data['data'] as Map<String, dynamic>?)?['unread']) ?? 0;
  });

  // ============================================================
  // SONDA FOTA v2: historico de mensajes + claves del vehiculo + la
  // consulta decisiva de programacion FOTA.
  //
  // Los comandos FOTA (390 descarga / 391 instalacion / 392 programacion)
  // exigen PIN + VehicleRight + un taskId que ningun endpoint conocido
  // expone. La v1 confirmo que el centro de mensajes funciona sin PIN ni
  // derechos y que la cuenta secundaria (compartida) tiene una rightList
  // SIN 390/391/392: de ahi el code 40. La cuenta propietaria no lleva
  // rightList (derechos implicitos), asi que la unica forma de saber si
  // FOTA esta abierto para ella es llamar a la consulta 392 (solo
  // lectura): es la seccion 4 de esta sonda.
  //
  // Secciones: 1) unread/count crudo. 2) TODAS las paginas de mensajes en
  // lista compacta, con JSON completo solo en los que contengan palabras
  // clave de actualizacion. 3) Claves crudas del vehicle list (bindcars +
  // sharedcars) marcando posibles campos de version. 4) getAppointment
  // cmdId=392 crudo, con lectura del code.
  // ============================================================
  Future<String> probeFotaRaw(String vin) => withTokenRetry(() async {
    if (_accountClient == null) throw Exception('Not logged in');
    final buf = StringBuffer();
    buf.writeln('SONDA FOTA v2 - historico completo + consulta 392');
    buf.writeln('Hora local: ' + DateTime.now().toIso8601String());
    buf.writeln('');

    // 1. Contador de no leidos (crudo).
    try {
      final headers = _signedHeaders()..addAll(_authHeaders());
      final r = await _accountClient!.post(
        Uri.parse('$kBaseUrl/carownerservice/oversea/message/v1/unread/count'),
        headers: headers,
        body: '',
      );
      buf.writeln('### 1. unread/count -> HTTP ' + r.statusCode.toString());
      buf.writeln(r.body);
    } catch (e) {
      buf.writeln('### 1. unread/count -> EXCEPCION: ' + e.toString());
    }
    buf.writeln('');

    // 2. Historico COMPLETO de mensajes (todas las paginas), con buscador de
    //    palabras clave FOTA. La v1 solo veia la primera pagina (20) y los
    //    avisos OTA, si los hubo, estan en las paginas antiguas. Lista
    //    compacta de una linea por mensaje; JSON completo solo en las
    //    coincidencias, para que el volcado siga siendo copiable.
    final pistaFota = RegExp('fota|ota|actualiz|update|firmware|versi|software', caseSensitive: false);
    try {
      final todos = <dynamic>[];
      for (var pagina = 1; pagina <= 5; pagina++) {
        final headers = _signedHeaders(bodyParams: {'pageNo': pagina.toString(), 'pageSize': '20'})
          ..addAll(_authHeaders());
        final r = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/message/v1/list'),
          headers: headers,
          body: 'pageNo=' + pagina.toString() + '&pageSize=20',
        );
        dynamic body;
        try {
          body = json.decode(r.body);
        } catch (_) {
          body = null;
        }
        final data = body is Map ? body['data'] : null;
        final list = data is Map ? (data as Map)['list'] : null;
        if (list is! List || list.isEmpty) break;
        todos.addAll(list);
        if (list.length < 20) break;
      }
      buf.writeln('### 2. message/list (historico completo)');
      buf.writeln('mensajes descargados: ' + todos.length.toString());
      buf.writeln('');
      var coincidencias = 0;
      for (final m in todos) {
        if (m is! Map) continue;
        final titulo = m['title']?.toString() ?? '';
        final cuerpoMsg = m['message']?.toString() ?? '';
        final ms = m['sendTime'] is num
            ? (m['sendTime'] as num).toInt()
            : int.tryParse(m['sendTime']?.toString() ?? '');
        final fecha = ms == null
            ? '?'
            : DateTime.fromMillisecondsSinceEpoch(ms).toString().substring(0, 16);
        var resumen = cuerpoMsg;
        if (resumen.length > 70) resumen = resumen.substring(0, 70) + '...';
        buf.writeln(fecha + '  [' + titulo + '] ' + resumen);
        if (pistaFota.hasMatch(titulo) || pistaFota.hasMatch(cuerpoMsg)) {
          coincidencias++;
          var js = const JsonEncoder.withIndent('  ').convert(m);
          if (js.length > 900) js = js.substring(0, 900) + '...(recortado)';
          buf.writeln('>>> COINCIDENCIA FOTA, mensaje completo:');
          buf.writeln(js);
        }
      }
      buf.writeln('');
      buf.writeln(coincidencias == 0
          ? 'Sin mensajes con pinta de FOTA/actualizacion en todo el historico.'
          : 'COINCIDENCIAS FOTA: ' + coincidencias.toString());
    } catch (e) {
      buf.writeln('### 2. message/list -> EXCEPCION: ' + e.toString());
    }
    buf.writeln('');

    // 3. Claves crudas del vehicle list, marcando las que tengan pinta de
    //    version de firmware (la clase Vehicle solo parsea 4 campos; el
    //    resto del JSON nunca se ha inspeccionado en un B10). El servidor
    //    devuelve dos listas: bindcars (propietario) y sharedcars
    //    (compartidos, con rightList recortada).
    try {
      final headers = _signedHeaders()..addAll(_authHeaders());
      final r = await _accountClient!.post(
        Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/list'),
        headers: headers,
        body: '',
      );
      buf.writeln('### 3. vehicle/list -> HTTP ' + r.statusCode.toString());
      dynamic body;
      try {
        body = json.decode(r.body);
      } catch (_) {
        body = null;
      }
      final data = body is Map ? body['data'] : null;
      final coches = <dynamic>[
        if (data is Map) ...(data['bindcars'] as List? ?? const []),
        if (data is Map) ...(data['sharedcars'] as List? ?? const []),
      ];
      if (coches.isNotEmpty && coches.first is Map) {
        final v = coches.first as Map;
        final pista = RegExp('ver|sw|soft|firm|tbox|mcu|ota|rev', caseSensitive: false);
        final claves = v.keys.map((k) => k.toString()).toList()..sort();
        buf.writeln('claves del vehiculo (' + claves.length.toString() + '):');
        for (final k in claves) {
          var valor = v[k].toString();
          if (valor.length > 60) valor = valor.substring(0, 60) + '...';
          buf.writeln('  ' + k + ' = ' + valor + (pista.hasMatch(k) ? '   <== PISTA VERSION?' : ''));
        }
      } else {
        var cuerpo = r.body;
        if (cuerpo.length > 1500) cuerpo = cuerpo.substring(0, 1500) + '...(recortado)';
        buf.writeln('estructura inesperada, cuerpo crudo:');
        buf.writeln(cuerpo);
      }
    } catch (e) {
      buf.writeln('### 3. vehicle/list -> EXCEPCION: ' + e.toString());
    }
    buf.writeln('');

    // 4. LA PRUEBA DECISIVA: consulta de programacion FOTA (getAppointment
    //    cmdId=392). Es SOLO LECTURA: consulta tareas/horarios, no ejecuta
    //    ningun comando. Con la cuenta secundaria devolvio code 40 porque
    //    la comparticion no incluye los derechos 390/391/392; con la cuenta
    //    propietaria deberia responder code 0 y, si hay una OTA programada,
    //    el taskId que exigen los comandos 390/391 apareceria aqui.
    try {
      final headers = _signedHeaders(vin: vin, bodyParams: {'cmdId': '392'})..addAll(_authHeaders());
      final r = await _accountClient!.post(
        Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/app/remote/ctl/getAppointment'),
        headers: headers,
        body: 'vin=${Uri.encodeComponent(vin)}&cmdId=392',
      );
      buf.writeln('### 4. getAppointment cmdId=392 (consulta programacion FOTA) -> HTTP ' + r.statusCode.toString());
      var cuerpo = r.body;
      if (cuerpo.length > 1500) cuerpo = cuerpo.substring(0, 1500) + '...(recortado)';
      buf.writeln(cuerpo);
      dynamic body;
      try {
        body = json.decode(r.body);
      } catch (_) {
        body = null;
      }
      if (body is Map) {
        final code = body['code'] ?? body['result'];
        if (code == 0) {
          buf.writeln('>>> code 0: la consulta FOTA responde en esta cuenta. Si data trae tareas, ahi esta el taskId.');
        } else {
          buf.writeln('>>> code ' + code.toString() + ': FOTA sigue cerrado para esta cuenta.');
        }
      }
    } catch (e) {
      buf.writeln('### 4. getAppointment cmdId=392 -> EXCEPCION: ' + e.toString());
    }

    return buf.toString();
  });


  // ============================================================
  // SONDA: derechos sin documentar (cmdIds 161/280/340/440/460).
  //
  // La rightList de la comparticion incluye estos cinco derechos que NADIE
  // del ecosistema open source tiene identificados (contexto §4). La sonda
  // LECTURA que responde code 0 aunque el comando no tenga programacion
  // (430), code 40 si faltan derechos (392 en la secundaria) y otro code si
  // el cmdId no existe. Eso la convierte en el detector perfecto: para cada
  // cmdId desconocido, getAppointment dice si el coche lo reconoce, sin
  // ejecutar nada. La respuesta decide los siguientes pasos.
  // ============================================================
  Future<String> probeDerechosRaw(String vin) => withTokenRetry(() async {
    if (_accountClient == null) throw Exception('Not logged in');
    final buf = StringBuffer();
    buf.writeln('SONDA DERECHOS v1 - cmdIds sin documentar (solo lectura, getAppointment)');
    buf.writeln('Hora local: ' + DateTime.now().toIso8601String());
    buf.writeln('');
    buf.writeln('Interpretacion: code 0 = el cmdId existe y hay derechos; '
        'code 40 = existe pero sin derechos en esta cuenta; otro = no existe consulta.');
    buf.writeln('');
    for (final cmd in ['161', '280', '340', '440', '460']) {
      try {
        final headers = _signedHeaders(vin: vin, bodyParams: {'cmdId': cmd})..addAll(_authHeaders());
        final r = await _accountClient!.post(
          Uri.parse('$kBaseUrl/carownerservice/oversea/vehicle/v1/app/remote/ctl/getAppointment'),
          headers: headers,
          body: 'vin=${Uri.encodeComponent(vin)}&cmdId=$cmd',
        );
        var cuerpo = r.body;
        if (cuerpo.length > 600) cuerpo = cuerpo.substring(0, 600) + '...(recortado)';
        buf.writeln('### cmdId ' + cmd + ' -> HTTP ' + r.statusCode.toString());
        buf.writeln(cuerpo);
      } catch (e) {
        buf.writeln('### cmdId ' + cmd + ' -> EXCEPCION: ' + e.toString());
      }
      buf.writeln('');
    }
    return buf.toString();
  });

  // ============================================================
  // SONDA: historial real de cargas desde la nube.
  //
  // Endpoint /carownerservice/charge/daily/detail/page. Es el UNICO de toda la
  // API que no lleva el segmento "oversea" y el UNICO que va en JSON en vez de
  // formulario, asi que hay que sobrescribir el Content-Type que fija
  // _baseHeaders.
  //
  // Trampa critica: pageNum y pageSize se FIRMAN como cadena y se ENVIAN como
  // entero. Si se firman como entero el HMAC no cuadra y el servidor rechaza.
  //
  // Devuelve el cuerpo CRUDO a proposito, sin interpretar. Nadie ha ejecutado
  // nunca este endpoint contra un B10 y se desconoce si chargeInEnergy viene en
  // kWh o en Wh, y si chargeGunStartTs/chargeGunEndTs son segundos o
  // milisegundos. Se decide viendo la respuesta real, no adivinando.
  // ============================================================
  /// Una sola llamada al endpoint de cargas, con los parametros dados.
  Future<String> _probeCargas(String vin, String startTime, String endTime,
      String timeZone, String etiqueta) async {
    try {
      final headers = _signedHeaders(vin: vin, bodyParams: {
        'timeZone': timeZone,
        'startTime': startTime,
        'endTime': endTime,
        'pageNum': '1',
        'pageSize': '20',
      })..addAll(_authHeaders());
      headers['Content-Type'] = 'application/json';
      final body = json.encode({
        'vin': vin,
        'timeZone': timeZone,
        'startTime': startTime,
        'endTime': endTime,
        'pageNum': 1,
        'pageSize': 20,
      });
      final r = await _accountClient!.post(
        Uri.parse('$kBaseUrl/carownerservice/charge/daily/detail/page'),
        headers: headers,
        body: body,
      );
      var cuerpo = r.body;
      if (cuerpo.length > 700) cuerpo = cuerpo.substring(0, 700) + '...';
      return '### $etiqueta\n$startTime .. $endTime  tz=$timeZone\nHTTP ${r.statusCode}  $cuerpo\n';
    } catch (e) {
      return '### $etiqueta\nEXCEPCION: $e\n';
    }
  }

  /// SONDA v2: barrido de variantes.
  ///
  /// La v1 devolvio HTTP 200 con code 0 ("Request successful") pero list=null y
  /// total=0, pese a haber una carga real dentro de la ventana. Eso descarta
  /// que falle la firma (daria codigo != 0) y deja tres sospechosos: el formato
  /// de fecha, la zona horaria, o que el B10 sencillamente no suba sus sesiones
  /// a la nube. Se prueban todos de una vez para no gastar una publicacion por
  /// hipotesis.
  Future<String> probeChargeHistoryRaw(String vin, {int days = 7}) => withTokenRetry(() async {
    if (_accountClient == null) throw Exception('Not logged in');
    String d(DateTime x) =>
        '${x.year.toString().padLeft(4, '0')}-${x.month.toString().padLeft(2, '0')}-${x.day.toString().padLeft(2, '0')}';
    String dSlash(DateTime x) =>
        '${x.year.toString().padLeft(4, '0')}/${x.month.toString().padLeft(2, '0')}/${x.day.toString().padLeft(2, '0')}';

    final hoy = DateTime.now();
    final d7 = hoy.subtract(const Duration(days: 7));
    final d30 = hoy.subtract(const Duration(days: 30));
    final d90 = hoy.subtract(const Duration(days: 90));

    final buf = StringBuffer();
    buf.writeln('SONDA v2 - barrido de variantes');
    buf.writeln('Hora local: ${hoy.toIso8601String()}');
    buf.writeln('');

    buf.write(await _probeCargas(vin, d(d7), d(hoy), 'GMT+00:00', '1. control, 7 dias, UTC'));
    buf.write(await _probeCargas(vin, d(d30), d(hoy), 'GMT+02:00', '2. 30 dias, GMT+02'));
    buf.write(await _probeCargas(vin, d(d90), d(hoy), 'GMT+02:00', '3. 90 dias, GMT+02'));
    buf.write(await _probeCargas(vin, '${d(d30)} 00:00:00', '${d(hoy)} 23:59:59',
        'GMT+02:00', '4. con hora'));
    buf.write(await _probeCargas(vin, dSlash(d30), dSlash(hoy), 'GMT+02:00', '5. barras'));
    buf.write(await _probeCargas(
        vin,
        d30.millisecondsSinceEpoch.toString(),
        hoy.millisecondsSinceEpoch.toString(),
        'GMT+02:00',
        '6. epoch en milisegundos'));
    buf.write(await _probeCargas(vin, d(d30), d(hoy), 'Europe/Madrid', '7. zona con nombre'));

    return buf.toString();
  });


  /// Establece el horario completo de carga (cmd_id=190): habilitado, limite
  /// de SOC, franja horaria y dias de la semana. A diferencia de setChargeLimit
  /// (que fuerza una ventana 24h para que el limite siempre se aplique), este
  /// metodo permite una ventana horaria real (ej. cargar solo de 00:00 a 07:00).
  ///
  /// NOTA (experimental): el formato de "cycles" (dias de la semana) se
  /// construye como lista de numeros 1-7 (1=lunes) separados por coma, igual
  /// que el valor por defecto que ya usa setChargeLimit. No esta 100%
  /// verificado contra el formato interno real; comprobar con la pantalla de
  /// debug (snapshot/diff sobre 'config') tras guardar.
  Future<void> setChargeSchedule(String vin, String pin, {
    required bool enabled,
    required int socLimit,
    required String startTime,
    required String endTime,
    required List<int> weekdays, // 1=lunes .. 7=domingo
    int circulation = 0,
    int recharge = 0,
  }) async {
    final cmdContent = json.encode({
      'chargeEnable': enabled ? 1 : 0,
      'chargesoc': socLimit,
      'circulation': circulation,
      'cycles': weekdays.join(','),
      'endtime': endTime,
      'recharge': recharge,
      'starttime': startTime,
    });
    await _remoteControlWithPin(vin: vin, cmdId: kCmdChargePlan, cmdContent: cmdContent, pin: pin, actionLabel: 'set_charge_schedule');
  }


  // -- Experimental: comando de "hotspot" (cmd_id=140). En el cliente Python
  // de referencia se envia SIN parametros (probablemente un disparador, no un
  // toggle con valor). No confirmado si controla el hotspot WiFi de pasajeros
  // o algo relacionado con mantener el TCU conectado a una red domestica -
  // podrian ser cosas totalmente distintas. Probar variantes con debug.
  Future<void> hotspotCommand(String vin, String pin, String cmdContent) => _remoteControlWithPin(
      vin: vin, cmdId: '140', cmdContent: cmdContent, pin: pin, actionLabel: 'hotspot');

  static String _generateDeviceId() {
    final rnd = Random();
    final bytes = List<int>.generate(16, (_) => rnd.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

Future<IOClient> createStaticClient() async {
  final pair = await loadClientCert();
  final securityContext = SecurityContext(withTrustedRoots: true);
  securityContext.useCertificateChainBytes(pair.cert);
  securityContext.usePrivateKeyBytes(pair.key);
  final httpClient = HttpClient(context: securityContext);
  httpClient.badCertificateCallback = (_, __, ___) => true;
  return IOClient(httpClient);
}
