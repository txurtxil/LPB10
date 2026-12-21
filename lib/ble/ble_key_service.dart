// Servicio GATT de llave BLE Leapmotor (flutter_blue_plus)
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'package:flutter_blue_plus/flutter_blue_plus.dart' as fbp;
import 'dart:math';
import '../car_log_bridge.dart';
import 'ble_key_protocol.dart';

class BleKeyConfig {
  String mac;
  String vin;
  int keyType; // 1 = SM2, 2 = EC
  String ecdhPublicKey;
  String passwordCard;
  String signResult;
  String plainText;
  String accountId;
  String deviceId;
  int protocolMinor;
  String reconnectCredential;
  BleKeyConfig({this.mac = '', this.vin = '', this.keyType = 2, this.ecdhPublicKey = '', this.passwordCard = '', this.signResult = '', this.plainText = '', this.accountId = '', this.deviceId = '', this.protocolMinor = 8, this.reconnectCredential = ''});
}

enum BleKeyState { idle, scanning, connecting, authenticating, ready, busy }

class BleKeyService extends ChangeNotifier {
  final BleKeyProtocol proto = BleKeyProtocol();
  BleKeyConfig config;
  BleKeyState state = BleKeyState.idle;
  String status = 'Inactiva';
  BleKeySession? session;
  BleKeyCertificate? certificate;
  fbp.BluetoothDevice? device;
  StreamSubscription<List<int>>? _notifSub;
  StreamSubscription<List<fbp.ScanResult>>? _scanSub;
  StreamSubscription<fbp.BluetoothConnectionState>? _connSub;
  final _rx = <int>[];
  Timer? _authTimer;
  String _lastFrame = 'ninguno';
  int? _lastRejectCode;
  final BleSingleFlight _flight = BleSingleFlight();

  BleKeyService(this.config);

  static final serviceUuid = fbp.Guid('0000fffe-0000-1000-8000-00805f9b34fb');
  static final charUuid = fbp.Guid('0000fff2-0000-1000-8000-00805f9b34fb');

  final List<String> logLines = [];
  void Function(String credential)? onReconnectCredential;
  void _log(String msg) {
    // MAC enmascarada en origen y dedupe de lineas consecutivas:
    // el usuario pega el log entero y el mismo error no va 11 veces.
    final line = 'BLE ${BleKeyProtocol.maskMacsIn(msg)}';
    if (logLines.isNotEmpty && logLines.last == line) return;
    logLines.add(line);
    if (logLines.length > 80) logLines.removeAt(0);
    CarLogBridge.log(line);
  }
  void _set(BleKeyState s, String msg) {
    // Estado tambien enmascarado (beta.68): antes el log salia limpio
    // pero la tarjeta Estado ensenaba la MAC completa.
    state = s; status = BleKeyProtocol.maskMacsIn(msg); _log(msg);
    if (s == BleKeyState.idle) _flight.release();
    notifyListeners();
  }

  Future<void> startScanAndConnect() async {
    if (config.ecdhPublicKey.isEmpty || config.passwordCard.isEmpty || config.signResult.isEmpty || config.plainText.isEmpty) {
      _set(BleKeyState.idle, 'Falta certificado: pulsa Obtener de la nube primero'); return;
    }
    if (config.accountId.isEmpty || config.deviceId.isEmpty) {
      _set(BleKeyState.idle, 'Faltan accountId/deviceId del certificado'); return;
    }
    if (config.accountId.trim().length < 10) {
      _set(BleKeyState.idle, 'accountId corto (uid sesion vieja, len=${config.accountId.trim().length}): pulsa Obtener de la nube para relogin v2 una vez y capturar el accountId largo'); return;
    }
    if (!_flight.tryAcquire()) { _log('Conectar ignorado: ya hay scan/connect/auth en curso'); return; }
    try {
      if (fbp.FlutterBluePlus.isSupported == false) { _set(BleKeyState.idle, 'BLE no soportado'); return; }
      if (await fbp.FlutterBluePlus.adapterState.first != fbp.BluetoothAdapterState.on) {
        await fbp.FlutterBluePlus.turnOn();
      }
      await _scanAndConnect();
    } catch (ex) {
      _set(BleKeyState.idle, 'Error scan/conexion: $ex');
    }
  }

  // Beta.68: startScan() de flutter_blue_plus devuelve al ARRANCAR el
  // scan, no al terminar. El codigo anterior declaraba "no se vio en
  // 20 s" al instante, soltaba el single-flight y dejaba la suscripcion
  // viva: cada Conectar apilaba scans zombi y Android estrangula el
  // scan tras varios arranques seguidos. Ahora se espera de verdad
  // (45 s), se cancela suscripcion y scan antes y despues, el scan va
  // amplio sin filtro nativo y la MAC conocida es senal, no filtro.
  Future<void> _scanAndConnect() async {
    _set(BleKeyState.scanning, 'Buscando el coche (45 s)...');
    await _scanSub?.cancel(); _scanSub = null;
    await fbp.FlutterBluePlus.stopScan();
    final wanted = BleKeyProtocol.normalizeMac(config.mac);
    final found = Completer<fbp.ScanResult?>();
    final anuncios = <String>{};
    final candidatos = <String>{};
    fbp.ScanResult? mejorNoMac;
    Timer? gracia;
    void completar(fbp.ScanResult? r) { if (!found.isCompleted) found.complete(r); }
    _scanSub = fbp.FlutterBluePlus.scanResults.listen((results) {
      for (final r in results) {
        final id = BleKeyProtocol.normalizeMac(r.device.remoteId.str);
        if (id.isNotEmpty) anuncios.add(id);
        final reason = BleKeyProtocol.scanCandidateReason(
            remoteId: r.device.remoteId.str, wantedMac: config.mac,
            serviceUuids: r.advertisementData.serviceUuids.map((g) => g.str));
        if (reason.isEmpty) continue;
        if (candidatos.add(id)) {
          final minor = BleKeyProtocol.advertisedProtocolMinor(
              r.advertisementData.serviceUuids.map((g) => g.str));
          _log('candidato ${BleKeyProtocol.maskMac(id)} motivo=$reason rssi=${r.rssi} minor=${minor ?? -1} connectable=${r.advertisementData.connectable} msd=${r.advertisementData.manufacturerData.keys.toList()}');
        }
        if (reason == 'mac' || wanted.isEmpty) { completar(r); return; }
        // Candidato Leapmotor con otra MAC: puede ser otro coche o la
        // direccion rotada del nuestro. Gracia de 6 s por si aparece la
        // MAC conocida; si no, se prueba el de mejor RSSI.
        if (mejorNoMac == null || r.rssi > mejorNoMac!.rssi) mejorNoMac = r;
        gracia ??= Timer(const Duration(seconds: 6), () => completar(mejorNoMac));
      }
    }, onError: (Object ex) {
      _log('error scan: $ex');
      completar(null);
    });
    fbp.ScanResult? hit;
    try {
      await fbp.FlutterBluePlus.startScan(
          timeout: const Duration(seconds: 45),
          androidScanMode: fbp.AndroidScanMode.lowLatency,
          oneByOne: true);
      hit = await found.future.timeout(const Duration(seconds: 45),
          onTimeout: () => null);
    } catch (ex) {
      _log('error scan: $ex');
    } finally {
      gracia?.cancel();
      await _scanSub?.cancel(); _scanSub = null;
      await fbp.FlutterBluePlus.stopScan();
    }
    _log('scan fin anuncios=${anuncios.length} candidatos=${candidatos.length} hit=${hit != null}');
    if (hit != null) {
      final minor = BleKeyProtocol.advertisedProtocolMinor(
          hit.advertisementData.serviceUuids.map((g) => g.str));
      if (minor != null) config.protocolMinor = minor;
      _log('coche visto rssi=${hit.rssi} minor=${config.protocolMinor}');
      await _connect(hit.device);
      return;
    }
    if (wanted.isNotEmpty) {
      // Fallback: conexion directa a la MAC conocida, una vez.
      final macFmt = [for (var i = 0; i < 12; i += 2) wanted.substring(i, i + 2)].join(':');
      _log('scan sin coche: conexion directa a ${BleKeyProtocol.maskMac(wanted)}');
      await _connect(fbp.BluetoothDevice.fromId(macFmt));
      return;
    }
    _set(BleKeyState.idle, 'No se vio el coche en 45 s (MAC sin fijar)');
  }

  Future<void> _connect(fbp.BluetoothDevice d) async {
    _set(BleKeyState.connecting, 'Conectando ${BleKeyProtocol.maskMac(d.remoteId.str)}...');
    try {
      await d.connect(timeout: const Duration(seconds: 15), mtu: 185);
    } catch (_) {
      try {
        await d.connect(timeout: const Duration(seconds: 15));
        await d.requestMtu(185);
      } catch (ex) {
        _set(BleKeyState.idle, 'Conexion BLE fallo (${BleKeyProtocol.maskMac(d.remoteId.str)}): $ex');
        return;
      }
    }
    device = d;
    await _connSub?.cancel();
    _connSub = d.connectionState.listen((s) {
      if (s == fbp.BluetoothConnectionState.disconnected) { _set(BleKeyState.idle, 'Desconectado'); _cleanup(); }
    });
    final services = await d.discoverServices();
    fbp.BluetoothCharacteristic? ch;
    for (final svc in services) {
      if (svc.serviceUuid == serviceUuid) {
        for (final c in svc.characteristics) { if (c.characteristicUuid == charUuid) { ch = c; break; } }
      }
    }
    if (ch == null) { _set(BleKeyState.idle, 'Servicio BLE no encontrado en ${BleKeyProtocol.maskMac(d.remoteId.str)}'); await d.disconnect(); return; }
    _log('gatt mtu=${d.mtuNow} servicios=${services.length} props write=${ch.properties.write} writeNoResp=${ch.properties.writeWithoutResponse} notify=${ch.properties.notify} indicate=${ch.properties.indicate}');
    final notifyOk = await ch.setNotifyValue(true);
    _log('gatt notify CCCD ok=$notifyOk');
    _notifSub = ch.onValueReceived.listen(_onData);
    await _authenticate(ch);
  }

  Future<void> _authenticate(fbp.BluetoothCharacteristic ch) async {
    _set(BleKeyState.authenticating, 'Autenticando...');
    try {
      certificate = BleKeyCertificate(vin: config.vin, keyType: config.keyType, ecdhPublicKey: config.ecdhPublicKey, passwordCard: config.passwordCard, plainText: config.plainText);
      final shared = proto.agree(certificate!);
      final sid = Random.secure().nextInt(0x7fffffff);
      session = proto.createSession(certificate!, config.vin, sid, shared);
      _activeChar = ch;
      final frame = _buildAuthFrame(session!, certificate!, config);
      _log('auth frame ${frame.length}B minor=${config.protocolMinor} keyType=${config.keyType}');
      final ptFields = config.plainText.split(';');
      final vacios = [for (var i = 0; i < ptFields.length; i++) if (ptFields[i].isEmpty) i];
      final devAuth = BleKeyProtocol.authDeviceId(config.deviceId);
      final matchMask = (ptFields.length > 1 && ptFields[1] == config.accountId ? 1 : 0) | (ptFields.length > 2 && ptFields[2] == devAuth ? 2 : 0);
      _log('auth diag campos=${ptFields.length} vacios=$vacios lens=${ptFields.map((f) => f.length).toList()} matchMask=$matchMask accountLen=${config.accountId.length} devAuthLen=${devAuth.length} devAuthAndroid=${devAuth.startsWith('android_')} signLen=${config.signResult.length} signBytes=${BleKeyProtocol.decodeBleBase64('signResult', config.signResult).length} cardLen=${config.passwordCard.length} flags=${BleKeyProtocol.authFlagsFor(config.protocolMinor)} epoch=${DateTime.now().millisecondsSinceEpoch ~/ 1000} pt4deltaDias=${ptFields.length > 4 ? ((int.tryParse(ptFields[4]) ?? 0) ~/ 1000 - DateTime.now().millisecondsSinceEpoch ~/ 1000) ~/ 86400 : -1}');
      final chunks = proto.chunk(frame, 160);
      _log('gatt tx auth chunks=${chunks.length} tamanos=${chunks.map((c) => c.length).toList()} writeConRespuesta=true');
      for (final c in chunks) { await ch.write(c.toList(), withoutResponse: false); }
      _set(BleKeyState.authenticating, 'Auth enviada, esperando respuesta del coche...');
      _authTimer?.cancel();
      _authTimer = Timer(const Duration(seconds: 15), () {
        if (state == BleKeyState.authenticating) {
          _set(BleKeyState.idle, 'Sin respuesta de autenticacion en 15 s (ultimo frame: $_lastFrame)');
        }
      });
    } catch (ex) {
      _set(BleKeyState.idle, 'Error autenticacion: $ex');
    }
  }

  fbp.BluetoothCharacteristic? _activeChar;

  Uint8List _buildAuthFrame(BleKeySession s, BleKeyCertificate cert, BleKeyConfig cfg) {
    final epoch = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final text = utf8.encode(BleKeyProtocol.buildAuthText(epoch: epoch, plainText: cert.plainText, accountId: cfg.accountId, deviceId: cfg.deviceId, protocolMinor: cfg.protocolMinor));
    final sig = BleKeyProtocol.decodeBleBase64('signResult', cfg.signResult);
    final plain = Uint8List(4 + text.length + sig.length)
      ..buffer.asByteData().setInt32(0, text.length, Endian.little);
    plain.setRange(4, 4 + text.length, text);
    plain.setRange(4 + text.length, plain.length, sig);
    final enc = _crypt(s, plain);
    final b64 = base64Encode(enc);
    final payload = Uint8List(4 + 65 + b64.length + 2)
      ..buffer.asByteData().setInt32(0, s.sessionId, Endian.little);
    payload.setRange(4, 69, s.publicKey);
    payload.setRange(69, 69 + b64.length, utf8.encode(b64));
    payload[69 + b64.length] = 1; payload[70 + b64.length] = 9;
    final frame = Uint8List(4 + payload.length);
    frame[0] = 0xAA; frame[1] = BleFrame.typeAuth;
    frame.buffer.asByteData().setInt16(2, payload.length, Endian.little);
    frame.setRange(4, frame.length, payload);
    return frame;
  }

  Uint8List _crypt(BleKeySession s, Uint8List data, [bool encrypt = true]) => proto.aesForSession(s, data, encrypt);

  void _onData(List<int> data) {
    _rx.addAll(data);
    while (_rx.isNotEmpty && _rx[0] != 0xAA) { _rx.removeAt(0); }
    while (_rx.length >= 2 && _rx[0] == 0xAA) {
      final type = _rx[1];
      final headerSize = type == BleFrame.typeEvent ? 10 : (type == BleFrame.typeEncrypted ? 6 : 4);
      final lenOffset = type == BleFrame.typeEvent ? 6 : 2;
      final lenSize = headerSize == 4 ? 2 : 4;
      if (_rx.length < lenOffset + lenSize) return;
      final bd = ByteData.sublistView(Uint8List.fromList(_rx));
      final len = lenSize == 2 ? bd.getInt16(lenOffset, Endian.little) : bd.getInt32(lenOffset, Endian.little);
      if (_rx.length < lenOffset + lenSize + len) return;
      final frame = Uint8List.fromList(_rx.sublist(0, lenOffset + lenSize + len));
      _rx.removeRange(0, frame.length);
      _lastFrame = '0x${type.toRadixString(16)} len=$len';
      _log('frame tipo=0x${type.toRadixString(16)} len=$len');
      _handleFrame(type, frame);
    }
  }

  void _handleFrame(int type, Uint8List frame) {
    if (type == BleFrame.typeEncrypted && session != null) {
      final payload = frame.sublist(6);
      final plain = _crypt(session!, BleKeyProtocol.decodeBleBase64('respuestaCoche', utf8.decode(payload).trim()), false);
      final text = utf8.decode(plain, allowMalformed: true);
      final parts = text.split(';');
      if (parts.length > 1 && parts[0] == '0' && parts[1].isNotEmpty) {
        _authTimer?.cancel();
        _set(BleKeyState.ready, 'Autenticada');
      } else if (parts.isNotEmpty && parts[0] == '1' && parts.length > 1) {
        config.reconnectCredential = parts[1];
        _log('credencial reconexion recibida (${parts[1].length} chars)');
        onReconnectCredential?.call(parts[1]);
      } else if (parts.isNotEmpty && parts[0] == '2') {
        status = 'Comando ${parts.length > 1 ? parts[1] : "?"} -> ${parts.length > 2 ? parts[2] : "?"}';
        notifyListeners();
      }
    } else if (type == BleFrame.typeEvent) {
      final ev = proto.parseEvent(frame);
      _log('evento 0xac subtipo=${ev['subtype']} payloadLen=${frame.length - 10}');
      if (ev['type'] == 1) {
        final code = ev['resultCode']!;
        final label = BleKeyProtocol.resultCodeLabel(code);
        if (state == BleKeyState.authenticating || state == BleKeyState.busy) {
          _authTimer?.cancel();
          _lastRejectCode = code;
          _set(BleKeyState.idle, 'Rechazada por el coche (codigo $code: $label)');
        } else if (_lastRejectCode == code) {
          _log('evento rechazo duplicado codigo=$code, ignorado');
        } else {
          _lastRejectCode = code;
          status = 'Rechazada (codigo $code: $label)';
          notifyListeners();
        }
      } else if (ev['type'] == 2) {
        _log('evento accion trigger=${ev['trigger']} action=${ev['action']}');
        status = ev['trigger'] == 1 ? 'Accion confirmada por el coche' : 'Accion enviada';
        notifyListeners();
      } else {
        _log('evento 0xac subtipo desconocido=${ev['subtype']}, ignorado');
      }
    }
  }

  Future<void> _sendCommand(int cmd) async {
    final ch = _activeChar; final s = session;
    if (ch == null || s == null) return;
    _set(BleKeyState.busy, 'Enviando comando $cmd...');
    final epoch = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final body = Uint8List(9)
      ..buffer.asByteData().setInt64(0, epoch, Endian.little);
    body[8] = cmd;
    final withCrc = Uint8List(10);
    withCrc.setRange(1, 10, body);
    withCrc[0] = BleKeyProtocol.crc8(body);
    final enc = _crypt(s, withCrc);
    final b64 = utf8.encode(base64Encode(enc));
    final frame = Uint8List(6 + b64.length);
    frame[0] = 0xAA; frame[1] = BleFrame.typeEncrypted;
    frame.buffer.asByteData().setInt32(2, b64.length, Endian.little);
    frame.setRange(6, frame.length, b64);
    for (final c in proto.chunk(frame, 160)) { await ch.write(c.toList(), withoutResponse: false); }
    _set(BleKeyState.ready, 'Comando $cmd enviado');
  }

  Future<void> unlock() => _sendCommand(BleCommand.unlock);
  Future<void> lock() => _sendCommand(BleCommand.lock);

  void _cleanup() { _authTimer?.cancel(); _notifSub?.cancel(); _scanSub?.cancel(); _scanSub = null; _connSub?.cancel(); _connSub = null; _rx.clear(); session = null; _activeChar = null; }
  Future<void> disconnect() async { await device?.disconnect(); _cleanup(); _set(BleKeyState.idle, 'Desconectado'); }
  @override
  void dispose() { _cleanup(); super.dispose(); }
}
