// Pantalla de configuracion de la llave BLE Leapmotor (developer-mode)
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../car_bt_bridge.dart';
import '../leapmotor_engine.dart';
import 'ble_key_provision.dart';
import 'ble_key_protocol.dart';
import 'ble_key_service.dart';

class BleKeyScreen extends StatefulWidget {
  final LeapmotorApiClient? client;
  final String? vinDefault;
  const BleKeyScreen({super.key, this.client, this.vinDefault});
  @override
  State<BleKeyScreen> createState() => _BleKeyScreenState();
}

class _BleKeyScreenState extends State<BleKeyScreen> {
  late BleKeyService svc;
  final _mac = TextEditingController();
  final _vin = TextEditingController();
  final _pub = TextEditingController();
  final _card = TextEditingController();
  final _sign = TextEditingController();
  final _plain = TextEditingController();
  final _acc = TextEditingController();
  final _dev = TextEditingController();
  bool _sm2 = false;
  bool _showSecrets = false; // beta.54: ocultos por defecto (capturas)
  bool _cloudBusy = false;
  String _cloudError = '';

  static const _k = ['ble_mac','ble_vin','ble_pub','ble_card','ble_sign','ble_plain','ble_acc','ble_dev','ble_sm2'];
  static const _secure = FlutterSecureStorage();
  // Material de llave solo en almacenamiento seguro, nunca en prefs en claro.
  static const _secretIdx = [2, 3, 4, 5];

  @override
  void initState() {
    super.initState();
    svc = BleKeyService(BleKeyConfig());
    _load();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    final secrets = <int, String>{};
    for (final i in _secretIdx) {
      secrets[i] = await _secure.read(key: _k[i]) ?? p.getString(_k[i]) ?? '';
      if ((p.getString(_k[i]) ?? '').isNotEmpty) await p.remove(_k[i]); // migracion: fuera de prefs
    }
    svc.onReconnectCredential = (cred) => _secure.write(key: 'ble_reconnect', value: cred);
    svc.config.reconnectCredential = await _secure.read(key: 'ble_reconnect') ?? '';
    // beta.62: ble_acc guardaba el uid corto de la sesion vieja
    // (accountLen=6, codigo 9 en coche). Manda el accountId v2
    // largo de secure storage; sin el, queda vacio y Conectar
    // pide relogin v2 en vez de usar el uid en silencio.
    final v2acct = await widget.client?.bleV2AccountId() ?? '';
    if (!mounted) return;
    setState(() {
      _mac.text = p.getString(_k[0]) ?? '';
      _vin.text = p.getString(_k[1]) ?? '';
      _pub.text = secrets[2] ?? '';
      _card.text = secrets[3] ?? '';
      _sign.text = secrets[4] ?? '';
      _plain.text = secrets[5] ?? '';
      _acc.text = BleKeyProtocol.authAccountId(p.getString(_k[6]) ?? '', v2acct);
      _dev.text = bleDeviceIdOficial(p.getString(_k[7]) ?? widget.client?.deviceId ?? '');
      _sm2 = p.getBool(_k[8]) ?? false;
      if (_vin.text.isEmpty && widget.vinDefault != null && widget.vinDefault!.isNotEmpty) {
        _vin.text = widget.vinDefault!;
      }
      _apply();
    });
  }

  void _apply() {
    svc.config
      ..mac = _mac.text.trim()
      ..vin = _vin.text.trim()
      ..ecdhPublicKey = _pub.text.trim()
      ..passwordCard = _card.text.trim()
      ..signResult = _sign.text.trim()
      ..plainText = _plain.text.trim()
      ..accountId = _acc.text.trim()
      ..deviceId = _dev.text.trim()
      ..keyType = _sm2 ? 1 : 2;
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_k[0], _mac.text.trim());
    await p.setString(_k[1], _vin.text.trim());
    await _secure.write(key: _k[2], value: _pub.text.trim());
    await _secure.write(key: _k[3], value: _card.text.trim());
    await _secure.write(key: _k[4], value: _sign.text.trim());
    await _secure.write(key: _k[5], value: _plain.text.trim());
    // Beta.65: nunca borrar un ble_acc largo guardado con vacio/corto.
    if (_acc.text.trim().length >= 10) {
      await p.setString(_k[6], _acc.text.trim());
    }
    await p.setString(_k[7], _dev.text.trim());
    await p.setBool(_k[8], _sm2);
  }

  Widget _f(TextEditingController c, String label,
          {int maxLines = 1, bool sensible = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: TextField(
          controller: c,
          // obscureText exige maxLines=1; al mostrar se respeta el pedido.
          maxLines: (sensible && !_showSecrets) ? 1 : maxLines,
          obscureText: sensible && !_showSecrets,
      decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
          onChanged: (_) { _apply(); _save(); },
        ),
      );

  Future<(String, String)?> _askCredentials() async {
    final em = TextEditingController();
    final pw = TextEditingController();
    var verPw = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Captura sesion v2 (signParam + cert)'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: em,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.none,
              onChanged: (_) => setLocal(() {}),
              decoration: InputDecoration(
                labelText: 'Email Leapmotor',
                helperText: em.text.trim().isEmpty
                    ? null
                    : 'Se enviara: ' + bleEmailEnmascarado(em.text),
              ),
            ),
            TextField(
              controller: pw,
              obscureText: !verPw,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.none,
              onChanged: (_) => setLocal(() {}),
              decoration: InputDecoration(
                labelText: 'Contrasena',
                helperText: pw.text.isEmpty
                    ? 'Un solo intento: no reintentes en bucle'
                    : 'Longitud: ' + pw.text.length.toString() + ' caracteres',
                suffixIcon: IconButton(
                  icon: Icon(verPw ? Icons.visibility_off : Icons.visibility),
                  tooltip: verPw ? 'Ocultar contrasena' : 'Mostrar contrasena',
                  onPressed: () => setLocal(() => verPw = !verPw),
                ),
              ),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Capturar')),
          ],
        ),
      ),
    );
    if (ok != true) return null;
    return (em.text.trim(), pw.text);
  }

  Future<void> _fetchFromCloud() async {
    final c = widget.client;
    final vin = _vin.text.trim();
    if (c == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Requiere sesion iniciada en la app')));
      return;
    }
    if (vin.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Escribe el VIN primero')));
      return;
    }
    // Beta.66: con material + account largo + deviceId ya guardados,
    // Obtener no hace falta y un fallo de nube no debe bloquear
    // Conectar junto al coche.
    if (_pub.text.trim().isNotEmpty && _card.text.trim().isNotEmpty &&
        _sign.text.trim().isNotEmpty && _acc.text.trim().length >= 10 &&
        _dev.text.trim().isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Ya tienes material y accountId: Conectar junto al coche, Obtener no hace falta')));
      return;
    }
    setState(() { _cloudBusy = true; _cloudError = ''; });
    final errores = <String>[];
    BleCertData? cert;
    try {
      // Orden beta.50: legacy con sesion vieja primero, sin esperar al
      // v2login ni pedir credenciales. Si el JWT v2 caduco (TTL 7200 s)
      // y hay refreshToken, refresco silencioso una vez antes: restaura
      // getCarRoute y la firma combinada del gateway legacy.
      if (await c.bleV2TokenCaducado()) {
        await c.refreshV2Once(vin);
      }
      try {
        cert = await c.fetchBleCertificateLegacy(vin);
      } catch (e) {
        errores.add('legacy: $e');
      }
      // dk solo si legacy no provisiono.
      if (cert == null && await c.bleV2Ready()) {
        try {
          cert = await c.fetchBleCertificateDk(vin);
        } catch (e) {
          errores.add('dk: $e');
          final code = e is LeapmotorApiException ? e.statusCode : -999;
          if (bleEsFalloTokenV2(code) && await c.refreshV2Once(vin)) {
            try {
              cert = await c.fetchBleCertificateDk(vin);
            } catch (e2) {
              errores.add('dk tras refresh: $e2');
            }
          }
        }
      }
      // Beta.63: legacy puede provisionar sin v2login y entonces el
      // accountId largo nunca se captura (campo vacio tras 11
      // Obtener). Si falta, un solo Obtener pide credenciales para
      // capturarlo aunque ya haya certificado.
      if (cert != null &&
          BleKeyProtocol.authAccountId(_acc.text, await c.bleV2AccountId()).isEmpty) {
        if (mounted) setState(() => _cloudBusy = false);
        final creds = await _askCredentials();
        if (creds == null) {
          setState(() => _cloudError =
              'Material obtenido pero falta accountId largo: sin el no se puede autenticar. '
              'Pulsa Obtener e introduce credenciales una vez (ojo, un solo intento). Diag: ' +
              c.bleAcctDiag);
          return;
        }
        setState(() => _cloudBusy = true);
        await c.captureV2SignParam(creds.$1, creds.$2);
        if (BleKeyProtocol.authAccountId(_acc.text, await c.bleV2AccountId()).isEmpty) {
          setState(() => _cloudError =
              'v2login hecho pero sigue sin accountId largo. Diag: ' + c.bleAcctDiag +
              ' | ' + c.bleDiag);
          return;
        }
      }
      // Credenciales una sola vez y solo si nada provisiono: relogin
      // v2 y reintento dk una vez. Cancelar deja el error completo.
      if (cert == null) {
        if (mounted) setState(() => _cloudBusy = false);
        final creds = await _askCredentials();
        if (creds == null) {
          setState(() => _cloudError =
              errores.join('\n') + '\nCredenciales no introducidas: sin relogin v2 no se reintentan legacy-gateway ni dk con token fresco. Diag: ' + c.bleDiag);
          return;
        }
        setState(() => _cloudBusy = true);
        final diag = await c.captureV2SignParam(creds.$1, creds.$2);
        if (!(await c.bleV2Ready())) {
          setState(() => _cloudError =
              errores.join('\n') + '\nv2login fallo: ' + diag);
          return;
        }
        // Token fresco: reintentar legacy (gateway firma combinada
        // con v2: en beta.50 cayo 302002004 antes del relogin y no
        // se reintento) y despues dk, una vez cada una.
        try {
          cert = await c.fetchBleCertificateLegacy(vin);
        } catch (e) {
          errores.add('legacy tras relogin: $e');
        }
        if (cert == null) {
          cert = await c.fetchBleCertificateDk(vin);
        }
      }
      // commonConfig best-effort: solo MAC/version, no bloquea.
      final meta = await c.getBleMetadataOptional(vin);
      final v2acct = await c.bleV2AccountId();
      final incoherente = BleKeyProtocol.bleSetIncoherente(
          ecdhPublicKey: cert.ecdhPublicKey, keyType: cert.keyType,
          passwordCard: cert.passwordCard, plainText: cert.plainText,
          signResult: cert.signResult);
      if (incoherente.isNotEmpty) {
        setState(() => _cloudError =
            'Set de la nube incoherente en $incoherente: se conserva el material guardado, no se sobrescribe. Diag: ' + c.bleDiag);
        return;
      }
      setState(() {
        if (meta != null && meta.mac.isNotEmpty) _mac.text = meta.mac;
        _pub.text = cert!.ecdhPublicKey;
        _card.text = cert.passwordCard;
        _sign.text = cert.signResult;
        _plain.text = cert.plainText;
        _sm2 = cert.keyType == 1;
        _acc.text = BleKeyProtocol.authAccountId(_acc.text, v2acct);
        _dev.text = bleDeviceIdOficial(_dev.text.isEmpty ? c.deviceId : _dev.text);
        _cloudError = meta == null
            ? 'Certificado obtenido; commonConfig no dio MAC (opcional en scan). Diag: ' + c.bleDiag
            : '';
      });
      _apply();
      // Beta.64: exito exige material + account largo + deviceId.
      // Sin eso, error accionable, nunca 'Datos obtenidos' falso
      // (beta.63: snackbar de exito con accountId vacio).
      final falta = <String>[
        if (_pub.text.trim().isEmpty) 'ecdhPublicKey',
        if (_card.text.trim().isEmpty) 'passwordCard',
        if (_sign.text.trim().isEmpty) 'signResult',
        if (_acc.text.trim().length < 10) 'accountIdLargo',
        if (_dev.text.trim().isEmpty) 'deviceId',
      ];
      if (falta.isNotEmpty) {
        setState(() => _cloudError =
            'Faltan ' + falta.join(', ') + ' tras Obtener. Diag: ' + c.bleAcctDiag);
        return;
      }
      await _save();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Datos obtenidos de la nube')));
    } catch (e) {
      setState(() => _cloudError = (errores.isEmpty ? '' : errores.join('\n') + '\n') + 'Error: $e\nDiag: ' + c.bleDiag);
    } finally {
      if (mounted) setState(() => _cloudBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Llave Bluetooth')),
      body: ListView(
        children: [
          const SizedBox(height: 8),
          _f(_mac, 'MAC del controlador BLE (AA:BB:CC:DD:EE:FF)'),
          _f(_vin, 'VIN'),
          SwitchListTile(
            title: const Text('Criptografia SM2 (off = EC P-256)'),
            value: _sm2,
            onChanged: (v) { setState(() => _sm2 = v); _apply(); _save(); },
          ),
          _f(_pub, 'ecdhPublicKey (base64, del certificado)', sensible: true),
          _f(_card, 'passwordCard (>=80 chars)', maxLines: 2, sensible: true),
          _f(_sign, 'signResult (base64)', sensible: true),
          _f(_plain, 'plainText (campos ; del cert)', sensible: true),
          _f(_acc, 'accountId', sensible: true),
          _f(_dev, 'deviceId', sensible: true),
          SwitchListTile(
            title: const Text('Mostrar identificadores/material (depuracion)'),
            value: _showSecrets,
            onChanged: (v) => setState(() => _showSecrets = v),
          ),
          const SizedBox(height: 12),
          AnimatedBuilder(
            animation: svc,
            builder: (_, __) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text('Estado: ${svc.status}', style: const TextStyle(fontSize: 15)),
                ),
              ),
            ),
          ),
          if (_cloudError.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: SelectableText(
                _cloudError,
                style: const TextStyle(fontSize: 12, color: Colors.orangeAccent),
              ),
            ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: AnimatedBuilder(animation: svc, builder: (_, __) => Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.tonalIcon(
                onPressed: _cloudBusy ? null : _fetchFromCloud,
                icon: _cloudBusy
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.cloud_download),
                label: const Text('Obtener de la nube'),
              ),
              FilledButton.icon(onPressed: () async { final ok = await CarBtBridge.ensurePermission(); if (!ok) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Permiso Bluetooth denegado'))); return; } await svc.startScanAndConnect(); }, icon: const Icon(Icons.bluetooth_searching), label: const Text('Conectar')),
              FilledButton.icon(onPressed: svc.state == BleKeyState.ready ? svc.unlock : null, icon: const Icon(Icons.lock_open), label: const Text('Desbloquear')),
              FilledButton.icon(onPressed: svc.state == BleKeyState.ready ? svc.lock : null, icon: const Icon(Icons.lock), label: const Text('Bloquear')),
              OutlinedButton(onPressed: svc.disconnect, child: const Text('Desconectar')),
            ])),
          ),
          const SizedBox(height: 16),
          AnimatedBuilder(
            animation: svc,
            builder: (_, __) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SelectableText(svc.logLines.join('\n'), style: const TextStyle(fontSize: 11)),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
