// Servicio GATT de llave BLE Leapmotor (flutter_blue_plus)
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_blue_plus/flutter_blue_plus.dart' as fbp;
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
  final _rx = <int>[];

  BleKeyService(this.config);

  static final serviceUuid = fbp.Guid('0000fffe-0000-1000-8000-00805f9b34fb');
  static final charUuid = fbp.Guid('0000fff2-0000-1000-8000-00805f9b34fb');

  void _set(BleKeyState s, String msg) { state = s; status = msg; notifyListeners(); }

  Future<void> startScanAndConnect() async {
    if (fbp.FlutterBluePlus.isSupported == false) { _set(BleKeyState.idle, 'BLE no soportado'); return; }
    if (await fbp.FlutterBluePlus.adapterState.first != fbp.BluetoothAdapterState.on) {
      await fbp.FlutterBluePlus.turnOn();
    }
    _set(BleKeyState.scanning, 'Buscando el coche...');
    final wanted = config.mac.toUpperCase().replaceAll(':', '');
    _scanSub = fbp.FlutterBluePlus.scanResults.listen((results) async {
      for (final r in results) {
        final id = r.device.remoteId.str.toUpperCase().replaceAll(':', '');
        final match = wanted.isNotEmpty
            ? id == wanted
            : r.advertisementData.serviceUuids.contains(serviceUuid);
        if (match) {
          await _scanSub?.cancel();
          await fbp.FlutterBluePlus.stopScan();
          await _connect(r.device);
          break;
        }
      }
    });
    await fbp.FlutterBluePlus.startScan(timeout: const Duration(seconds: 20));
  }

  Future<void> _connect(fbp.BluetoothDevice d) async {
    _set(BleKeyState.connecting, 'Conectando ${d.remoteId.str}...');
    try {
      await d.connect(timeout: const Duration(seconds: 15), mtu: 185);
    } catch (_) {
      await d.connect(timeout: const Duration(seconds: 15));
      await d.requestMtu(185);
    }
    device = d;
    d.connectionState.listen((s) {
      if (s == fbp.BluetoothConnectionState.disconnected) { _set(BleKeyState.idle, 'Desconectado'); _cleanup(); }
    });
    final services = await d.discoverServices();
    fbp.BluetoothCharacteristic? ch;
    for (final svc in services) {
      if (svc.serviceUuid == serviceUuid) {
        for (final c in svc.characteristics) { if (c.characteristicUuid == charUuid) { ch = c; break; } }
      }
    }
    if (ch == null) { _set(BleKeyState.idle, 'Servicio BLE no encontrado'); await d.disconnect(); return; }
    await ch.setNotifyValue(true);
    _notifSub = ch.onValueReceived.listen(_onData);
    await _authenticate(ch);
  }

  Future<void> _authenticate(fbp.BluetoothCharacteristic ch) async {
    _set(BleKeyState.authenticating, 'Autenticando...');
    try {
      certificate = BleKeyCertificate(vin: config.vin, keyType: config.keyType, ecdhPublicKey: config.ecdhPublicKey, passwordCard: config.passwordCard, plainText: config.plainText);
      final shared = proto.agree(certificate!);
      final sid = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      session = proto.createSession(certificate!, config.vin, sid, shared);
      _activeChar = ch;
      final frame = _buildAuthFrame(session!, certificate!, config);
      for (final c in proto.chunk(frame, 160)) { await ch.write(c.toList(), withoutResponse: false); }
    } catch (ex) {
      _set(BleKeyState.idle, 'Error autenticacion: $ex');
    }
  }

  fbp.BluetoothCharacteristic? _activeChar;

  Uint8List _buildAuthFrame(BleKeySession s, BleKeyCertificate cert, BleKeyConfig cfg) {
    final epoch = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final fields = cert.plainText.isNotEmpty ? cert.plainText : '${cfg.accountId};${cfg.deviceId}';
    final settings = 'v${cfg.protocolMinor};1'; // profile basico; ajustar con BlePassiveConfiguration en iteracion
    final text = utf8.encode('$epoch;$fields;$settings');
    final sig = base64Decode(cfg.signResult);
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

  Uint8List _crypt(BleKeySession s, Uint8List data) => proto.aesForSession(s, data, true);

  void _onData(List<int> data) {
    _rx.addAll(data);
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
      _handleFrame(type, frame.sublist(lenOffset + lenSize));
    }
  }

  void _handleFrame(int type, Uint8List payload) {
    if (type == BleFrame.typeEncrypted && session != null) {
      final plain = _crypt(session!, base64Decode(utf8.decode(payload)));
      final text = utf8.decode(plain, allowMalformed: true);
      final parts = text.split(';');
      if (parts.isNotEmpty && parts[0] == '0') {
        _set(BleKeyState.ready, 'Autenticada');
      } else if (parts.isNotEmpty && parts[0] == '1' && parts.length > 1) {
        config.reconnectCredential = parts[1];
      } else if (parts.isNotEmpty && parts[0] == '2') {
        status = 'Comando ${parts.length > 1 ? parts[1] : "?"} -> ${parts.length > 2 ? parts[2] : "?"}';
        notifyListeners();
      }
    } else if (type == BleFrame.typeEvent) {
      final ev = proto.parseEvent(Uint8List.fromList([0xAA, 0xAC] + payload.toList()));
      if (ev['type'] == 1) { status = 'Rechazada (codigo ${ev['resultCode']})'; notifyListeners(); }
      if (ev['type'] == 2) { status = ev['trigger'] == 1 ? 'Accion confirmada por el coche' : 'Accion enviada'; notifyListeners(); }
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

  void _cleanup() { _notifSub?.cancel(); _scanSub?.cancel(); _rx.clear(); session = null; _activeChar = null; }
  Future<void> disconnect() async { await device?.disconnect(); _cleanup(); _set(BleKeyState.idle, 'Desconectado'); }
  @override
  void dispose() { _cleanup(); super.dispose(); }
}
