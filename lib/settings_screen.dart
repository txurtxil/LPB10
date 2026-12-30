import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'car_log_screen.dart';
import 'car_bt_screen.dart';
import 'history_archive.dart';
import 'dart:io';
import 'package:share_plus/share_plus.dart';
import 'backup_helper.dart';
import 'cert_store.dart';
import 'cert_import_screen.dart';
import 'price_screen.dart';
import 'vehicle_profile.dart';
import 'vehicle_profile_screen.dart';
import 'comparison_screen.dart';
import 'leapmotor_engine.dart';
import 'trip_list_screen.dart';
import 'maintenance_screen.dart';
import 'abrp_screen.dart';
import 'drive_backup_screen.dart';
import 'feedback_screen.dart';
import 'ios_drive_detector.dart';
import 'notif_settings.dart';
import 'main.dart' show modoSoloLectura, setModoSoloLectura, confirmarComandos, setConfirmarComandos, geoHomeActivo, geoHomeGuardar, geoHomeDesactivar, pvpcAlertActivo, setPvpcAlert;
import 'monthly_report_pdf.dart' show InformesScreen;
import 'package:geolocator/geolocator.dart';

const _storage = FlutterSecureStorage();
const showMapKey = 'lm_show_map_v1';

Future<bool> loadShowMapSetting() async {
  final raw = await _storage.read(key: showMapKey);
  return raw != '0'; // por defecto, mostrar
}

class SettingsScreen extends StatefulWidget {
  /// Opcionales: habilitan las fichas con datos en vivo de la API
  /// (consumo oficial en la comparativa, consulta OTA del coche).
  final LeapmotorApiClient? client;
  final Vehicle? vehicle;
  const SettingsScreen({super.key, this.client, this.vehicle});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _showMap = true;
  bool _hasCert = false;
  bool _iosDrive = false;
  bool _geoHome = false;
  bool _pvpcAlert = true;
  bool _loading = true;
  bool _mirrorDisponible = false;
  int _backupDias = 1;
  String? _backupFolder;

  @override
  void initState() {
    super.initState();
    _load();
    _cargarPrefsBackup();
  }

  Future<void> _load() async {
    final v = await loadShowMapSetting();
    final c = await hasClientCert();
    final d = Platform.isIOS ? await IosDriveDetector.estaActivo() : false;
    final g = await geoHomeActivo();
    final pa = await pvpcAlertActivo();
    var mirror = false;
    if (Platform.isAndroid) {
      try {
        mirror = await const MethodChannel('lmb10/mirror')
                .invokeMethod<bool>('mirrorSettingsAvailable') ??
            false;
      } catch (_) {
        mirror = false;
      }
    }
    setState(() { _showMap = v; _hasCert = c; _iosDrive = d; _geoHome = g; _pvpcAlert = pa; _mirrorDisponible = mirror; _loading = false; });
  }

  /// Activa la geocerca guardando la posicion actual como "casa". Pide el
  /// permiso de ubicacion AQUI, en primer plano (el chequeo en segundo plano
  /// nunca puede pedirlo). Si el permiso o el GPS fallan, no se activa.
  Future<void> _cambiarGeoHome(bool v) async {
    final es = Localizations.localeOf(context).languageCode == 'es';
    if (!v) {
      await geoHomeDesactivar();
      if (mounted) setState(() => _geoHome = false);
      return;
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(es
                ? 'Permiso de ubicacion denegado. Hace falta para saber cuando llegas a casa.'
                : 'Location permission denied. It is needed to know when you arrive home.')));
      }
      return;
    }
    try {
      final pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(timeLimit: Duration(seconds: 10)));
      await geoHomeGuardar(pos.latitude, pos.longitude);
      if (mounted) {
        setState(() => _geoHome = true);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(es
                ? 'Casa guardada aqui (radio 300 m). Para cambiarla, desactiva y activa estando en el nuevo sitio.'
                : 'Home saved here (300 m radius). To change it, toggle off and on from the new place.')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(es
                ? 'No se pudo leer el GPS. Intentalo en un sitio con cobertura.'
                : 'Could not read the GPS. Try somewhere with coverage.')));
      }
    }
  }

  Future<void> _cambiarIosDrive(bool v) async {
    if (v) {
      final ok = await IosDriveDetector.activar();
      if (!ok) {
        if (mounted) {
          final es = Localizations.localeOf(context).languageCode == 'es';
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(es
                  ? 'Permiso de ubicacion denegado. Activalo en Ajustes de iOS > LMB10 > Ubicacion.'
                  : 'Location permission denied. Enable it in iOS Settings > LMB10 > Location.')));
        }
        return;
      }
    } else {
      await IosDriveDetector.desactivar();
    }
    if (mounted) setState(() => _iosDrive = v);
  }

  Future<void> _cargarPrefsBackup() async {
    final d = int.tryParse(
        await _storage.read(key: BackupHelper.intervalKey) ?? '');
    final f = await BackupHelper.folderActual((k) => _storage.read(key: k));
    if (!mounted) return;
    setState(() {
      _backupDias = d ?? 1;
      _backupFolder = f;
    });
  }

  String _backupSub(bool es) {
    final f = (_backupFolder == null || _backupFolder!.isEmpty)
        ? (es ? 'carpeta interna de la app' : "app's internal folder")
        : _backupFolder!;
    return es
        ? 'Cada $_backupDias dia(s) -> $f'
        : 'Every $_backupDias day(s) -> $f';
  }

  Future<void> _dialogoBackup(BuildContext context, bool es) async {
    var dias = _backupDias;
    var folder = _backupFolder;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(es ? 'Copia automatica' : 'Auto backup'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(es ? 'Frecuencia:' : 'Frequency:'),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final d in const [1, 3, 7, 15, 30])
                      ChoiceChip(
                        label: Text(es ? '$d dias' : '$d days'),
                        selected: dias == d,
                        onSelected: (_) async {
                          setD(() => dias = d);
                          await _storage.write(
                              key: BackupHelper.intervalKey, value: '$d');
                          if (mounted) setState(() => _backupDias = d);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(es ? 'Carpeta de destino:' : 'Destination folder:'),
                const SizedBox(height: 4),
                Text(
                  (folder == null || folder!.isEmpty)
                      ? (es
                          ? '(interna: se borra al desinstalar la app)'
                          : '(internal: lost if you uninstall)')
                      : folder!,
                  style: const TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 4,
                  children: [
                    TextButton.icon(
                      icon: const Icon(Icons.folder_open, size: 18),
                      label: Text(es ? 'Elegir carpeta' : 'Choose folder'),
                      onPressed: () async {
                        final uri = await BackupHelper.elegirCarpeta();
                        if (uri == null || uri.isEmpty) return;
                        await _storage.write(
                            key: BackupHelper.folderKey, value: uri);
                        setD(() => folder = uri);
                        if (mounted) setState(() => _backupFolder = uri);
                      },
                    ),
                    if (folder != null && folder!.isNotEmpty)
                      TextButton(
                        onPressed: () async {
                          await BackupHelper.quitarCarpeta();
                          await _storage.delete(key: BackupHelper.folderKey);
                          setD(() => folder = null);
                          if (mounted) setState(() => _backupFolder = null);
                        },
                        child: Text(es ? 'Quitar' : 'Remove'),
                      ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(es ? 'Cerrar' : 'Close'),
            ),
          ],
        ),
      ),
    );
  }

  /// beta.85: abre "LMB10 Espejo ajustes" (solo flavor full). En Play/iOS
  /// no existe: dialogo honesto, el espejo no puede ir en Play por
  /// categoria IoT+POI y solo va en el APK full de GitHub.
  Future<void> _abrirEspejo() async {
    final es = Localizations.localeOf(context).languageCode == 'es';
    var ok = false;
    if (Platform.isAndroid) {
      try {
        ok = await const MethodChannel('lmb10/mirror')
                .invokeMethod<bool>('openMirrorSettings') ??
            false;
      } catch (_) {
        ok = false;
      }
    }
    if (ok || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(es ? 'Espejo LMonitor' : 'LMonitor mirror'),
        content: Text(es
            ? 'Esta version no lleva el espejo: en Google Play la app va en categoria IoT+POI y el espejo/proyeccion no cabe. El espejo solo va en el APK full de GitHub (instalar con KingInstaller para que Android Auto lo muestre en el coche).'
            : 'This version has no mirror: on Google Play the app is IoT+POI category and mirroring/projection does not fit. The mirror only ships in the full APK from GitHub (install with KingInstaller so Android Auto shows it in the car).'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(es ? 'Entendido' : 'Got it'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Ajustes')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                ListTile(
                  leading: const Icon(Icons.screen_share_outlined),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Espejo LMonitor'
                      : 'LMonitor mirror'),
                  subtitle: Text(_mirrorDisponible
                      ? (Localizations.localeOf(context).languageCode == 'es'
                          ? 'Ajustes del espejo: tactil, launcher de apps, inicio automatico y diagnostico.'
                          : 'Mirror settings: touch, app launcher, auto start and diagnostics.')
                      : (Localizations.localeOf(context).languageCode == 'es'
                          ? 'No incluido en esta version de Play: el espejo solo va en el APK full de GitHub.'
                          : 'Not included in this Play version: the mirror only ships in the full APK from GitHub.')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _abrirEspejo,
                ),
                const Divider(),
                SwitchListTile(
                  value: _showMap,
                  title: const Text('Mostrar ubicacion en el dashboard'),
                  subtitle: const Text('Direccion, distancia y acceso al mapa. Desactivalo para un dashboard solo de tiles de texto.'),
                  onChanged: (v) async {
                    setState(() => _showMap = v);
                    await _storage.write(key: showMapKey, value: v ? '1' : '0');
                  },
                ),
                const Divider(),
                SwitchListTile(
                  value: _geoHome,
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Recordatorio al llegar a casa'
                      : 'Reminder when arriving home'),
                  subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Si llegas a casa con bateria baja (30% o menos) y el coche sin enchufar, te avisa. Usa el GPS del telefono, no el del coche. Al activarlo guarda TU posicion actual como "casa".'
                      : 'If you arrive home with low battery (30% or less) and the car unplugged, it warns you. Uses the phone GPS, not the car. Enabling it saves YOUR current position as "home".'),
                  onChanged: _cambiarGeoHome,
                ),
                const Divider(),
                SwitchListTile(
                  value: _pvpcAlert,
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Aviso de carga barata (PVPC)'
                      : 'Cheap charging alert (PVPC)'),
                  subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Cuando salen los precios de manana (~20:15), si el coche esta enchufado, no cargando y por debajo del 80%, te avisa con la franja mas barata para programar la carga.'
                      : 'When tomorrow\'s prices are published (~20:15), if the car is plugged in, not charging and below 80%, it alerts you with the cheapest window to schedule charging.'),
                  onChanged: (v) async {
                    await setPvpcAlert(v);
                    if (mounted) setState(() => _pvpcAlert = v);
                  },
                ),

                const Divider(),
                ListTile(
                  leading: const Icon(Icons.notifications_outlined),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Notificaciones'
                      : 'Notifications'),
                  subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Elige de que quieres avisos: bateria, carga, desbloqueo, coche abierto, llegada a casa, precios e informes.'
                      : 'Choose what to be notified about: battery, charging, unlock, car left open, arriving home, prices and reports.'),
                ),
                _NotifTile(
                  lee: notifBateriaBaja, guarda: setNotifBateriaBaja,
                  tituloEs: 'Bateria baja', tituloEn: 'Low battery',
                  subEs: 'Avisa cuando el coche baja del 20 %.',
                  subEn: 'Alerts when the car drops below 20%.'),
                _NotifTile(
                  lee: notifCargaCompleta, guarda: setNotifCargaCompleta,
                  tituloEs: 'Carga completada', tituloEn: 'Charging complete',
                  subEs: 'Avisa cuando el coche termina de cargar.',
                  subEn: 'Alerts when the car finishes charging.'),
                _NotifTile(
                  lee: notifDesbloqueo, guarda: setNotifDesbloqueo,
                  tituloEs: 'Desbloqueo inesperado', tituloEn: 'Unexpected unlock',
                  subEs: 'Avisa si el coche se desbloquea y no fue desde esta app.',
                  subEn: 'Alerts if the car unlocks and it was not from this app.'),
                _NotifTile(
                  lee: notifAbierto, guarda: setNotifAbierto,
                  tituloEs: 'Coche abierto olvidado', tituloEn: 'Car left unlocked',
                  subEs: 'Avisa si el coche lleva mas de 15 min abierto y aparcado.',
                  subEn: 'Alerts if the car is left unlocked and parked over 15 min.'),
                _NotifTile(
                  lee: notifLlegadaCasa, guarda: setNotifLlegadaCasa,
                  tituloEs: 'Llegada a casa', tituloEn: 'Arriving home',
                  subEs: 'Avisa si llegas a casa con poca bateria y sin enchufar.',
                  subEn: 'Alerts on arriving home with low battery and unplugged.'),
                _NotifTile(
                  lee: notifPvpc, guarda: setNotifPvpc,
                  tituloEs: 'Carga barata (PVPC)', tituloEn: 'Cheap charging (PVPC)',
                  subEs: 'Avisa con la franja mas barata para programar la carga.',
                  subEn: 'Alerts with the cheapest window to schedule charging.'),
                _NotifTile(
                  lee: notifInforme, guarda: setNotifInforme,
                  tituloEs: 'Informe mensual listo', tituloEn: 'Monthly report ready',
                  subEs: 'Avisa cuando se genera el PDF del mes.',
                  subEn: 'Alerts when the month PDF is generated.'),
                _NotifTile(
                  lee: notifCentinela, guarda: setNotifCentinela,
                  tituloEs: 'Centinela', tituloEn: 'Sentry mode',
                  subEs: 'Alertas del modo Centinela (armado, desarmado, eventos).',
                  subEn: 'Sentry mode alerts (armed, disarmed, events).'),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.picture_as_pdf_outlined),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Informes mensuales (PDF)'
                      : 'Monthly reports (PDF)'),
                  subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'El dia 1 de cada mes se genera automaticamente el PDF del mes anterior: km, kWh, euros, CO2 evitado y comparativa. Desde aqui lo ves y lo compartes.'
                      : 'On the 1st of each month the previous month PDF is generated automatically: km, kWh, cost, CO2 avoided and comparison. View and share it from here.'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const InformesScreen())),
                ),
                const Divider(),
                ListTile(
                  leading: Icon(Icons.verified_user_outlined,
                      color: _hasCert ? Colors.green : Colors.orange),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Certificado de cliente'
                      : 'Client certificate'),
                  subtitle: Text(_hasCert
                      ? (Localizations.localeOf(context).languageCode == 'es'
                          ? 'Instalado' : 'Installed')
                      : (Localizations.localeOf(context).languageCode == 'es'
                          ? 'No instalado: la app no puede conectar'
                          : 'Not installed: the app cannot connect')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    await Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => const CertImportScreen()));
                    final c = await hasClientCert();
                    if (mounted) setState(() => _hasCert = c);
                  },
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.route_outlined),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'ABRP'
                      : 'ABRP'),
                  subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Planificador de rutas con tu bateria real'
                      : 'Route planner with your real battery'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => const AbrpScreen())),
                ),
                _SoloLecturaSwitch(),
                const Divider(),
                _ConfirmarCmdSwitch(),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.electric_car_outlined),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Perfil del vehiculo'
                      : 'Vehicle profile'),
                  subtitle: Text(vehicleProfileSummary()),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    await Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => const VehicleProfileScreen()));
                    if (mounted) setState(() {});
                  },
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.bar_chart_outlined),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Comparar con otro coche'
                      : 'Compare with another car'),
                  subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Tu consumo real frente a un Tesla Model 3 (o el que configures)'
                      : 'Your real consumption vs a Tesla Model 3 (or whichever you set)'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => ComparisonScreen(client: widget.client, vehicle: widget.vehicle))),
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.euro_symbol),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Precio de la luz'
                      : 'Electricity price'),
                  subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Para calcular en euros lo que gastas conduciendo'
                      : 'To show your driving energy use in euros'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const PriceScreen())),
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.route_outlined),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Ultimas rutas'
                      : 'Recent trips'),
                  subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Distancia, duracion, velocidad media y consumo de cada trayecto'
                      : 'Distance, duration, average speed and consumption for each trip'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => const TripListScreen())),
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.article_outlined),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Log del coche (Android Auto)'
                      : 'Car log (Android Auto)'),
                  subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Diagnostico de la conexion con el coche'
                      : 'Diagnostics for the car connection'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const CarLogScreen())),
                ),
                const Divider(),
                // iOS no permite escuchar las conexiones Bluetooth del
                // sistema (v160): alla la deteccion va por ubicacion y el
                // selector BT no sirve de nada, asi que se sustituye.
                if (Platform.isIOS)
                  SwitchListTile(
                    secondary: const Icon(Icons.navigation_outlined),
                    title: Text(Localizations.localeOf(context).languageCode == 'es'
                        ? 'Deteccion de conduccion (ubicacion)'
                        : 'Drive detection (location)'),
                    subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                        ? 'iOS no permite usar el Bluetooth: se detecta al moverte. No deslices la app fuera; la pastilla azul de ubicacion quedara visible'
                        : 'iOS cannot use Bluetooth: detection works by movement. Do not swipe the app away; the blue location pill will stay visible'),
                    value: _iosDrive,
                    onChanged: _cambiarIosDrive,
                  )
                else
                  ListTile(
                    leading: const Icon(Icons.bluetooth_outlined),
                    title: Text(Localizations.localeOf(context).languageCode == 'es'
                        ? 'Bluetooth del coche'
                        : 'Car Bluetooth'),
                    subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                        ? 'Elige que dispositivos activan la deteccion de conduccion'
                        : 'Choose which devices trigger drive detection'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => CarBtScreen(client: widget.client, vehicle: widget.vehicle))),
                  ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.backup_outlined),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Exportar copia de seguridad'
                      : 'Export backup'),
                  subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Comparte un archivo con tu historico (cargas y viajes)'
                      : 'Share a file with your history (charges and trips)'),
                  trailing: const Icon(Icons.share),
                  onTap: () async {
                    try {
                      final path = await BackupHelper.writeNow();
                      await Share.shareXFiles([XFile(path)], text: 'LMB10 backup');
                    } catch (e) {
                      // Antes se tragaba el error en silencio: en iOS el
                      // boton "no hacia nada" y no habia forma de saber por
                      // que (v158).
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                          content: Text('Error al exportar: ' + e.toString())));
                    }
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.restore),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Importar copia de seguridad'
                      : 'Import backup'),
                  subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Restaura tu historico desde un archivo exportado'
                      : 'Restore your history from an exported file'),
                  trailing: const Icon(Icons.folder_open),
                  onTap: () async {
                    final msg = await importHistoryBackup();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(msg)));
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.cloud_upload_outlined),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Copia en Google Drive'
                      : 'Google Drive backup'),
                  subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Automatiza tu copia a tu propio Drive'
                      : 'Automate your backup to your own Drive'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => const DriveBackupScreen())),
                ),
                ListTile(
                  leading: const Icon(Icons.schedule),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Copia automatica programada'
                      : 'Scheduled auto backup'),
                  subtitle: Text(_backupSub(
                      Localizations.localeOf(context).languageCode == 'es')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _dialogoBackup(
                      context, Localizations.localeOf(context).languageCode == 'es'),
                ),
                ListTile(
                  leading: const Icon(Icons.feedback_outlined),
                  title: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Enviar feedback / reportar'
                      : 'Send feedback / report'),
                  subtitle: Text(Localizations.localeOf(context).languageCode == 'es'
                      ? 'Publica directamente en el repositorio del proyecto'
                      : 'Publishes directly to the project repository'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const FeedbackScreen())),
                ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    Localizations.localeOf(context).languageCode == 'es'
                        ? 'La app guarda una copia automatica (por defecto cada dia). IMPORTANTE: la copia en la carpeta interna se borra si desinstalas la app. Usa "Copia automatica programada" para elegir tu propia carpeta (p. ej. Documentos) que sobrevive a la desinstalacion, o exporta con el boton de arriba y guardala donde quieras (Drive, Telegram, etc.).'
                        : 'The app saves an automatic daily backup in its files folder. IMPORTANT: that copy is deleted if you uninstall the app. Before uninstalling, export your backup with the button above and save it somewhere safe (Drive, Telegram, etc.).',
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ),
              ],
            ),
    );
  }
}


class _SoloLecturaSwitch extends StatefulWidget {
  @override
  State<_SoloLecturaSwitch> createState() => _SoloLecturaSwitchState();
}

class _SoloLecturaSwitchState extends State<_SoloLecturaSwitch> {
  bool _valor = false;
  bool _cargado = false;

  @override
  void initState() {
    super.initState();
    modoSoloLectura().then((v) {
      if (mounted) setState(() { _valor = v; _cargado = true; });
    });
  }

  @override
  Widget build(BuildContext context) {
    final es = Localizations.localeOf(context).languageCode == 'es';
    return SwitchListTile(
      value: _valor,
      onChanged: !_cargado
          ? null
          : (v) async {
              await setModoSoloLectura(v);
              setState(() => _valor = v);
            },
      title: Text(es ? 'Modo solo lectura' : 'Read-only mode'),
      subtitle: Text(
        es
            ? 'Bloquea todo comando remoto (abrir, cerrar, clima...). Solo '
                'permite ver datos del coche. Afecta a Atajos, rutinas y '
                'al widget por igual.'
            : 'Blocks every remote command (open, close, climate...). '
                'Only lets you view car data. Affects Shortcuts, routines '
                'and the widget alike.',
        style: const TextStyle(fontSize: 12),
      ),
      secondary: Icon(_valor ? Icons.visibility_outlined : Icons.lock_open_outlined),
    );
  }
}

/// Confirmacion de comandos remotos (v3.60.189, peticion de betatesters):
/// activada por defecto. Los iconos interactivos del panel piden un
/// "¿Ejecutar?" antes de mandar nada al coche; se puede desactivar aqui.
class _ConfirmarCmdSwitch extends StatefulWidget {
  @override
  State<_ConfirmarCmdSwitch> createState() => _ConfirmarCmdSwitchState();
}

class _ConfirmarCmdSwitchState extends State<_ConfirmarCmdSwitch> {
  bool _valor = true;
  bool _cargado = false;

  @override
  void initState() {
    super.initState();
    confirmarComandos().then((v) {
      if (mounted) setState(() { _valor = v; _cargado = true; });
    });
  }

  @override
  Widget build(BuildContext context) {
    final es = Localizations.localeOf(context).languageCode == 'es';
    return SwitchListTile(
      value: _valor,
      onChanged: !_cargado
          ? null
          : (v) async {
              await setConfirmarComandos(v);
              setState(() => _valor = v);
            },
      title: Text(es ? 'Confirmar comandos remotos' : 'Confirm remote commands'),
      subtitle: Text(
        es
            ? 'Los iconos del panel (candado, maletero, carga) piden '
                'confirmacion antes de ejecutar el comando, para evitar '
                'toques accidentales. Desactivalo para que se ejecuten al '
                'primer toque.'
            : 'Panel icons (lock, trunk, charging) ask for confirmation '
                'before running the command, to avoid accidental taps. '
                'Turn it off to run them on first tap.',
        style: const TextStyle(fontSize: 12),
      ),
      secondary: Icon(_valor ? Icons.check_circle_outline : Icons.touch_app_outlined),
    );
  }
}

/// Interruptor de un tipo de notificacion (v3.60.204). Lee el estado con
/// [lee], lo guarda con [guarda]. Por defecto activo.
class _NotifTile extends StatefulWidget {
  final Future<bool> Function() lee;
  final Future<void> Function(bool) guarda;
  final String tituloEs, tituloEn, subEs, subEn;
  const _NotifTile({
    required this.lee,
    required this.guarda,
    required this.tituloEs,
    required this.tituloEn,
    required this.subEs,
    required this.subEn,
  });
  @override
  State<_NotifTile> createState() => _NotifTileState();
}

class _NotifTileState extends State<_NotifTile> {
  bool _valor = true;
  bool _cargado = false;

  @override
  void initState() {
    super.initState();
    widget.lee().then((v) {
      if (mounted) setState(() { _valor = v; _cargado = true; });
    });
  }

  @override
  Widget build(BuildContext context) {
    final es = Localizations.localeOf(context).languageCode == 'es';
    return SwitchListTile(
      value: _valor,
      onChanged: !_cargado
          ? null
          : (v) async {
              await widget.guarda(v);
              if (mounted) setState(() => _valor = v);
            },
      title: Text(es ? widget.tituloEs : widget.tituloEn),
      subtitle: Text(
        es ? widget.subEs : widget.subEn,
        style: const TextStyle(fontSize: 12),
      ),
    );
  }
}
