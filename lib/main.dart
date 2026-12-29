import 'dart:async';
import 'dart:ui' show DartPluginRegistrant;
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'windows_position.dart';
import 'car_data.dart';
import 'trip_rebuild.dart' show TripRebuild;
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:latlong2/latlong.dart';

import 'package:home_widget/home_widget.dart';
import 'widget_bridge.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as plain_http;
import 'package:url_launcher/url_launcher.dart';
import 'package:workmanager/workmanager.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'leapmotor_engine.dart';
import 'model_capabilities.dart';
import 'efficiency_hero.dart';
import 'weather.dart';
import 'about_screen.dart';
import 'guard_mode_screen.dart';
import 'sentry/sentry_screen.dart';
import 'sentry/sentry_background.dart';
import 'sentry/sentry_autoarm.dart';
import 'ios_drive_detector.dart';
import 'routines/routines_screen.dart';
import 'routines/routines_background.dart';
import 'routines/routine_engine.dart';
import 'preconditioning_screen.dart';
import 'messages_screen.dart';
import 'charge_schedule_screen.dart';
import 'settings_screen.dart';
import 'trip_list_screen.dart';
import 'informe_consumo_screen.dart';
import 'send_destination_screen.dart';
import 'backup_helper.dart';
import 'ticket_screen.dart';
import 'efficiency_coach.dart';
import 'widget_chart.dart';
import 'real_range.dart';
import 'geo_reminder.dart';
import 'pvpc_alert.dart';
import 'monthly_report_pdf.dart' show generarInformeSiToca;
import 'battery_health_screen.dart' show BatteryHealthScreen;
import 'v2l_screen.dart' show V2lScreen;
import 'charging_costs_screen.dart' show ChargingCostsScreen;
import 'exterior_temp.dart' show ExteriorTemp;
import 'telemetry_push.dart' show TelemetryPush;
import 'telemetry_push_screen.dart' show TelemetryPushScreen;
import 'history_archive.dart';
import 'l10n/generated/app_localizations.dart';
import 'cert_store.dart';
import 'cert_import_screen.dart';
import 'welcome_screen.dart';
import 'daily_stats.dart';
import 'energy_cost.dart';
import 'charge_cost.dart';
import 'car_log_bridge.dart';
import 'notif_settings.dart';
import 'vehicle_profile.dart';
import 'maintenance.dart';
import 'abrp.dart';
import 'drive_backup.dart';
import 'pvpc.dart';
import 'maintenance_screen.dart';
import 'software_screen.dart';
import 'share_screen.dart';
import 'share_users_screen.dart';

const _storage = FlutterSecureStorage();

String? gPendingRoutineId;
void Function()? gOnRoutinePending;
String? _routineIdFromUri(Uri? uri) {
  if (uri == null) return null;
  if (uri.scheme != 'lmb10') return null;
  if (uri.host != 'routine' && uri.path != 'routine') return null;
  final id = uri.queryParameters['id'];
  return (id != null && id.isNotEmpty) ? id : null;
}
const _sessionKey = 'lm_session_v1';
const _pinKey = 'lm_pin_v1';
const _vinKey = 'lm_vin_v1';
const _fallosTokenKey = 'lm_fallos_token_v1';
const _fallosTokenTsKey = 'lm_fallos_token_ts_v1';
const _kSoloLectura = 'lm_solo_lectura_v1';

Future<bool> modoSoloLectura() async =>
    (await _storage.read(key: _kSoloLectura)) == '1';

Future<void> setModoSoloLectura(bool v) =>
    _storage.write(key: _kSoloLectura, value: v ? '1' : '0');

const _kConfirmarCmd = 'lm_confirmar_cmd_v1';

/// Confirmacion de comandos remotos (sugerencia de betatesters, v3.60.189):
/// activada por defecto. Cuando esta activa, los iconos interactivos del
/// panel piden confirmacion antes de mandar nada al coche; se puede
/// desactivar desde Ajustes, junto al modo solo lectura.
Future<bool> confirmarComandos() async =>
    (await _storage.read(key: _kConfirmarCmd)) != '0';

Future<void> setConfirmarComandos(bool v) =>
    _storage.write(key: _kConfirmarCmd, value: v ? '1' : '0');

/// Crea un cliente con la sesion restaurada y los callbacks anti-carrera
/// del refreshToken cableados (v174): si el refresh rota el refreshToken se
/// guarda al instante, y si el refresh falla porque OTRO proceso de la app
/// ya lo roto (carrera), se recarga la sesion guardada y se reintenta.
Future<LeapmotorApiClient> crearClienteConSesion(SessionData session) async {
  final staticClient = await createStaticClient();
  final client = LeapmotorApiClient(staticClient);
  await client.restoreSession(session);
  client.onSesionRefrescada = (s) async {
    try {
      await _storage.write(key: _sessionKey, value: json.encode(s.toMap()));
    } catch (_) {}
  };
  client.onRecargarSesion = () async {
    try {
      final raw = await _storage.read(key: _sessionKey);
      if (raw == null) return null;
      return SessionData.fromMap(
          Map<String, String>.from(json.decode(raw) as Map));
    } catch (_) {
      return null;
    }
  };
  return client;
}

// -- Geocerca "casa" (N1) --------------------------------------------------
// La configuracion es solo lat/lon: si la clave existe, la funcion esta
// activa. Radio y umbral fijos por ahora (300 m, 30 %); si se pide, se
// haran configurables en otra release.
const _geoHomeKey = 'lm_geo_home_v1';
const _geoHomeInsideKey = 'lm_geo_home_inside_v1';
const double kGeoHomeRadiusM = 300.0;
const double kGeoHomeSocUmbral = 30.0;

Future<bool> geoHomeActivo() async =>
    await _storage.read(key: _geoHomeKey) != null;

Future<void> geoHomeGuardar(double lat, double lon) =>
    _storage.write(key: _geoHomeKey, value: json.encode({'lat': lat, 'lon': lon}));

Future<void> geoHomeDesactivar() async {
  await _storage.delete(key: _geoHomeKey);
  await _storage.delete(key: _geoHomeInsideKey);
}

/// N1: si el telefono entra en la geocerca de casa y el coche esta bajo de
/// bateria sin enchufar, notifica. La decision pura esta en geo_reminder.dart;
/// aqui solo hay IO (posicion, storage, notificacion). NUNCA pide permisos:
/// puede correr en segundo plano; sin permiso queda inerte.
Future<void> _geoHomeCheck(
    FlutterLocalNotificationsPlugin plugin, VehicleStatus status, double? soc) async {
  final raw = await _storage.read(key: _geoHomeKey);
  if (raw == null) return;
  double? lat, lon;
  try {
    final home = Map<String, dynamic>.from(json.decode(raw) as Map);
    lat = (home['lat'] as num?)?.toDouble();
    lon = (home['lon'] as num?)?.toDouble();
  } catch (_) {}
  if (lat == null || lon == null) return;

  final perm = await Geolocator.checkPermission();
  if (perm == LocationPermission.denied ||
      perm == LocationPermission.deniedForever) return;

  // La ultima posicion conocida vale si es reciente; si no, una lectura
  // activa con limite de 8 s (sin ella, un cuelgue del GPS bloquearia el
  // ciclo de sondeo entero).
  Position? pos;
  try {
    pos = await Geolocator.getLastKnownPosition();
  } catch (_) {}
  final vieja = pos == null ||
      DateTime.now().difference(pos.timestamp).inMinutes > 30;
  if (vieja) {
    try {
      pos = await Geolocator.getCurrentPosition(
          locationSettings:
              const LocationSettings(timeLimit: Duration(seconds: 8)));
    } catch (_) {
      pos = null;
    }
  }
  final distM = pos == null
      ? null
      : Geolocator.distanceBetween(pos.latitude, pos.longitude, lat, lon);

  final estabaDentro = (await _storage.read(key: _geoHomeInsideKey)) == '1';
  final d = evalGeoHome(
    distM: distM,
    radiusM: kGeoHomeRadiusM,
    soc: soc,
    enchufado: status.isPluggedIn,
    socUmbral: kGeoHomeSocUmbral,
    estabaDentro: estabaDentro,
  );
  await _storage.write(key: _geoHomeInsideKey, value: d.dentro ? '1' : '0');
  if (d.avisar) {
    await _showNotification(plugin, 1005, 'Llegaste a casa',
        'Tu Leapmotor esta al ${soc?.toStringAsFixed(0) ?? '--'}% y no esta enchufado. Recuerda conectarlo.');
  }
}

// -- Aviso de carga barata de manana (N2) ----------------------------------
// Los precios PVPC de manana salen ~20:15 (REData). Si el coche esta
// enchufado, no cargando ya y con bateria por debajo del umbral, avisa con
// la ventana contigua mas barata. La decision pura esta en pvpc_alert.dart;
// aqui solo hay IO (precios, storage, notificacion). Todo el chequeo vive
// tras try/catch en checkAndNotifyStateChanges: un fallo de red con REE no
// debe tumbar el ciclo.

const _kPvpcAlertOn = 'lm_pvpc_alert_on_v1';
const _kPvpcAlertLast = 'lm_pvpc_alert_last_v1';
const double _kPvpcAlertSocUmbral = 80.0;
const int _kPvpcAlertHoras = 3;

/// Activado por defecto ('1' o ausente); el toggle de Ajustes lo desactiva.
Future<bool> pvpcAlertActivo() async =>
    await _storage.read(key: _kPvpcAlertOn) != '0';

Future<void> setPvpcAlert(bool v) =>
    _storage.write(key: _kPvpcAlertOn, value: v ? '1' : '0');

Future<void> _pvpcAlertCheck(
    FlutterLocalNotificationsPlugin plugin, VehicleStatus status, double? soc) async {
  if (!await pvpcAlertActivo()) return;
  final manana = DateTime.now().add(const Duration(days: 1));
  final clave = '${manana.year.toString().padLeft(4, '0')}-'
      '${manana.month.toString().padLeft(2, '0')}-'
      '${manana.day.toString().padLeft(2, '0')}';
  final diaM = await Pvpc.dia(manana);
  final d = evalPvpcAlert(
    fechaManana: clave,
    horasManana: diaM?.horas,
    soc: soc,
    enchufado: status.isPluggedIn,
    cargando: status.isCharging,
    yaAvisada: await _storage.read(key: _kPvpcAlertLast),
    dtoPct: await Pvpc.descuento(),
    socUmbral: _kPvpcAlertSocUmbral,
    duracionHoras: _kPvpcAlertHoras,
  );
  if (d == null) return;
  await _storage.write(key: _kPvpcAlertLast, value: d.fecha);
  await _showNotification(plugin, 1006, 'Carga barata manana',
      'De ${formatoHoraPvpc(d.horaIni)} a ${formatoHoraPvpc(d.horaFin)} a '
      '${d.precioMedio.toStringAsFixed(4)} EUR/kWh de media. '
      'Tu Leapmotor esta al ${soc?.toStringAsFixed(0) ?? '--'}%: toca programar la carga.');
}


/// Logica compartida de refresco: restaura sesion, consulta estado, actualiza
/// historiales locales y empuja datos al widget. La usan tanto el Dashboard
/// (primer plano) como el callback de fondo de WorkManager.
Future<void> refreshVehicleDataInBackground() async {
  if (!await hasClientCert()) return;
  final raw = await _storage.read(key: _sessionKey);
  if (raw == null) return;
  final sessionMap = Map<String, String>.from(json.decode(raw) as Map);
  final session = SessionData.fromMap(sessionMap);

  final client = await crearClienteConSesion(session);

  final vehicles = await client.getVehicleList();
  if (vehicles.isEmpty) return;
  final savedVin = await _storage.read(key: _vinKey);
  final vehicle = vehicles.firstWhere((v) => v.vin == savedVin, orElse: () => vehicles.first);

  final status = await client.getVehicleStatus(vehicle.vin);

  await _pushToHomeWidget(status);

  // Deteccion de cargas/consumo tambien en segundo plano (misma logica que en el Dashboard)
  final histRaw = await _storage.read(key: 'lm_bg_prev_charging_v1');
  final wasCharging = histRaw == '1';
  final soc = status.preciseSoc ?? status.soc?.toDouble();
  await ChargeHistoryStore.reconcileOpenSession(
    isPluggedIn: status.isPluggedIn,
    chargeCompleted: status.chargeCompleted == true,
    currentSoc: soc,
  );
  if (soc != null) {
    if (!wasCharging && status.isCharging) {
      await ChargeHistoryStore.startSession(soc);
    } else if (wasCharging && !status.isCharging) {
      await ChargeHistoryStore.endSession(soc);
    }
    // N3: tambien se graba DURANTE la carga (con tension/corriente): son los
    // datos de la estimacion de capacidad. Los puntos con km constante no
    // afectan a consumo ni agregados (kmDelta=0 los descarta).
    if (status.totalMileage != null) {
      final te = await ExteriorTemp.obtener(status.latitude, status.longitude);
      await TripPointStore.addPoint(status.totalMileage!, soc,
          lat: status.latitude, lon: status.longitude,
          v: rawNum(status.raw['batteryVoltage']),
          a: rawNum(status.raw['batteryCurrent']),
          t: rawNum(status.raw['minBatteryTemp']),
          te: te);
      // Telemetria saliente (MQTT/webhook del usuario): fire-and-forget,
      // nunca bloquea el refresco.
      TelemetryPush.enviar(soc: soc, km: status.totalMileage!,
          v: rawNum(status.raw['batteryVoltage']),
          a: rawNum(status.raw['batteryCurrent']),
          tBat: rawNum(status.raw['minBatteryTemp']), tExt: te,
          lat: status.latitude, lon: status.longitude,
          cargando: status.isCharging);
    }
  }
  await _storage.write(key: 'lm_bg_prev_charging_v1', value: status.isCharging ? '1' : '0');
  // Aislado en su propio try: checkAndNotifyStateChanges ya paso por un
  // fallo real el 08/09/2026 (ver _initNotifications, requestPermission)
  // que tumbaba el ciclo entero DESPUES de este punto, perdiendose
  // sentryBackgroundPoll, las rutinas programadas y la renovacion del
  // token de sesion. Ese fallo concreto ya esta corregido, pero la
  // funcion sigue mostrando notificaciones (_showNotification), y un
  // permiso realmente denegado por el usuario podria volver a lanzar
  // aqui. Con el try propio, como mucho se pierde un aviso, nunca el
  // resto del ciclo.
  try {
    await checkAndNotifyStateChanges(status);
  } catch (e) {
    await CarLogBridge.log('checkAndNotifyStateChanges FALLO: ' + e.toString());
  }
  // -- 7) Informe mensual automatico (I1): solo en el ciclo de fondo.
  // Puede tocar red (REE para precios de cargas del mes) y escribir un PDF:
  // va en su propio try y DESPUES de los datos importantes del ciclo.
  try {
    final mesListo = await notifInforme() ? await generarInformeSiToca() : null;
    if (mesListo != null) {
      final pluginInf = await _initNotifications(requestPermission: false);
      await _showNotification(pluginInf, 1007, 'Informe mensual listo',
          'Ya tienes el PDF de $mesListo: km, kWh, euros, CO2 evitado y comparativa con el mes anterior. Lo encuentras en Ajustes > Informes mensuales.');
    }
  } catch (e) {
    await CarLogBridge.log('informeMensual FALLO: ' + e.toString());
  }
  // Mismo motivo: un fallo aqui no debe impedir que las rutinas programadas
  // de mas abajo se ejecuten.
  try {
    await sentryBackgroundPoll();
  } catch (e) {
    await CarLogBridge.log('sentryBackgroundPoll FALLO: ' + e.toString());
  }
  // Rutinas programadas (necesita PIN recordado)
  try {
    final rpin = await _storage.read(key: _pinKey) ?? '';
    final rvin = await _storage.read(key: _vinKey) ?? '';
    if (rpin.isNotEmpty && rvin.isNotEmpty) {
      await routinesBackgroundTick(client, rvin, rpin, status: status);
    }
  } catch (_) {}

  // Token puede haber caducado entre refrescos; si getVehicleStatus lo maneja
  // internamente via withTokenRetry, no hace falta nada mas aqui. Si el refresh
  // devolvio un token nuevo, lo persistimos para que el siguiente ciclo lo use.
  try {
    final updatedSession = client.exportSession();
    await _storage.write(key: _sessionKey, value: json.encode(updatedSession.toMap()));
  } catch (_) {
    // Si exportSession falla (sesion incompleta), no se actualiza; se reintentara la proxima vez.
  }
}

const String kDrivePollTaskName = 'lmDrivePollTask';
const String kQuickActionTaskName = 'lmQuickActionTask';

/// Canal v250: el widget de bloqueo abre la app con la orden y se ejecuta
/// aqui, en primer plano (patron de la app oficial).
const MethodChannel _widgetCmdChannel = MethodChannel('lmb10/widgetcmd');
final GlobalKey<ScaffoldMessengerState> kCmdMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

Future<void> _handleWidgetCmdCall(MethodCall call) async {
  if (call.method != 'widgetCmd') return;
  final action = (call.arguments as String?) ?? '';
  if (action.isEmpty) return;
  final ok = await carQuickAction(action);
  final es = Localizations.localeOf(kCmdMessengerKey.currentContext!).languageCode == 'es';
  final nombre = switch (action) {
    'lock' => es ? 'Cerrar' : 'Lock',
    'unlock' => es ? 'Abrir' : 'Unlock',
    'trunk' => es ? 'Maletero' : 'Trunk',
    'openall' => es ? 'Abrir todo' : 'Open all',
    _ => action,
  };
  final detalle = ok
      ? (es ? 'OK' : 'OK')
      : (es ? 'fallo' : 'failed');
  kCmdMessengerKey.currentState?.showSnackBar(
      SnackBar(content: Text('$nombre: $detalle')));
}
const String kDrivePollUniqueName = 'lm_drive_poll';
const Duration kDrivePollInterval = Duration(seconds: 90);

/// true si CarDriveService (Kotlin) sigue vivo, es decir, si sigue habiendo
/// al menos un dispositivo Bluetooth conectado. Mismo fichero que escribe/
/// borra el servicio nativo; mismo patron de carpeta que CarLogBridge.
Future<bool> _drivingFlagActivo() => DriveFlagBridge.isSet();

// El pragma estaba puesto por error varias lineas mas arriba, encima de
// kDrivePollTaskName (una constante) en vez de encima de esta funcion. No
// hace nada sobre una constante. Confirmado el 06/09/2026: en 2h14min de
// trayecto real, con Workmanager.initialize() registrado y la app en
// primer plano sin problema, CERO ejecuciones en segundo plano (ni
// DISPATCH, ni siquiera el ciclo periodico normal de 15 min, que existe
// desde mucho antes de la fase 2 GPS). El pragma mal puesto es sospechoso
// de estar detras: sin el en el sitio correcto, el segundo isolate que
// WorkManager arranca en background puede no encontrar la funcion tras
// el tree-shaking de la build release.
@pragma('vm:entry-point')
void backgroundCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    // Sin esto, los plugins (path_provider detras de CarLogBridge,
    // flutter_secure_storage detras de casi todo el resto) no estan
    // registrados en el isolate de fondo y fallan con MissingPluginException
    // -- excepcion que el catch generico de mas abajo se tragaria en
    // silencio, dejando el log exactamente tan vacio como se ha visto.
    DartPluginRegistrant.ensureInitialized();
    // Log de una sola vez: no se ha verificado en produccion si "task" aqui
    // es el nombre unico o el nombre de tarea del plugin. Se borra en cuanto
    // se confirme con un trayecto real.
    await CarLogBridge.log('DISPATCH task="' + task + '"');

    // Ramas del centinela automatico por Bluetooth (v157): las encola el
    // nativo CarBtReceiver al conectar/desconectar el BT del coche.
    if (task == kSentryAutoArmTaskName) {
      await ejecutarAutoArmado();
      return true;
    }
    if (task == kSentryAutoDisarmTaskName) {
      await ejecutarAutoDesarmado();
      return true;
    }

    // Rama del widget de bloqueo v244: el provider nativo encola el comando
    // (cmd via inputData) tras la confirmacion por doble toque. El resultado
    // se escribe a fichero para que el repintado nativo del widget lo lea.
    if (task == kQuickActionTaskName) {
      final cmd = (inputData?['cmd'] ?? '') as String;
      await CarLogBridge.log('QA-WIDGET cmd=$cmd recibido');
      if (cmd.isEmpty) return true;
      // v247 TRAZADOR: cada paso escribe en el fichero que el widget lee,
      // para diagnosticar donde muere el flujo sin adb.
      String res = 'error';
      Object? err;
      String extra = '';
      try {
        _widgetTrace('ini $cmd');
        await carQuickAction(cmd).timeout(const Duration(seconds: 25));
        res = 'OK';
      } catch (e) {
        err = e;
        // v248: fallos de red -> mensaje claro en el widget (antes moria en
        // silencio y parecia "no hace nada"). ClientException/SocketException
        // cubren DNS, sin cobertura y cortes de datos en segundo plano.
        if (e is TimeoutException) {
          extra = ' (timeout)';
        } else if (e.toString().contains('SocketException') ||
            e.toString().contains('ClientException') ||
            e.toString().contains('host lookup')) {
          extra = ' SIN INTERNET';
        } else {
          extra = ' (${e.runtimeType})';
        }
      }
      try {
        final icono = cmd == 'lock'
            ? 'Cerrado'
            : (cmd == 'unlock'
                ? 'Abierto'
                : (cmd == 'trunk' ? 'Maletero' : 'Todo abierto'));
        final n = DateTime.now();
        final hhmm =
            '${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';
        _widgetTrace('$icono $hhmm $res$extra');
        await CarLogBridge.log('QA-WIDGET resultado: $icono $res$extra');
      } catch (_) {}
      return true;
    }

    if (task == kDrivePollTaskName) {
      // Rama de conduccion: sondeo ligero cada 90s, SIN el backup diario
      // (eso solo tiene sentido en el ciclo normal de 15 min, no en cada
      // tramo de conduccion).
      try {
        await refreshVehicleDataInBackground();
      } catch (e) {
        await CarLogBridge.log('DRIVE-POLL FALLO: ' + e.toString());
      }
      // Reencadenar solo si CarDriveService sigue activo. Si ya se paro
      // (coche desconectado), la cadena muere aqui sin que nadie del lado
      // nativo tenga que cancelar nada explicitamente.
      if (await _drivingFlagActivo()) {
        await Workmanager().registerOneOffTask(
          kDrivePollUniqueName,
          kDrivePollTaskName,
          initialDelay: kDrivePollInterval,
          existingWorkPolicy: ExistingWorkPolicy.replace,
        );
      } else {
        await CarLogBridge.log('DRIVE-POLL fin de cadena (flag ya no activo)');
      }
      return true;
    }

    // Rama normal: el ciclo periodico de siempre.
    try {
      await refreshVehicleDataInBackground();
      // Si el coche esta conectado por Bluetooth pero la cadena rapida no
      // esta en marcha, se arranca aqui. Es el unico disparador que queda
      // tras retirar el foreground service (Play exigia declararlo con un
      // video de demostracion y revision manual). Contrapartida asumida:
      // hasta 15 min de retraso en empezar a sondear cada 90s, lo que tarde
      // este ciclo periodico en tocar.
      try {
        if (await _drivingFlagActivo()) {
          await CarLogBridge.log('DRIVE-CHAIN arrancando cadena rapida');
          await Workmanager().registerOneOffTask(
            kDrivePollUniqueName,
            kDrivePollTaskName,
            initialDelay: Duration.zero,
            existingWorkPolicy: ExistingWorkPolicy.keep,
          );
        }
      } catch (e) {
        await CarLogBridge.log('DRIVE-CHAIN no se pudo arrancar: ' + e.toString());
      }
      try {
        await BackupHelper.autoBackupIfDue(
          (k) => _storage.read(key: k),
          (k, v) => _storage.write(key: k, value: v),
        );
      } catch (e) {
        // Aislado en su propio try: el NPE conocido de autoBackupIfDue
        // (Context.checkPermission sobre null, visto 12 veces en el log
        // del 01-04/09/2026) no debe poder tirar todo el ciclo por la
        // borda cuando el refresco de arriba ya se completo bien.
        await CarLogBridge.log('autoBackupIfDue FALLO: ' + e.toString());
      }
      return true;
    } catch (e) {
      // Diagnostico de huecos de sondeo: si esto se registra, WorkManager
      // SI se ejecuto pero fallo (red, API, etc). Si en cambio hay un hueco
      // de horas sin NINGUNA linea (ni esta ni las de refresco normal), el
      // hueco es de WorkManager no llegando a ejecutarse en absoluto.
      await CarLogBridge.log('backgroundCallbackDispatcher FALLO: ' + e.toString());
      return false;
    }
  });
}

// ============================================================
// Android Auto: motor Dart headless invocado desde CarAppService.
// La pantalla del coche no puede hablar mTLS/HMAC en Kotlin, asi que
// reutiliza este entrypoint para ejecutar el codigo Dart existente.
// ============================================================
@pragma('vm:entry-point')
void carAppMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  await loadVehicleProfile();
  DartPluginRegistrant.ensureInitialized();
  const carChannel = MethodChannel('lmb10/carapp');
  carChannel.setMethodCallHandler((call) async {
    try {
      switch (call.method) {
        case 'refresh':
          await refreshVehicleDataInBackground();
          return true;
        case 'runRoutine':
          final args = Map<String, dynamic>.from(call.arguments as Map);
          final id = args['id'] as String?;
          if (id == null || id.isEmpty) return '';
          return await carRunRoutineById(id);
        case 'quickAction':
          final args = Map<String, dynamic>.from(call.arguments as Map);
          final action = args['action'] as String?;
          if (action == null || action.isEmpty) return false;
          return await carQuickAction(action);
      }
    } catch (_) {
      return false;
    }
    return false;
  });
  // Avisa a Kotlin de que el handler ya esta puesto; hasta entonces
  // la cola del CarBridge retiene los toques del usuario.
  try {
    await carChannel.invokeMethod('ready');
  } catch (_) {}
}

/// Ejecuta una rutina por id sin UI. Reutiliza RoutineEngine, que ya es
/// headless (lo usa routinesBackgroundTick desde WorkManager).
@pragma('vm:entry-point')
Future<String> carRunRoutineById(String id) async {
  final raw = await _storage.read(key: _sessionKey);
  if (raw == null) return '';
  final vin = await _storage.read(key: _vinKey) ?? '';
  final pin = await _storage.read(key: _pinKey) ?? '';
  if (vin.isEmpty || pin.isEmpty) return '';
  final routines = await RoutineStore.load();
  Routine? target;
  for (final r in routines) {
    if (r.id == id) {
      target = r;
      break;
    }
  }
  if (target == null) return '';
  try {
    final sessionMap = Map<String, String>.from(json.decode(raw) as Map);
    final session = SessionData.fromMap(sessionMap);
    final client = await crearClienteConSesion(session);
    final engine = RoutineEngine(client: client, vin: vin, pin: pin);
    final res = await engine.run(target);
    // Devuelve "done/total" para que el coche muestre "2 de 3" en vez de "hecho" a ciegas
    final total = res.done + res.failed + res.skipped;
    return '${res.done}/$total';
  } catch (_) {
    return '';
  }
}

/// Ejecuta un comando directo (accion rapida) desde el coche, sin UI.
/// Reutiliza el mismo patron de cliente que carRunRoutineById.
@pragma('vm:entry-point')
/// Motivo del ultimo fallo de carQuickAction, en lenguaje llano.
///
/// La funcion devolvia false en cuatro sitios distintos y desde fuera todos se
/// veian igual, asi que el widget solo podia decir "ERROR". Con el coche en un
/// garaje sin cobertura eso parece que la app esta rota, cuando lo unico que
/// pasa es que el coche no es alcanzable.
/// Accion del widget a la espera de confirmacion.
String? gWidgetArmado;
int gWidgetArmadoTs = 0;

String gQuickActionError = '';

String _motivoFallo(Object e) {
  final m = e.toString();
  if (m.contains('Error 71') || m.contains('Poor vehicle network')) {
    return 'Sin cobertura';
  }
  if (m.contains('Error 40') || m.contains('No such permission')) {
    return 'No disponible';
  }
  if (m.contains('Not logged in') || m.contains('token')) return 'Sesion caducada';
  if (m.contains('SocketException') || m.contains('TimeoutException')) {
    return 'Sin conexion';
  }
  return 'Error';
}

/// Solo LEE el estado del vehiculo, sin ejecutar ningun comando. Mismo
/// patron de reconstruccion de sesion que carQuickAction, para que las
/// pantallas que viven fuera del Dashboard (como Atajos) puedan saber si
/// el coche esta cerrado sin depender de que alguien se lo pase.
Future<VehicleStatus?> quickStatus() async {
  final raw = await _storage.read(key: _sessionKey);
  if (raw == null) return null;
  final vin = await _storage.read(key: _vinKey) ?? '';
  if (vin.isEmpty) return null;
  try {
    final sessionMap = Map<String, String>.from(json.decode(raw) as Map);
    final session = SessionData.fromMap(sessionMap);
    final c = await crearClienteConSesion(session);
    await c.getVehicleList();
    return await c.getVehicleStatus(vin);
  } catch (e) {
    await CarLogBridge.log('quickStatus FALLO: $e');
    return null;
  }
}

/// Devuelve el carType del VIN mirando la lista de vehiculos de la cuenta
/// (v217: el AC off lleva payload distinto segun el modelo).
Future<String> _carTypeForVin(LeapmotorApiClient c, String vin) async {
  try {
    final vehicles = await c.getVehicleList();
    for (final v in vehicles) {
      if (v.vin == vin) return v.carType;
    }
  } catch (_) {}
  return '';
}

Future<void> _widgetTrace(String msg) async {
  try {
    final n = DateTime.now();
    final hhmm =
        '${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';
    await File('/data/data/com.txurtxil.lpb10/files/lmb_widget_result.txt')
        .writeAsString('$hhmm $msg');
  } catch (_) {}
}

Future<bool> carQuickAction(String action) async {
  gQuickActionError = '';
  if (await modoSoloLectura()) {
    gQuickActionError = 'Modo solo lectura activado';
    await CarLogBridge.log('quickAction bloqueada (solo lectura): ' + action);
    return false;
  }
  final raw = await _storage.read(key: _sessionKey);
  if (raw == null) {
    gQuickActionError = 'Sin sesion';
    return false;
  }
  final vin = await _storage.read(key: _vinKey) ?? '';
  final pin = await _storage.read(key: _pinKey) ?? '';
  if (vin.isEmpty || pin.isEmpty) {
    gQuickActionError = 'Falta el PIN';
    return false;
  }
  try {
    final sessionMap = Map<String, String>.from(json.decode(raw) as Map);
    final session = SessionData.fromMap(sessionMap);
    final c = await crearClienteConSesion(session);
    switch (action) {
      case 'lock':          await c.lockVehicle(vin, pin); break;
      case 'unlock':        await c.unlockVehicle(vin, pin); break;
      case 'heat':          await c.quickHeat(vin, pin); break;
      case 'cool':          await c.quickCool(vin, pin); break;
      case 'defrost':       await c.windshieldDefrost(vin, pin); break;
      case 'find':          await c.findVehicle(vin, pin); break;
      case 'trunk':         await c.openTrunk(vin, pin); break;
      case 'trunk_close':   await c.closeTrunk(vin, pin); break;
      case 'sentry_on':     await c.sentryModeOn(vin, pin); break;
      case 'sentry_off':    await c.sentryModeOff(vin, pin); break;
      case 'preheat':       await c.batteryPreheatOn(vin, pin); break;
      case 'preheat_off':   await c.batteryPreheatOff(vin, pin); break;
      case 'wheel_heat':    await c.steeringWheelHeatOn(vin, pin); break;
      case 'charger_unlock': await c.unlockCharger(vin, pin); break;
      case 'ac_off': {
        final carType = await _carTypeForVin(c, vin);
        await c.acOff(vin, pin, carType: carType);
        break;
      }
      case 'sunshade_open':  await c.sunshadeOpen(vin, pin); break;
      case 'sunshade_close': await c.sunshadeClose(vin, pin); break;
      case 'windows_open':   await c.windowsOpen(vin, pin); break;
      case 'windows_close':  await c.windowsClose(vin, pin); break;
      case 'windows_20':     await c.windowsToPercent(vin, pin, 20); break;
      case 'windows_50':     await c.windowsToPercent(vin, pin, 50); break;
      case 'closeall':
        await c.closeTrunk(vin, pin);
        await Future.delayed(const Duration(milliseconds: 1200));
        await c.lockVehicle(vin, pin);
        break;
      case 'openall':
        // En serie y con pausa: dos comandos simultaneos el coche los encola mal.
        await c.openTrunk(vin, pin);
        await Future.delayed(const Duration(milliseconds: 1200));
        await c.unlockVehicle(vin, pin);
        break;
      default:
        await CarLogBridge.log('quickAction desconocida: $action');
        gQuickActionError = 'Accion desconocida';
        return false;
    }
    await CarLogBridge.log('quickAction OK: $action');
    return true;
  } catch (e) {
    await CarLogBridge.log('quickAction FALLO $action: $e');
    gQuickActionError = _motivoFallo(e);
    return false;
  }
}



// ============================================================
// Notificaciones locales: bateria baja, carga completa, coche
// desbloqueado inesperadamente, y aviso de coche abierto olvidado.
// ============================================================
const _notifStateKey = 'lm_notif_state_v1';
const _lastManualUnlockKey = 'lm_last_manual_unlock_ts';
const _lowBatteryThreshold = 20.0;
const _unlockedReminderMinutes = 15;

Future<FlutterLocalNotificationsPlugin> _initNotifications({bool requestPermission = true}) async {
  final plugin = FlutterLocalNotificationsPlugin();
  const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
  const iosInit = DarwinInitializationSettings(
    requestAlertPermission: true,
    requestBadgePermission: true,
    requestSoundPermission: true,
  );
  await plugin.initialize(
    settings: const InitializationSettings(
      android: androidInit,
      iOS: iosInit,
    ),
  );
  // requestPermission=false desde el ciclo de fondo (WorkManager): pedir el
  // permiso exige una Activity para mostrar el dialogo al usuario, y el
  // isolate de fondo no tiene ninguna. Confirmado con el log de un tester el
  // 08/09/2026: androidImpl?.requestNotificationsPermission() lanzaba
  // NullPointerException ahi y tumbaba el ciclo entero DESPUES de guardar
  // los datos mas importantes, pero ANTES de las rutinas programadas, el
  // centinela y persistir el token renovado. El permiso ya se pidio (o se
  // denego) cuando el usuario abrio la app; repetirlo en cada ciclo de
  // fondo no aporta nada, solo arriesga tumbar el ciclo.
  if (requestPermission) {
    final androidImpl = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await androidImpl?.requestNotificationsPermission();
  }
  return plugin;
}

Future<void> _showNotification(FlutterLocalNotificationsPlugin plugin, int id, String title, String body) async {
  const details = NotificationDetails(
    android: AndroidNotificationDetails('lpb10_alerts', 'Alertas del vehiculo', importance: Importance.high, priority: Priority.high),
  );
  await plugin.show(id: id, title: title, body: body, notificationDetails: details);
}

/// Marca que el ultimo bloqueo/desbloqueo lo hizo el usuario desde esta app,
/// para no notificar "desbloqueo inesperado" cuando ha sido el propio usuario.
Future<void> markManualLockAction() async {
  await _storage.write(key: _lastManualUnlockKey, value: DateTime.now().millisecondsSinceEpoch.toString());
}

Future<void> checkAndNotifyStateChanges(VehicleStatus status) async {
  final plugin = await _initNotifications(requestPermission: false);
  // v3.60.204: cada tipo de aviso se puede apagar desde Ajustes.
  // Por defecto todo activo; se lee una vez por ciclo.
  final nBateriaBaja = await notifBateriaBaja();
  final nCarga = await notifCargaCompleta();
  final nDesbloqueo = await notifDesbloqueo();
  final nAbierto = await notifAbierto();
  final nLlegadaCasa = await notifLlegadaCasa();
  final nPvpc = await notifPvpc();

  Map<String, dynamic> prevState = {};
  final raw = await _storage.read(key: _notifStateKey);
  if (raw != null) {
    try {
      prevState = Map<String, dynamic>.from(json.decode(raw) as Map);
    } catch (_) {}
  }

  final soc = status.preciseSoc ?? status.soc?.toDouble();
  final prevLocked = prevState['isLocked'] as bool?;
  final prevChargeCompleted = prevState['chargeCompleted'] as bool?;
  var lowBatteryNotified = prevState['lowBatteryNotified'] as bool? ?? false;
  var unlockedSinceTs = prevState['unlockedSinceTs'] as int?;
  var unlockReminderSent = prevState['unlockReminderSent'] as bool? ?? false;

  // -- 1) Bateria baja (con histeresis para no repetir en cada ciclo) --
  if (soc != null && nBateriaBaja) {
    if (soc <= _lowBatteryThreshold && !lowBatteryNotified) {
      await _showNotification(plugin, 1001, 'Bateria baja', 'Tu Leapmotor esta al ${soc.toStringAsFixed(0)}%.');
      lowBatteryNotified = true;
    } else if (soc > _lowBatteryThreshold + 5) {
      lowBatteryNotified = false; // se rearma al subir claramente por encima del umbral
    }
  }

  // -- 2) Carga completada --
  if (nCarga && status.chargeCompleted == true && prevChargeCompleted != true) {
    await _showNotification(plugin, 1002, 'Carga completada', 'Tu Leapmotor ha terminado de cargar (${soc?.toStringAsFixed(0) ?? '--'}%).');
  }

  // -- 3) Desbloqueo inesperado (no iniciado desde esta app en los ultimos 5 min) --
  if (nDesbloqueo && prevLocked == true && status.isLocked == false) {
    final lastManualRaw = await _storage.read(key: _lastManualUnlockKey);
    final lastManualTs = lastManualRaw != null ? int.tryParse(lastManualRaw) : null;
    final withinGrace = lastManualTs != null && (DateTime.now().millisecondsSinceEpoch - lastManualTs) < 5 * 60 * 1000;
    if (!withinGrace) {
      await _showNotification(plugin, 1003, 'Vehiculo desbloqueado', 'Tu Leapmotor se ha desbloqueado y no fue desde esta app.');
    }
  }

  // -- 4) Coche abierto olvidado (aparcado y desbloqueado durante mas de X minutos) --
  final parked = (status.speed ?? 0) <= 0.5;
  if (nAbierto && !status.isLocked && parked) {
    unlockedSinceTs ??= DateTime.now().millisecondsSinceEpoch;
    final elapsedMin = (DateTime.now().millisecondsSinceEpoch - unlockedSinceTs) / 60000;
    if (elapsedMin >= _unlockedReminderMinutes && !unlockReminderSent) {
      await _showNotification(plugin, 1004, 'Coche abierto', 'Tu Leapmotor lleva mas de $_unlockedReminderMinutes min desbloqueado y aparcado.');
      unlockReminderSent = true;
    }
  } else {
    unlockedSinceTs = null;
    unlockReminderSent = false;
  }

  // -- 5) Llegada a casa con bateria baja y sin enchufar (geocerca, N1) --
  // Aislado en su propio try: un fallo de GPS no debe tumbar el resto de
  // notificaciones ni el guardado de estado de mas abajo.
  try {
    if (nLlegadaCasa) await _geoHomeCheck(plugin, status, soc);
  } catch (e) {
    await CarLogBridge.log('geoHomeCheck FALLO: ' + e.toString());
  }

  // -- 6) Aviso de carga barata de manana (PVPC, N2) --
  // Aislado en su propio try: pedir los precios de manana toca la red (REE)
  // y un fallo ahi no debe tumbar el resto de notificaciones.
  try {
    if (nPvpc) await _pvpcAlertCheck(plugin, status, soc);
  } catch (e) {
    await CarLogBridge.log('pvpcAlertCheck FALLO: ' + e.toString());
  }

  await _storage.write(key: _notifStateKey, value: json.encode({
    'soc': soc,
    'isLocked': status.isLocked,
    'chargeCompleted': status.chargeCompleted,
    'lowBatteryNotified': lowBatteryNotified,
    'unlockedSinceTs': unlockedSinceTs,
    'unlockReminderSent': unlockReminderSent,
  }));
}

/// Comparativa de eficiencia: consumo medio (% cada 100 km) de esta semana
/// frente a la semana anterior.
///
/// Antes recorria TripPointStore.load(), el almacen corto en memoria, y por eso
/// la tarjeta mostraba "--" pese a haber semanas enteras de datos: el historico
/// de verdad vive en trips.jsonl. Ahora se apoya en DailyStats.weeks(), que lee
/// el archivo permanente y esta validado contra los datos reales (diferencia
/// 0,000 %/100 km frente al calculo directo).
class WeeklyEfficiency {
  final double? thisWeek;
  final double? lastWeek;
  final double kmThis;
  final double kmLast;
  WeeklyEfficiency({this.thisWeek, this.lastWeek, this.kmThis = 0, this.kmLast = 0});
}

Future<WeeklyEfficiency> computeWeeklyEfficiency() async {
  try {
    final dias = await DailyStats.sync();
    if (dias.isEmpty) return WeeklyEfficiency();
    final semanas = DailyStats.weeks(dias);
    if (semanas.isEmpty) return WeeklyEfficiency();

    final kNow = DailyStats.weekKey(DateTime.now());
    final kPrev = DailyStats.weekKey(DateTime.now().subtract(const Duration(days: 7)));

    DayAgg? buscar(String clave) {
      for (final w in semanas) {
        if (w.d == clave) return w;
      }
      return null;
    }

    final a = buscar(kNow);
    final b = buscar(kPrev);

    double? avg(DayAgg? w) {
      if (w == null || w.km < DailyStats.kMinKm) return null;
      final v = w.soc / w.km * 100.0;
      if (v < DailyStats.kMinAvg || v > DailyStats.kMaxAvg) return null;
      return v;
    }

    return WeeklyEfficiency(
      thisWeek: avg(a),
      lastWeek: avg(b),
      kmThis: a?.kmAll ?? 0,
      kmLast: b?.kmAll ?? 0,
    );
  } catch (_) {
    return WeeklyEfficiency();
  }
}

class WeeklyEfficiencyCard extends StatefulWidget {
  const WeeklyEfficiencyCard({super.key});

  @override
  State<WeeklyEfficiencyCard> createState() => _WeeklyEfficiencyCardState();
}

class _WeeklyEfficiencyCardState extends State<WeeklyEfficiencyCard> {
  WeeklyEfficiency _data = WeeklyEfficiency();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final d = await computeWeeklyEfficiency();
    if (mounted) setState(() => _data = d);
  }

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFFBFE0FA);
    const textColor = Color(0xFF0D3B66);

    String fmt(double? v) => v == null ? '--' : AppLocalizations.of(context)!.percentPer100kmFmt(v.toStringAsFixed(1));

    String? comparisonText;
    if (_data.thisWeek != null && _data.lastWeek != null) {
      final diff = _data.thisWeek! - _data.lastWeek!;
      comparisonText = diff <= 0
          ? AppLocalizations.of(context)!.betterThisWeekMsg
          : AppLocalizations.of(context)!.worseThisWeekMsg;
    }

    return Container(
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16)),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(AppLocalizations.of(context)!.weeklyEfficiencyTitle, style: const TextStyle(fontWeight: FontWeight.bold, color: textColor, fontSize: 15)),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(AppLocalizations.of(context)!.thisWeekLabel, style: const TextStyle(color: textColor, fontSize: 11)),
                Text(fmt(_data.thisWeek), style: const TextStyle(color: textColor, fontSize: 16, fontWeight: FontWeight.bold)),
              ]),
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(AppLocalizations.of(context)!.lastWeekLabel, style: const TextStyle(color: textColor, fontSize: 11)),
                Text(fmt(_data.lastWeek), style: const TextStyle(color: textColor, fontSize: 16, fontWeight: FontWeight.bold)),
              ]),
            ],
          ),
          if (comparisonText != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(comparisonText, style: const TextStyle(color: textColor, fontSize: 12, fontStyle: FontStyle.italic)),
            )
          else
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(AppLocalizations.of(context)!.needBothWeeksMsg, style: const TextStyle(color: textColor, fontSize: 11)),
            ),
        ],
      ),
    );
  }
}


Future<void> exportAnonymizedJson(BuildContext context, Vehicle vehicle) async {
  final chargeSessions = await ChargeHistoryStore.load();
  final tripPoints = await TripPointStore.load();
  final batteryHistory = await BatteryHistoryStore.load();
  final efficiency = await computeWeeklyEfficiency();

  final export = {
    'exportedAt': DateTime.now().toIso8601String(),
    'vehicleModel': vehicle.carType,
    'batteryHistory': batteryHistory,
    'chargeSessions': chargeSessions.map((s) => s.toMap()).toList(),
    'consumptionAvgPercentPer100km': TripPointStore.averageConsumptionPercentPer100km(tripPoints),
    'weeklyEfficiency': {'thisWeek': efficiency.thisWeek, 'lastWeek': efficiency.lastWeek},
    'note': 'Datos anonimizados: sin VIN, matricula, ubicacion GPS, nombre de usuario ni identificadores unicos del vehiculo.',
  };

  const encoder = JsonEncoder.withIndent('  ');
  final jsonStr = encoder.convert(export);

  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/lmb10_export_${DateTime.now().millisecondsSinceEpoch}.json');
  await file.writeAsString(jsonStr);

  await Share.shareXFiles([XFile(file.path)], text: 'Exportacion anonimizada de datos LMB10');
}

/// Accion pedida desde el widget de acciones rapidas: lmb10://action?cmd=lock
String? _actionFromUri(Uri? uri) {
  if (uri == null) return null;
  if (uri.host != 'action') return null;
  final cmd = uri.queryParameters['cmd'];
  return (cmd == null || cmd.isEmpty) ? null : cmd;
}

/// Callback de FONDO del widget: se ejecuta sin abrir la app, asi que funciona
/// con el movil bloqueado. Solo llega aqui lo que se dispara con
/// HomeWidgetBackgroundIntent (cerrar, clima). Abrir y maletero van por
/// HomeWidgetLaunchIntent a proposito, para que Android exija desbloqueo.
@pragma('vm:entry-point')
Future<void> widgetActionCallback(Uri? uri) async {
  final cmd = _actionFromUri(uri);
  if (cmd == null) return;
  await CarLogBridge.log('VIA-FONDO ' + cmd);

  // v251 (decision owner): ejecucion DIRECTA, sin armado/confirmacion.
  // El comando tarda: hay que verificar el PIN contra el servidor y luego
  // esperar al resultado. Sin aviso, el widget parece roto.
  Future<void> aviso(String t) async {
    try {
      await LmWidget.saveWidgetData<String>('qw_status', t);
    } catch (_) {}
    // v252 dejo UN SOLO widget (mini 2x1): cada repintado va en su propio
    // try/catch. Antes, un unico try compartido hacia que la excepcion de
    // LockWidgetProvider (eliminado en v252) abortara el repintado del mini
    // y no se viera nunca "enviando..." (issue #25).
    for (final w in [
      'QuickWidgetProvider',
      'MiniLockWidgetProvider',
    ]) {
      try {
        await LmWidget.updateWidget(androidName: w);
      } catch (_) {}
    }
  }
  await aviso('enviando...');
  final ok = await carQuickAction(cmd);
  await CarLogBridge.log('widget accion fondo ' + cmd + ' -> ' + ok.toString() +
      (ok ? '' : ' (' + gQuickActionError + ')'));
  await aviso(ok
      ? 'hecho'
      : (gQuickActionError.isEmpty ? 'Error' : gQuickActionError));
  // Los fallos se dejan mas tiempo: "Sin cobertura" hay que poder leerlo.
  await Future.delayed(Duration(seconds: ok ? 5 : 12));
  await aviso('');
}


void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await loadVehicleProfile();
  await _initNotifications();
  Workmanager().initialize(backgroundCallbackDispatcher, isInDebugMode: false);
  Workmanager().registerPeriodicTask(
    'lm_refresh_task',
    'lmRefreshVehicleData',
    frequency: const Duration(minutes: 15), // minimo permitido por Android
    constraints: Constraints(networkType: NetworkType.connected),
    existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
  );
  try {
    gPendingRoutineId = _routineIdFromUri(await LmWidget.initiallyLaunchedFromHomeWidget());
  } catch (_) {}
  try {
    await HomeWidget.registerBackgroundCallback(widgetActionCallback);
  } catch (_) {}
  try {
    LmWidget.registerInteractivityCallback(widgetActionCallback);
  } catch (_) {}
  try {
    _widgetCmdChannel.setMethodCallHandler(_handleWidgetCmdCall);
  } catch (_) {}
  try {
    final cmd0 = _actionFromUri(await LmWidget.initiallyLaunchedFromHomeWidget());
    if (cmd0 != null) {
      await CarLogBridge.log('VIA-ARRANQUE ' + cmd0);
      // La Activity solo arranca tras desbloquear, asi que esto se ejecuta ya
      // con el usuario autenticado.
      unawaited(carQuickAction(cmd0));
    }
  } catch (_) {}
  LmWidget.widgetClicked.listen((uri) {
    final id = _routineIdFromUri(uri);
    if (id != null) {
      gPendingRoutineId = id;
      gOnRoutinePending?.call();
    }
    final cmd = _actionFromUri(uri);
    if (cmd != null) {
      unawaited(CarLogBridge.log('VIA-CLIC ' + cmd));
      unawaited(carQuickAction(cmd));
    }
  });
  // Deteccion de conduccion en iOS (v160): no hay evento BT del sistema,
  // asi que se usa un stream de ubicacion de bajo consumo que continua en
  // segundo plano. Solo arranca si el usuario lo activo en Ajustes.
  if (Platform.isIOS) {
    IosDriveDetector.onSondeo = refreshVehicleDataInBackground;
    unawaited(IosDriveDetector.arrancarSiActivo());
  }
  runApp(const LPB10App());
}

class LPB10App extends StatelessWidget {
  const LPB10App({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'LMB10',
      theme: ThemeData.dark().copyWith(scaffoldBackgroundColor: Colors.black),
      scaffoldMessengerKey: kCmdMessengerKey,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const SplashScreen(),
    );
  }
}

// ============================================================
// Splash: intenta restaurar sesion guardada antes de pedir login
// ============================================================
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  @override
  void initState() {
    super.initState();
    _tryRestore();
  }

  Future<void> _tryRestore() async {
    // v173: rastro de arranque con version, para fechar los carlogs.
    try {
      await CarLogBridge.log('ARRANQUE v' + await AboutScreen.appVersion());
    } catch (_) {}
    if (!await welcomeAccepted()) {
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => WelcomeScreen(
              onAccept: () => Navigator.of(context).pop())));
    }
    if (!await hasClientCert()) {
      if (!mounted) return;
      await Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const CertImportScreen()));
      if (!mounted) return;
      if (!await hasClientCert()) { _goToLogin(); return; }
    }
    for (var intento = 1; intento <= 2; intento++) {
    try {
      final raw = await _storage.read(key: _sessionKey);
      if (raw == null) {
        await CarLogBridge.log('AUTOLOGIN: sin sesion guardada, a login');
        _goToLogin();
        return;
      }
      final sessionMap = Map<String, String>.from(json.decode(raw) as Map);
      final session = SessionData.fromMap(sessionMap);

      final client = await crearClienteConSesion(session);

      var vehicles = await client.getVehicleList();
      // v213: autologin con exito -> resetea el contador de fallos de token.
      // beta.40 (Z212): tambien la marca temporal de la ventana.
      try {
        await _storage.delete(key: _fallosTokenKey);
        await _storage.delete(key: _fallosTokenTsKey);
      } catch (_) {}
      if (vehicles.isEmpty) {
        // v246: cuenta solo-compartida: vehiculo virtual desde la bandeja
        final invs = await client.getShareInvitations();
        if (invs.isEmpty) throw Exception('Sin vehiculos');
        vehicles = [
          Vehicle.fromDict({
            'vin': invs.first.vin,
            'carType': invs.first.carType,
            'carname': invs.first.carAlias,
          })
        ];
        client.injectVehicle(vehicles.first);
      }

      final savedVin = await _storage.read(key: _vinKey);
      final vehicle = vehicles.firstWhere((v) => v.vin == savedVin, orElse: () => vehicles.first);
      final pin = await _storage.read(key: _pinKey) ?? '';

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => DashboardScreen(client: client, vehicle: vehicle, pin: pin)),
      );
      return;
    } catch (e) {
      // v172/v173/v213: (ver historia en Z-canon). beta.40 (Z212):
      // - el contador usa VENTANA TEMPORAL de 60 min: antes persistia para
      //   siempre y '5 fallos consecutivos' se acumulaban durante dias,
      //   purgando sesiones VALIDAS.
      // - si la sesion se CONSERVA, se reintenta una vez a los 4 s antes de
      //   mostrar login: el 17 transitorio del servidor ya no manda a login
      //   en el primer fallo ('me logueo cada vez que abro la app').
      var fallosToken = 0;
      if (debeBorrarSesion(e)) {
        final ahora = DateTime.now().millisecondsSinceEpoch;
        final tsAnterior =
            int.tryParse(await _storage.read(key: _fallosTokenTsKey) ?? '') ?? 0;
        // Ventana de 60 min: si el ultimo fallo es mas antiguo, racha nueva.
        fallosToken = (ahora - tsAnterior > 60 * 60 * 1000)
            ? 1
            : (int.tryParse(await _storage.read(key: _fallosTokenKey) ?? '') ?? 0) +
                1;
        await _storage.write(key: _fallosTokenKey, value: fallosToken.toString());
        await _storage.write(key: _fallosTokenTsKey, value: ahora.toString());
      }
      final borrar = debeBorrarSesionContado(e, fallosToken);
      try {
        await CarLogBridge.log('AUTOLOGIN FALLO (intento $intento/2) (' +
            e.runtimeType.toString() +
            '): ' +
            e.toString() +
            (borrar
                ? ' -> SESION BORRADA'
                : ' -> sesion conservada' +
                    (fallosToken > 0 ? ' (fallo $fallosToken/5 de token)' : '')));
      } catch (_) {}
      if (borrar) {
        await _storage.delete(key: _sessionKey);
        await _storage.delete(key: _fallosTokenKey);
        await _storage.delete(key: _fallosTokenTsKey);
        _goToLogin();
        return;
      }
      if (intento == 1) {
        // Sesion conservada: esperar 4 s y reintentar antes de rendir login.
        await Future.delayed(const Duration(seconds: 4));
        continue;
      }
      // 2 intentos fallidos con sesion conservada: login como ultimo recurso.
      // La sesion queda guardada; al reabrir la app el autologin reintenta.
      _goToLogin();
      return;
    }
    }
  }

  void _goToLogin() {
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const LoginScreen()));
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: Center(child: CircularProgressIndicator()));
  }
}

// ============================================================
// Login
// ============================================================
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  bool _obscurePass = true;
  bool _obscurePin = true;
  final _pinCtrl = TextEditingController();
  bool _loading = false;
  bool _rememberPin = false;
  String? _error;

  /// Credenciales para la revision de Google Play. No son un secreto: se
  /// declaran en la ficha de la Console. Deliberadamente poco obvias para que
  /// nadie las teclee por casualidad y crea que ve datos de su coche.
  static const _demoUser = 'revision@lmb10.app';
  static const _demoPass = 'DemoLMB10-2026';

  Future<void> _doLogin() async {
    final esLoc = Localizations.localeOf(context).languageCode == 'es';
    setState(() { _loading = true; _error = null; });

    if (_emailCtrl.text.trim() == _demoUser &&
        _passCtrl.text.trim() == _demoPass) {
      // Sin createStaticClient: necesita el certificado y en una instalacion
      // limpia deja la pantalla colgada.
      final client = LeapmotorApiClient.demo();
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(
        builder: (_) => DashboardScreen(
          client: client,
          vehicle: Vehicle(
              vin: 'DEMO0000000000000',
              carType: 'b10',
              nickName: esLoc ? 'Vehiculo de ejemplo' : 'Demo vehicle'),
          pin: '0000',
        ),
      ));
      return;
    }

    try {
      if (!await hasClientCert()) {
        throw Exception(esLoc
            ? 'Falta el certificado de cliente. Ve a Ajustes > Certificado.'
            : 'Client certificate missing. Go to Settings > Certificate.');
      }
      final staticClient = await createStaticClient();
      final client = LeapmotorApiClient(staticClient);
      await client.login(_emailCtrl.text.trim(), _passCtrl.text.trim());
      var vehicles = await client.getVehicleList();
      if (vehicles.isEmpty) {
        // v242: cuenta solo compartida (sin vehiculo propio). Si tiene
        // invitaciones pendientes, entramos con un vehiculo virtual desde
        // la primera invitacion para poder llegar a la bandeja.
        final invs = await client.getShareInvitations();
        if (invs.isEmpty) {
          throw Exception('No se encontro ningun vehiculo asociado a la cuenta.');
        }
        vehicles = [
          Vehicle.fromDict({
            'vin': invs.first.vin,
            'carType': invs.first.carType,
            'carname': invs.first.carAlias,
          })
        ];
        client.injectVehicle(vehicles.first);
      }

      final session = client.exportSession();
      await _storage.write(key: _sessionKey, value: json.encode(session.toMap()));
      await _storage.write(key: _vinKey, value: vehicles.first.vin);
      if (_rememberPin && _pinCtrl.text.trim().isNotEmpty) {
        await _storage.write(key: _pinKey, value: _pinCtrl.text.trim());
      } else {
        await _storage.delete(key: _pinKey);
      }

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => DashboardScreen(client: client, vehicle: vehicles.first, pin: _pinCtrl.text.trim()),
        ),
      );
    } catch (e) {
      setState(() { _error = e.toString(); _loading = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(AppLocalizations.of(context)!.loginScreenTitle)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          children: [
            TextField(controller: _emailCtrl, decoration: InputDecoration(labelText: AppLocalizations.of(context)!.emailLabel)),
            const SizedBox(height: 16),
            TextField(
              controller: _passCtrl,
              obscureText: _obscurePass,
              decoration: InputDecoration(
                labelText: AppLocalizations.of(context)!.passwordLabel,
                suffixIcon: IconButton(
                  icon: Icon(_obscurePass ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => _obscurePass = !_obscurePass),
                ),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _pinCtrl,
              obscureText: _obscurePin,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: AppLocalizations.of(context)!.pinLabel,
                helperText: AppLocalizations.of(context)!.pinHelper,
                suffixIcon: IconButton(
                  icon: Icon(_obscurePin ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => _obscurePin = !_obscurePin),
                ),
              ),
            ),
            CheckboxListTile(
              value: _rememberPin,
              onChanged: (v) => setState(() => _rememberPin = v ?? false),
              title: Text(AppLocalizations.of(context)!.rememberPinTitle),
              subtitle: Text(AppLocalizations.of(context)!.rememberPinSubtitle),
              controlAffinity: ListTileControlAffinity.leading,
            ),
            const SizedBox(height: 8),
            _loading
                ? const CircularProgressIndicator()
                : ElevatedButton(onPressed: _doLogin, child: Text(AppLocalizations.of(context)!.loginButton)),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(_error!, style: const TextStyle(color: Colors.red)),
              ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// Dashboard
// ============================================================
class DashboardScreen extends StatefulWidget {
  final LeapmotorApiClient client;
  final Vehicle vehicle;
  final String pin;
  const DashboardScreen({super.key, required this.client, required this.vehicle, required this.pin});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  VehicleStatus? _status;
  double? _extTemp;
  String? _transientError;
  bool _refreshing = false;
  int _unreadMsgs = 0;
  DateTime? _lastFetched;
  Timer? _autoRefreshTimer;
  Timer? _tickTimer;
  late String _sessionPin;
  bool _showMap = true;

  @override
  void initState() {
    super.initState();
    _sessionPin = widget.pin;
    gOnRoutinePending = () { if (mounted) _maybeRunPendingRoutine(); };
    loadShowMapSetting().then((v) { if (mounted) setState(() => _showMap = v); });
    _loadStatus();
    _refreshUnread();
    Weather.outdoorTemp().then((t) { if (mounted) setState(() => _extTemp = t); });
    _autoRefreshTimer = Timer.periodic(const Duration(seconds: 90), (_) => _loadStatus());
    _tickTimer = Timer.periodic(const Duration(seconds: 30), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    _tickTimer?.cancel();
    super.dispose();
  }

  bool _isTransientNetworkError(Object e) =>
      e is SocketException || e.toString().toLowerCase().contains('socketexception') || e.toString().toLowerCase().contains('failed host lookup');

  VehicleStatus? _previousStatus;

  Future<void> _updateChargeAndTripHistory(VehicleStatus s) async {
    final soc = s.preciseSoc ?? s.soc?.toDouble();
    if (soc == null) return;

    // Rescata cualquier sesion huerfana antes de la deteccion normal.
    await ChargeHistoryStore.reconcileOpenSession(
      isPluggedIn: s.isPluggedIn,
      chargeCompleted: s.chargeCompleted == true,
      currentSoc: soc,
    );
    final wasCharging = _previousStatus?.isCharging ?? false;
    if (!wasCharging && s.isCharging) {
      await ChargeHistoryStore.startSession(soc);
    } else if (wasCharging && !s.isCharging) {
      await ChargeHistoryStore.endSession(soc);
    }

    // N3: grabar tambien en carga, con tension/corriente (ver nota en
    // refreshVehicleDataInBackground).
    if (s.totalMileage != null) {
      final te = await ExteriorTemp.obtener(s.latitude, s.longitude);
      await TripPointStore.addPoint(s.totalMileage!, soc,
          lat: s.latitude, lon: s.longitude,
          v: rawNum(s.raw['batteryVoltage']),
          a: rawNum(s.raw['batteryCurrent']),
          t: rawNum(s.raw['minBatteryTemp']),
          te: te);
      TelemetryPush.enviar(soc: soc, km: s.totalMileage!,
          v: rawNum(s.raw['batteryVoltage']),
          a: rawNum(s.raw['batteryCurrent']),
          tBat: rawNum(s.raw['minBatteryTemp']), tExt: te,
          lat: s.latitude, lon: s.longitude,
          cargando: s.isCharging);
    }
    _previousStatus = s;
  }

  Future<void> _maybeRunPendingRoutine() async {
    final id = gPendingRoutineId;
    if (id == null) return;
    gPendingRoutineId = null;
    final pin = await _resolvePin();
    if (pin == null || pin.isEmpty) return;
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => RoutinesScreen(
        client: widget.client,
        vin: widget.vehicle.vin,
        pin: pin,
        status: _status,
        autoRunId: id,
      ),
    ));
    _loadStatus();
  }

  Future<void> _refreshUnread() async {
    try {
      final n = await widget.client.getUnreadMessageCount();
      final seen = int.tryParse(await _storage.read(key: 'lm_msgs_seen_v1') ?? '0') ?? 0;
      final pending = (n - seen) < 0 ? 0 : (n - seen);
      if (mounted) setState(() => _unreadMsgs = pending);
    } catch (_) {}
  }

  Future<void> _markMessagesSeen() async {
    try {
      final n = await widget.client.getUnreadMessageCount();
      await _storage.write(key: 'lm_msgs_seen_v1', value: '$n');
      if (mounted) setState(() => _unreadMsgs = 0);
    } catch (_) {}
  }

  Future<void> _loadStatus({bool retryOnTransient = true}) async {
    // v247: timeout global de 30s en la carga inicial. Una cuenta compartida
    // puede colgar alguna llamada (retry silencioso) -> degrada a panel
    // parcial en vez de reloj de arena eterno.
    try {
      await _loadStatusImpl(retryOnTransient: retryOnTransient)
          .timeout(const Duration(seconds: 30));
    } on TimeoutException {
      CarLogBridge.log('DASHBOARD TIMEOUT carga inicial -> panel parcial');
      if (mounted) setState(() { _refreshing = false; });
    }
  }

  Future<void> _loadStatusImpl({bool retryOnTransient = true}) async {
    CarLogBridge.log('DASHBOARD loadStatus inicio');
    setState(() { _refreshing = true; _transientError = null; });
    try {
      final status = await widget.client.getVehicleStatus(widget.vehicle.vin);
      setState(() { _status = status; _refreshing = false; _lastFetched = DateTime.now(); _transientError = null; });
      _refreshUnread();
      _maybeRunPendingRoutine();
      await _pushToHomeWidget(status);
      await _updateChargeAndTripHistory(status);
      await checkAndNotifyStateChanges(status);
    } catch (e) {
      if (_isTransientNetworkError(e) && retryOnTransient) {
        // Fallo de red puntual (sin datos, tunel, etc.) -> reintenta una vez tras 3s
        await Future.delayed(const Duration(seconds: 3));
        if (!mounted) return;
        await _loadStatus(retryOnTransient: false);
        return;
      }
      // v246: cuenta compartida sin permiso para este dato -> degrada en
      // silencio y mantiene el panel con lo ultimo conocido.
      if (e.toString().contains('No such permission') ||
          e.toString().contains('Error 40')) {
        setState(() {
          _refreshing = false;
          _transientError = null;
        });
        return;
      }
      // Mantiene el ultimo estado conocido visible; solo muestra un aviso discreto
      setState(() {
        _refreshing = false;
        _transientError = _isTransientNetworkError(e)
            ? 'Sin conexion con el servidor (reintentando en segundo plano)'
            : e.toString();
      });
    }
  }

  String get _lastUpdatedLabel {
    if (_lastFetched == null) return '';
    final diff = DateTime.now().difference(_lastFetched!);
    if (diff.inSeconds < 60) return AppLocalizations.of(context)!.lastUpdatedSeconds(diff.inSeconds);
    return AppLocalizations.of(context)!.lastUpdatedMinutes(diff.inMinutes);
  }

  // #44/#36: flags 1693-1696, abierta = 1 o 2 (Mate B10: 2; Z253).
  bool? _anyWindowOpen(VehicleStatus s) => anyWindowOpen(
        [s.windowFlState, s.windowFrState, s.windowRlState, s.windowRrState],
        [s.windowFlPercent, s.windowFrPercent, s.windowRlPercent, s.windowRrPercent],
      );

  String _chargeStateLabel(VehicleStatus s, AppLocalizations t) {
    if (s.isCharging) {
      // Issue #37: mostrar tambien la potencia entrante, como la tarjeta
      // inferior, para que el tile no contradiga al resto de la home.
      final kw = s.batteryPowerKw;
      if (kw != null && kw.abs() >= 0.1) {
        return '${t.chargingLabel} ${kw.abs().toStringAsFixed(1)} kW';
      }
      return t.chargingLabel;
    }
    if (s.isPluggedIn) return t.notChargingLabel;
    return t.disconnectedLabel;
  }

  Future<String?> _resolvePin() async {
    if (_sessionPin.isNotEmpty) return _sessionPin;
    final ctrl = TextEditingController();
    var _obsc = true;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppLocalizations.of(context)!.pinDialogTitle),
        content: StatefulBuilder(
          builder: (ctx2, setSt) => TextField(
            controller: ctrl,
            obscureText: _obsc,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: 'PIN',
              suffixIcon: IconButton(
                icon: Icon(_obsc ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setSt(() => _obsc = !_obsc),
              ),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(AppLocalizations.of(context)!.pinDialogCancel)),
          TextButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: Text(AppLocalizations.of(context)!.pinDialogAccept)),
        ],
      ),
    );
    if (result != null && result.isNotEmpty) {
      setState(() => _sessionPin = result);
    }
    return result;
  }

  /// Ejecuta un comando lanzado desde un icono interactivo del panel
  /// (sugerencia de betatesters, v3.60.189). Respeta el modo solo lectura,
  /// pide confirmacion si el ajuste "Confirmar comandos remotos" esta activo
  /// (viene activado por defecto, para que un toque accidental en el panel
  /// no abra el coche), resuelve el PIN si hace falta y refresca el panel
  /// al terminar.
  Future<void> _tileComando(
    String tituloEs,
    String tituloEn,
    Future<void> Function(String pin) comando, {
    bool marcaCandado = false,
  }) async {
    final es = Localizations.localeOf(context).languageCode == 'es';
    final titulo = es ? tituloEs : tituloEn;
    if (await modoSoloLectura()) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(es
              ? '$titulo: modo solo lectura activado'
              : '$titulo: read-only mode is on')));
      return;
    }
    if (await confirmarComandos()) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(es ? 'Confirmar comando' : 'Confirm command'),
          content: Text(es ? 'Ejecutar "$titulo"?' : 'Run "$titulo"?'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(es ? 'Cancelar' : 'Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(es ? 'Ejecutar' : 'Run')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final pin = await _resolvePin();
    if (pin == null || pin.isEmpty || !mounted) return;
    try {
      if (marcaCandado) await markManualLockAction();
      await comando(pin);
      await _loadStatus();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$titulo: $e')));
    }
  }

  Future<void> _logout() async {
    await _storage.delete(key: _sessionKey);
    await _storage.delete(key: _pinKey);
    await _storage.delete(key: _vinKey);
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: widget.client.modoDemo ? const Color(0xFF8A5A12) : null,
        title: Text(widget.client.modoDemo
            ? (Localizations.localeOf(context).languageCode == 'es'
                ? 'MODO DEMO - datos de ejemplo'
                : 'DEMO MODE - sample data')
            : (widget.vehicle.nickName ??
                AppLocalizations.of(context)!.dashboardDefaultTitle)),
        actions: [
          IconButton(
            icon: _refreshing
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
            onPressed: _refreshing ? null : () { _loadStatus(); EfficiencyHero.refreshTick.value++; },
            tooltip: AppLocalizations.of(context)!.refreshTooltip,
          ),
          IconButton(
            tooltip: Localizations.localeOf(context).languageCode == 'es' ? 'Rutinas' : 'Routines',
            icon: const Icon(Icons.auto_awesome_motion_outlined),
            onPressed: () async {
              final pin = await _resolvePin();
              if (pin == null || pin.isEmpty) return;
              if (!mounted) return;
              await Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => RoutinesScreen(client: widget.client, vin: widget.vehicle.vin, pin: pin, status: _status),
              ));
              _loadStatus();
            },
          ),
          IconButton(
            tooltip: Localizations.localeOf(context).languageCode == 'es' ? 'Mensajes' : 'Messages',
            icon: Badge(
              isLabelVisible: _unreadMsgs > 0,
              label: Text(_unreadMsgs > 9 ? '9+' : '$_unreadMsgs'),
              child: const Icon(Icons.mail_outline),
            ),
            onPressed: () async {
              await Navigator.of(context).push(MaterialPageRoute(builder: (_) => MessagesScreen(client: widget.client)));
              await _markMessagesSeen();
            },
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.settings_outlined),
            tooltip: AppLocalizations.of(context)!.settingsTooltip,
            onSelected: (v) async {
              final es = Localizations.localeOf(context).languageCode == 'es';
              switch (v) {
                case 'settings':
                  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => SettingsScreen(client: widget.client, vehicle: widget.vehicle)));
                  final s = await loadShowMapSetting();
                  if (mounted) setState(() => _showMap = s);
                  break;
                case 'shareUsers':
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => ShareUsersScreen(client: widget.client, vehicle: widget.vehicle)));
                  break;
                case 'guard':
                  final pin = await _resolvePin();
                  if (pin == null || pin.isEmpty) return;
                  if (!mounted) return;
                  await Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => GuardModeScreen(client: widget.client, vehicle: widget.vehicle, pin: pin)),
                  );
                  _loadStatus();
                  break;
                case 'debug':
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => DebugStatusScreen(client: widget.client, vehicle: widget.vehicle)),
                  );
                  break;
              }
            },
            itemBuilder: (context) {
              final es = Localizations.localeOf(context).languageCode == 'es';
              return [
                PopupMenuItem(value: 'settings', child: ListTile(dense: true, leading: const Icon(Icons.tune), title: Text(AppLocalizations.of(context)!.settingsTooltip))),
                const PopupMenuDivider(),
                PopupMenuItem(value: 'guard', child: ListTile(dense: true, leading: const Icon(Icons.shield_outlined), title: Text(AppLocalizations.of(context)!.guardModeButton))),
                PopupMenuItem(value: 'shareUsers', child: const ListTile(dense: true, leading: Icon(Icons.people_outline), title: Text('Usuarios con acceso'))),
                PopupMenuItem(value: 'debug', child: ListTile(dense: true, leading: const Icon(Icons.bug_report_outlined), title: Text(AppLocalizations.of(context)!.debugButton))),
              ];
            },
          ),
          IconButton(
            icon: const Icon(Icons.eco_outlined),
            tooltip: Localizations.localeOf(context).languageCode == 'es' ? 'Coach de eficiencia' : 'Efficiency coach',
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => EfficiencyCoachScreen(status: _status),
            )),
          ),
          IconButton(
            icon: const Icon(Icons.info_outline),
            tooltip: AppLocalizations.of(context)!.aboutTooltip,
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AboutScreen())),
          ),
          IconButton(icon: const Icon(Icons.logout), onPressed: _logout, tooltip: AppLocalizations.of(context)!.logoutTooltip),
        ],
      ),
      body: s == null
          ? (_transientError != null
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_transientError!, style: const TextStyle(color: Colors.red))))
              : const Center(child: CircularProgressIndicator()))
          : RefreshIndicator(
              onRefresh: () => _loadStatus(),
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                    12, 12, 12, 12 + MediaQuery.of(context).padding.bottom),
                children: [
                  if (_transientError != null)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(color: Colors.amber.withOpacity(0.15), borderRadius: BorderRadius.circular(8)),
                      child: Text(_transientError!, style: const TextStyle(color: Colors.amber, fontSize: 12)),
                    ),
                  _CarImageCard(
                    client: widget.client,
                    vehicle: widget.vehicle,
                    soc: s.preciseSoc ?? s.soc?.toDouble(),
                  ),
                  (_showMap && s.latitude != null && s.longitude != null)
                      ? Column(children: [
                          LocationCard(latitude: s.latitude!, longitude: s.longitude!),
                          if (s.preciseSoc != null) _abrpButton(context, s),
                        ])
                      : (_showMap ? const SizedBox(height: 60, child: Center(child: Text('Sin datos de ubicacion'))) : const SizedBox.shrink()),
                  if (_showMap) const SizedBox(height: 6),
                  const EfficiencyHero(),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Text(_lastUpdatedLabel, style: const TextStyle(fontSize: 11, color: Colors.grey)),
                  ),
                  const SizedBox(height: 6),
                  _buildTileGrid(s),
                  const SizedBox(height: 12),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.settings),
                    label: Text(AppLocalizations.of(context)!.controlsButton),
                    style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: () async {
                      final pin = await _resolvePin();
                      if (pin == null || pin.isEmpty) return;
                      if (!mounted) return;
                      await Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => ControlsScreen(client: widget.client, vehicle: widget.vehicle, pin: pin),
                        ),
                      );
                      _loadStatus();
                    },
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.route_outlined),
                    label: Text(Localizations.localeOf(context).languageCode == 'es'
                        ? 'Ultimas rutas'
                        : 'Recent trips'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const TripListScreen())),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.insights_outlined),
                    label: Text(Localizations.localeOf(context).languageCode == 'es'
                        ? 'Informe de consumo'
                        : 'Consumption report'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const InformeConsumoScreen())),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.system_update_alt),
                    label: Text(Localizations.localeOf(context).languageCode == 'es'
                        ? 'Software del vehiculo'
                        : 'Vehicle software'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => SoftwareScreen(client: widget.client, vehicle: widget.vehicle))),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.group_add_outlined),
                    label: Text(Localizations.localeOf(context).languageCode == 'es'
                        ? 'Coches compartidos'
                        : 'Shared vehicles'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => ShareScreen(client: widget.client))),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.people_outline),
                    label: Text(Localizations.localeOf(context).languageCode == 'es'
                        ? 'Usuarios con acceso'
                        : 'Users with access'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => ShareUsersScreen(client: widget.client, vehicle: widget.vehicle))),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.navigation_outlined, size: 18),
                    label: Text(Localizations.localeOf(context).languageCode == 'es'
                        ? 'Enviar destino al coche'
                        : 'Send destination to car'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => SendDestinationScreen(client: widget.client, vehicle: widget.vehicle))),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.build_outlined, size: 18),
                    label: Text(Localizations.localeOf(context).languageCode == 'es' ? 'Mantenimiento' : 'Maintenance'),
                    onPressed: () {
                      Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => const MaintenanceScreen()));
                    },
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.sensors, size: 18),
                    label: Text(Localizations.localeOf(context).languageCode == 'es'
                        ? 'Telemetria (MQTT/webhook)'
                        : 'Telemetry (MQTT/webhook)'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const TelemetryPushScreen())),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.security, size: 18),
                    label: Text(Localizations.localeOf(context).languageCode == 'es' ? 'Modo Centinela' : 'Sentry Mode'),
                    onPressed: () async {
                      final pin = await _resolvePin();
                      if (pin == null || pin.isEmpty) return;
                      if (!mounted) return;
                      await Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => SentryScreen(vin: widget.vehicle.vin, pin: pin),
                        ),
                      );
                      _loadStatus();
                    },
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.ac_unit, size: 18),
                    label: Text(AppLocalizations.of(context)!.preconditioningButton),
                    onPressed: () async {
                      final pin = await _resolvePin();
                      if (pin == null || pin.isEmpty) return;
                      if (!mounted) return;
                      await Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => PreconditioningScreen(client: widget.client, vehicle: widget.vehicle, pin: pin),
                        ),
                      );
                      _loadStatus();
                    },
                  ),
                      const SizedBox(height: 12),
                      BatteryWidgetCard(
                        currentSoc: s.preciseSoc ?? s.soc?.toDouble(),
                        remainingRange: s.liveRemainingRange,
                        isLocked: s.isLocked,
                        lastUpdated: _lastFetched,
                      ),
                      const SizedBox(height: 12),
                      ConsumptionCard(reportedRange: s.liveRemainingRange, currentSoc: s.preciseSoc ?? s.soc?.toDouble()),
                      const SizedBox(height: 12),
                      const EnergyCostCard(),

                      const ChargeHistoryCard(),
                      const SizedBox(height: 12),
                      const WeeklyEfficiencyCard(),
                      const SizedBox(height: 12),
                      PowerCard(status: s),
                      const SizedBox(height: 12),
                      TirePressureCard(status: s, carType: widget.vehicle.carType),
                      const SizedBox(height: 16),
                ],
              ),
            ),
    );
  }

  Widget _buildMap(VehicleStatus s) {
    if (s.latitude == null || s.longitude == null) {
      return const SizedBox(height: 90, child: Center(child: Text('Sin datos de ubicacion')));
    }
    final point = LatLng(s.latitude!, s.longitude!);
    return GestureDetector(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => FullMapScreen(latitude: s.latitude!, longitude: s.longitude!)),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          height: 140,
          child: Stack(
            children: [
              FlutterMap(
                options: MapOptions(
                  initialCenter: point,
                  initialZoom: 14.0,
                  interactionOptions: const InteractionOptions(flags: InteractiveFlag.none),
                ),
                children: [
                  // CARTO empezo a exigir clave de API en sus mosaicos raster
                  // el 26-28/08/2026 y sin ella pinta una marca de agua "API
                  // KEY REQUIRED" encima del mapa (confirmado por testers el
                  // 04/09/2026). OpenStreetMap directo no necesita clave.
                  TileLayer(
                    urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.txurtxil.lpb10',
                  ),
                  MarkerLayer(markers: [
                    Marker(point: point, width: 34, height: 34, child: const Icon(Icons.directions_car, color: Colors.deepPurple, size: 26)),
                  ]),
                ],
              ),
              Positioned(
                right: 6, top: 6,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(color: Colors.black.withOpacity(0.55), borderRadius: BorderRadius.circular(6)),
                  child: const Icon(Icons.open_in_full, color: Colors.white, size: 16),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTileGrid(VehicleStatus s) {
    final soc = s.preciseSoc?.toStringAsFixed(1) ?? s.soc?.toString() ?? '--';
    final t = AppLocalizations.of(context)!;
    final tiles = <_TileData>[
      _TileData(Icons.battery_full, '$soc%', t.tileBattery),
      _TileData(Icons.social_distance, '${s.liveRemainingRange ?? '--'} km', t.tileAutonomy),
      // Iconos interactivos (v3.60.189, betatesters): el candado abre o
      // cierra el coche segun su estado, el maletero abre/cierra y el
      // estado de carga libera el cargador cuando hay algo enchufado.
      // Todos pasan por _tileComando: modo solo lectura, confirmacion
      // opcional y PIN.
      _TileData(
        s.isLocked ? Icons.lock : Icons.lock_open,
        s.isLocked ? t.lockedLabel : t.unlockedLabel,
        t.tileLock,
        onTap: () => s.isLocked
            ? _tileComando('Abrir coche', 'Unlock car',
                (pin) => widget.client.unlockVehicle(widget.vehicle.vin, pin),
                marcaCandado: true)
            : _tileComando('Cerrar coche', 'Lock car',
                (pin) => widget.client.lockVehicle(widget.vehicle.vin, pin),
                marcaCandado: true),
      ),
      _TileData(
        Icons.ev_station,
        _chargeStateLabel(s, t),
        t.tileChargeState,
        onTap: (s.isCharging || s.isPluggedIn)
            ? () => _tileComando('Liberar cargador', 'Release charger',
                (pin) => widget.client.unlockCharger(widget.vehicle.vin, pin))
            : null,
      ),
      _TileData(s.isPluggedIn ? Icons.power : Icons.power_off, s.isPluggedIn ? t.connectedLabel : t.disconnectedShortLabel, t.tileChargeCable),
      _TileData(Icons.thermostat, s.batteryThermalRequest == 1 ? t.activeLabel : t.normalLabel, t.tileThermalMgmt),
      _TileData(s.acSwitch == true ? Icons.ac_unit : Icons.ac_unit_outlined, s.acSwitch == true ? t.onLabel : t.offLabel, t.tileClimate),
      _TileData(
        s.bbcmBackDoorStatus == true ? Icons.inventory_2 : Icons.inventory_2_outlined,
        s.bbcmBackDoorStatus == true ? t.openLabel : t.closedLabel,
        t.tileTrunk,
        onTap: s.bbcmBackDoorStatus == true &&
                !modeloSoporta(widget.vehicle.carType, kFeatTrunkClose)
            // B03X: el maletero se abre pero NO se cierra electricamente;
            // con la puerta abierta el tile queda informativo (sin accion).
            ? null
            : () => s.bbcmBackDoorStatus == true
                ? _tileComando('Cerrar maletero', 'Close trunk',
                    (pin) => widget.client.closeTrunk(widget.vehicle.vin, pin))
                : _tileComando('Abrir maletero', 'Open trunk',
                    (pin) => widget.client.openTrunk(widget.vehicle.vin, pin)),
      ),
      _TileData(
        _anyWindowOpen(s) == true ? Icons.window : Icons.window_outlined,
        _anyWindowOpen(s) == true ? t.openLabel : t.closedLabel,
        t.tileWindows,
      ),
      _TileData(Icons.security, s.sentryMode == 1 ? t.activeShortLabel : t.inactiveLabel, t.tileSentry),
      _TileData(Icons.thermostat_outlined,
          s.minBatteryTemp != null ? '${s.minBatteryTemp} C' : '--', t.tileBatteryTemp),
      _TileData(Icons.thermostat,
          s.interiorTemp != null ? '${s.interiorTemp!.toStringAsFixed(0)} C' : '--', t.tileInteriorTemp),
      _TileData(Icons.wb_sunny_outlined,
          _extTemp != null ? '${_extTemp!.toStringAsFixed(0)} C' : '--', t.tileOutdoorTemp),
    ];
    return GridView.count(
      crossAxisCount: 3,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 8,
      crossAxisSpacing: 8,
      childAspectRatio: 0.95,
      children: tiles.map((t) => _StatTile(data: t)).toList(),
    );
  }
}


class BatteryHistoryStore {
  static const _key = 'lm_battery_history_v1';
  static const _maxPoints = 40;

  static Future<List<Map<String, dynamic>>> load() async {
    final raw = await _storage.read(key: _key);
    if (raw == null) return [];
    try {
      return List<Map<String, dynamic>>.from(
        (json.decode(raw) as List).map((e) => Map<String, dynamic>.from(e as Map)),
      );
    } catch (_) {
      return [];
    }
  }

  static Future<void> addPoint(double soc) async {
    final points = await load();
    points.add({'ts': DateTime.now().millisecondsSinceEpoch, 'soc': soc});
    final trimmed = points.length > _maxPoints ? points.sublist(points.length - _maxPoints) : points;
    await _storage.write(key: _key, value: json.encode(trimmed));
  }
}

/// Tarjeta tipo "widget": historial de bateria en barras + accesos rapidos,
/// pensada para vivir dentro del dashboard con fondo azul claro.
class BatteryWidgetCard extends StatefulWidget {
  final double? currentSoc;
  final int? remainingRange;
  final bool isLocked;
  final DateTime? lastUpdated;
  const BatteryWidgetCard({
    super.key, required this.currentSoc, required this.remainingRange, required this.isLocked, required this.lastUpdated,
  });

  @override
  State<BatteryWidgetCard> createState() => _BatteryWidgetCardState();
}


class _BatteryWidgetCardState extends State<BatteryWidgetCard> {
  List<Map<String, dynamic>> _history = [];
  bool _showHelp = false;

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  @override
  void didUpdateWidget(covariant BatteryWidgetCard old) {
    super.didUpdateWidget(old);
    if (old.currentSoc != widget.currentSoc && widget.currentSoc != null) {
      BatteryHistoryStore.addPoint(widget.currentSoc!).then((_) => _loadHistory());
    }
  }

  Future<void> _loadHistory() async {
    final h = await BatteryHistoryStore.load();
    if (mounted) setState(() => _history = h);
  }

  String get _lastUpdatedLabel {
    if (widget.lastUpdated == null) return '';
    final diff = DateTime.now().difference(widget.lastUpdated!);
    if (diff.inSeconds < 60) return AppLocalizations.of(context)!.lastUpdatedSecondsShort(diff.inSeconds);
    return AppLocalizations.of(context)!.lastUpdatedMinutesShort(diff.inMinutes);
  }

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFFBFE0FA);
    const barColor = Color(0xFF1565C0);
    const textColor = Color(0xFF0D3B66);
    final soc = widget.currentSoc?.toStringAsFixed(1) ?? '--';

    return Container(
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16)),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(AppLocalizations.of(context)!.tileBattery, style: const TextStyle(fontWeight: FontWeight.bold, color: textColor, fontSize: 15)),
              // El acceso a Salud y Costes va abajo, en botones grandes
              // con etiqueta (los iconos sueltos de 20 px no se entendian).
              Text(_lastUpdatedLabel, style: const TextStyle(color: textColor, fontSize: 11)),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text('$soc%', style: const TextStyle(color: textColor, fontSize: 30, fontWeight: FontWeight.bold)),
              const SizedBox(width: 10),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(AppLocalizations.of(context)!.rangeKmAutonomy('${widget.remainingRange ?? '--'}'), style: const TextStyle(color: textColor, fontSize: 13)),
              ),
              const Spacer(),
              Icon(widget.isLocked ? Icons.lock : Icons.lock_open, color: textColor, size: 20),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 70,
            child: _history.isEmpty
                ? const Center(child: Text('Historial vacio (se rellena con el uso)', style: TextStyle(color: textColor, fontSize: 11)))
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: _history.map((p) {
                      final v = (p['soc'] as num).toDouble().clamp(0, 100);
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 1),
                          child: Container(
                            height: 62 * (v / 100),
                            decoration: BoxDecoration(
                              color: barColor.withOpacity(0.55 + 0.45 * (v / 100)),
                              borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
          ),
          const SizedBox(height: 8),
          // Accesos claros a las tres pantallas de bateria (clon Mate):
          // salud (capacidad, descarga pasiva, consumo-temperatura),
          // costes de carga (sesiones AC/DC/HPC con tarifas) y
          // V2L (coche como fuente, solo lectura).
          // salud (capacidad, descarga pasiva, consumo-temperatura) y
          // costes de carga (sesiones AC/DC/HPC con tarifas).
          Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const BatteryHealthScreen())),
                  icon: const Icon(Icons.monitor_heart_outlined, size: 18),
                  label: Text(
                      Localizations.localeOf(context).languageCode == 'es'
                          ? 'Salud bateria'
                          : 'Battery health',
                      style: const TextStyle(fontSize: 12)),
                  style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 8)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const ChargingCostsScreen())),
                  icon: const Icon(Icons.euro_outlined, size: 18),
                  label: Text(
                      Localizations.localeOf(context).languageCode == 'es'
                          ? 'Costes carga'
                          : 'Charging costs',
                      style: const TextStyle(fontSize: 12)),
                  style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 8)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const V2lScreen())),
                  icon: const Icon(Icons.electric_meter_outlined, size: 18),
                  label: const Text('V2L', style: TextStyle(fontSize: 12)),
                  style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 8)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          InkWell(
            onTap: () => setState(() => _showHelp = !_showHelp),
            child: Row(
              children: [
                Icon(_showHelp ? Icons.expand_less : Icons.help_outline,
                    size: 16, color: textColor),
                const SizedBox(width: 4),
                Text(
                  Localizations.localeOf(context).languageCode == 'es'
                      ? 'Que significa esto?'
                      : 'What does this mean?',
                  style: const TextStyle(
                      color: textColor, fontSize: 11, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
          if (_showHelp)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                Localizations.localeOf(context).languageCode == 'es'
                    ? 'Barras: cada barra es una lectura del nivel de bateria guardada por la app. La mas antigua a la izquierda, la mas reciente a la derecha. Bajan cuando conduces y suben cuando cargas; sirven para ver la evolucion de un vistazo. No son consumo: para eso esta la tarjeta Consumo y autonomia real.\n\nPorcentaje grande: carga actual con un decimal, mas preciso que el numero redondeado del coche.\n\nKm: autonomia que reporta el coche en esta lectura.\n\nCandado: si el coche estaba cerrado o abierto en la ultima lectura.\n\nHace X: cuando se tomaron estos datos. La app consulta cada 90 s con la app abierta y cada 15 min en segundo plano (limite de Android), asi que no es informacion en vivo.'
                    : 'Bars: each bar is a battery level reading stored by the app. Oldest on the left, most recent on the right. They go down as you drive and up as you charge, so you can see the trend at a glance. They are not consumption: see the Real consumption and range card for that.\n\nBig percentage: current charge with one decimal, more precise than the rounded figure shown by the car.\n\nKm: range reported by the car in this reading.\n\nPadlock: whether the car was locked or unlocked at the last reading.\n\nX ago: when this data was read. The app polls every 90 s while open and every 15 min in the background (Android limit), so it is not live data.',
                style: const TextStyle(color: textColor, fontSize: 11, height: 1.35),
              ),
            ),
        ],
      ),
    );
  }
}



/// Replica de _readPermanentTrips (widget_chart) para uso en main.dart.
Future<List<({int ts, int km, double soc})>> _readPermanentTripsMain() async {
  final out = <({int ts, int km, double soc})>[];
  try {
    final base = await getApplicationDocumentsDirectory();
    final f = File('${base.path}/lmb10_history/trips.jsonl');
    if (!await f.exists()) return out;
    for (final line in await f.readAsLines()) {
      final t = line.trim();
      if (t.isEmpty) continue;
      try {
        final m = Map<String, dynamic>.from(json.decode(t) as Map);
        if (m['ts'] is int && m['km'] is int && m['soc'] is num) {
          out.add((ts: m['ts'] as int, km: m['km'] as int, soc: (m['soc'] as num).toDouble()));
        }
      } catch (_) {}
    }
    out.sort((a, b) => a.ts.compareTo(b.ts));
  } catch (_) {}
  return out;
}

int _lastWxMs = 0;

// Clima para las cajas de Android Auto: lo busca el MOVIL (red fiable;
// geolocator ya tiene permiso) y lo deja en prefs wx_temp/wx_txt/wx_wind.
// El host de Auto solo lee. Cache 15 min; nunca propaga excepciones.
Future<void> fetchWeatherForWidget() async {
  try {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastWxMs < 15 * 60 * 1000) return;
    final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.low,
            timeLimit: Duration(seconds: 8)));
    final u = 'https://api.open-meteo.com/v1/forecast?latitude=${pos.latitude.toStringAsFixed(4)}&longitude=${pos.longitude.toStringAsFixed(4)}&current=temperature_2m,weathercode,windspeed_10m&wind_speed_unit=kmh&timezone=auto';
    final r = await plain_http
        .get(Uri.parse(u))
        .timeout(const Duration(seconds: 8));
    if (r.statusCode != 200) return;
    final cur = (jsonDecode(r.body) as Map)['current'] as Map;
    _lastWxMs = now;
    await LmWidget.saveWidgetData<String>(
        'wx_temp', (cur['temperature_2m'] as num).toStringAsFixed(1));
    await LmWidget.saveWidgetData<String>(
        'wx_wind', (cur['windspeed_10m'] as num).round().toString());
    await LmWidget.saveWidgetData<String>(
        'wx_txt', wxText(cur['weathercode'] as int));
    await LmWidget.saveWidgetData<String>(
        'wx_ts', DateTime.now().millisecondsSinceEpoch.toString());
  } catch (_) {}
}

String wxText(int c) {
  const m = {
    0: 'Despejado', 1: 'Mayormente despejado', 2: 'Algo nuboso',
    3: 'Nublado', 45: 'Niebla', 48: 'Niebla', 51: 'Llovizna',
    53: 'Llovizna', 55: 'Llovizna', 61: 'Lluvia ligera', 63: 'Lluvia',
    65: 'Lluvia fuerte', 71: 'Nieve', 73: 'Nieve', 75: 'Nieve',
    77: 'Nieve', 80: 'Chubascos', 81: 'Chubascos', 82: 'Chubascos',
    95: 'Tormenta', 96: 'Tormenta con granizo', 99: 'Tormenta con granizo',
  };
  return m[c] ?? 'Clima $c';
}

Future<void> _pushToHomeWidget(VehicleStatus s) async {
  final soc = (s.preciseSoc ?? s.soc?.toDouble())?.toStringAsFixed(1);
  await LmWidget.saveWidgetData<String>('soc', soc ?? '--');
  await LmWidget.saveWidgetData<String>(
      'speed', s.speed == null ? '' : s.speed!.toStringAsFixed(0));
  // Clima para Auto (lo busca el movil; no esperamos a que termine)
  unawaited(fetchWeatherForWidget());
  // Telemetria a ABRP. No lanza excepcion nunca, asi que no puede afectar al
  // resto del refresco.
  try {
    await Abrp.enviarTelemetria(
      // Mismo fallback que usa el resto del dashboard: algunos modelos
      // (confirmado en un T03) no reportan preciseSoc (senal 100003),
      // solo soc entero (senal 1204). Sin este fallback, ABRP se queda
      // siempre sin dato aunque el resto de la app funcione bien.
      soc: s.preciseSoc ?? s.soc?.toDouble(),
      lat: s.latitude,
      lon: s.longitude,
      odometroKm: s.totalMileage,
      cargando: s.isCharging,
      potenciaKw: s.batteryPowerKw,
      tempExtC: null,
      velocidadKmh: s.speed,
    );
  } catch (_) {}
  // Datos para el widget de precios. Se muestran siempre, PVPC activado o no.
  try {
    final r = await Pvpc.resumenWidget();
    if (r != null) {
      await LmWidget.saveWidgetData<String>('pvpc_ahora', (r['ahora'] as double).toStringAsFixed(4));
      await LmWidget.saveWidgetData<String>('pvpc_nivel', r['nivel'] as String);
      await LmWidget.saveWidgetData<String>('pvpc_hora_barata', (r['horaBarata'] as int).toString());
      await LmWidget.saveWidgetData<String>('pvpc_precio_barato', (r['precioBarato'] as double).toStringAsFixed(4));
      await LmWidget.saveWidgetData<String>('pvpc_barato_manana', (r['baratoEsManana'] as bool) ? '1' : '0');
      await LmWidget.saveWidgetData<String>('pvpc_hora_cara', (r['horaCara'] as int).toString());
      await LmWidget.saveWidgetData<String>('pvpc_precio_caro', (r['precioCaro'] as double).toStringAsFixed(4));
    }
  } catch (_) {}
  // Precio de cada dia calculado UNA sola vez para las 4 funciones
  // siguientes (antes cada una recalculaba desde cero el historico
  // completo de cargas: 4x trabajo redundante en cada refresco).
  final _preciosCache = await preciosPorDia();
  // Gasto anual: cargas + seguro/impuesto anotados este ano.
  try {
    final ga = await gastoAnual(precios: _preciosCache);
    await LmWidget.saveWidgetData<String>('gasto_anual_total', ga.toStringAsFixed(2));
    await CarLogBridge.log('gasto_anual: ' + ga.toStringAsFixed(2));
  } catch (e) {
    await CarLogBridge.log('gasto_anual excepcion: ' + e.toString());
  }
  // Backup automatico a Drive, una vez al dia, solo si el usuario lo activo
  // y ya conecto su cuenta. Nunca lanza excepcion.
  try {
    await DriveBackup.autoBackupIfDue();
  } catch (_) {}
  await LmWidget.saveWidgetData<String>('range', '${s.liveRemainingRange ?? '--'}');
  // Odometro para el widget y el mantenimiento. No viajaba hasta ahora.
  await LmWidget.saveWidgetData<String>(
      'odometro', s.totalMileage?.toString() ?? '');
  // Aviso de mantenimiento: solo habla cuando queda poco. Un aviso permanente
  // se deja de mirar.
  try {
    await LmWidget.saveWidgetData<String>(
        'mant_aviso', await Mantenimiento.aviso(s.totalMileage ?? 0));
  } catch (_) {}
  await LmWidget.saveWidgetData<String>('locked', s.isLocked ? '1' : '0');
  await LmWidget.saveWidgetData<String>('updated', 'Actualizado ${TimeOfDay.now().format24Hour()}');
  // Marca de tiempo cruda para poder decir "hace N min". Con el TCU
  // durmiendose a los ~13 min, la hora exacta parece fresca aunque el dato
  // tenga horas; la antiguedad es la informacion mas honesta del widget.
  await LmWidget.saveWidgetData<String>(
      'updatedTs', DateTime.now().millisecondsSinceEpoch.toString());
  await LmWidget.saveWidgetData<String>('lat', s.latitude != null ? s.latitude.toString() : '');
  await LmWidget.saveWidgetData<String>('lon', s.longitude != null ? s.longitude.toString() : '');
  // Direccion legible para el widget. La cache persistida evita llamar a
  // Nominatim en cada refresco: solo sale peticion si el coche se ha movido
  // mas de 300 m desde la ultima resuelta.
  if (s.latitude != null && s.longitude != null) {
    try {
      final dir = await _AddressCache.resolve(s.latitude!, s.longitude!);
      await LmWidget.saveWidgetData<String>('carAddress', dir);
    } catch (_) {}
  }
  // --- Android Auto: datos extra para sub-pantallas Bateria/Ruedas ---
  await LmWidget.saveWidgetData<String>('volt', s.raw['batteryVoltage']?.toString() ?? '');
  await LmWidget.saveWidgetData<String>('amp', s.raw['batteryCurrent']?.toString() ?? '');
  await LmWidget.saveWidgetData<String>('kw', s.batteryPowerKw?.toStringAsFixed(2) ?? '');
  await LmWidget.saveWidgetData<String>('interiorTemp', s.raw['interiorTemp']?.toString() ?? '');
  // Temp. bateria: el coche NO la reporta siempre (TCU dormido / sin cargar).
  // Si falta, NO se machaca el ultimo valor bueno; se conserva y se guarda la
  // marca de tiempo para que Android Auto muestre la antiguedad del dato.
  final btRaw = s.raw['minBatteryTemp'];
  if (btRaw != null && btRaw.toString().trim().isNotEmpty) {
    await LmWidget.saveWidgetData<String>('batteryTemp', btRaw.toString());
    await LmWidget.saveWidgetData<String>(
        'batteryTempTs', DateTime.now().millisecondsSinceEpoch.toString());
  }
  await LmWidget.saveWidgetData<String>('chargeRemainTime', s.raw['chargeRemainTime']?.toString() ?? '');
  await LmWidget.saveWidgetData<String>('tireAlerts', s.tirePressureAlerts.join('|'));
  // Presiones en kPa para la silueta de Android Auto. Hasta ahora solo viajaba
  // tireAlerts (nombres de ruedas en alerta), asi que la pantalla del coche no
  // tenia los numeros y pintaba una barra que en realidad no media nada.
  // Orden fijo: delantera izq, delantera der, trasera izq, trasera der.
  // Vacio = sin lectura; NO se manda 0, que se confundiria con una presion.
  await LmWidget.saveWidgetData<String>(
      'tireKpa',
      [s.leftFrontTireKpa, s.rightFrontTireKpa, s.leftRearTireKpa, s.rightRearTireKpa]
          .map((v) => v?.toString() ?? '')
          .join('|'));
  await LmWidget.saveWidgetData<String>(
      'tireState',
      ['leftFrontTirePressureState', 'rightFrontTirePressureState',
       'leftRearTirePressureState', 'rightRearTirePressureState']
          .map((k) => s.raw[k]?.toString() ?? '')
          .join('|'));
  // --- Android Auto beta.76: estado completo con semantica conocida ---
  // Ventanillas (flags 1693-1696 + porcentaje respaldo), maletero, clima,
  // centinela, termico, enchufe y rangos REEV. Las puertas 1277-1280 NO
  // viajan: su semantica esta asumida sin verificar (sentry_adapter) y en
  // el coche no se pinta como hecho lo que no consta.
  await LmWidget.saveWidgetData<String>(
      'windows',
      encodeWindows(
          [s.windowFlState, s.windowFrState, s.windowRlState, s.windowRrState],
          [s.windowFlPercent, s.windowFrPercent, s.windowRlPercent, s.windowRrPercent]));
  await LmWidget.saveWidgetData<String>(
      'windows_open',
      carTriState(anyWindowOpen(
          [s.windowFlState, s.windowFrState, s.windowRlState, s.windowRrState],
          [s.windowFlPercent, s.windowFrPercent, s.windowRlPercent, s.windowRrPercent])));
  await LmWidget.saveWidgetData<String>(
      'trunk_open', carTriState(s.bbcmBackDoorStatus));
  await LmWidget.saveWidgetData<String>('ac_on', carTriState(s.acSwitch));
  await LmWidget.saveWidgetData<String>('ac_set', carNumStr(s.raw['acSetting']));
  await LmWidget.saveWidgetData<String>(
      'sentry', s.sentryMode == null ? '' : (s.sentryMode == 1 ? '1' : '0'));
  await LmWidget.saveWidgetData<String>(
      'thermal',
      s.batteryThermalRequest == null
          ? ''
          : (s.batteryThermalRequest == 1 ? '1' : '0'));
  await LmWidget.saveWidgetData<String>('plugged', s.isPluggedIn ? '1' : '0');
  await LmWidget.saveWidgetData<String>(
      'charge_completed', carTriState(s.chargeCompleted));
  // Rangos REEV (3260 electrica / 3261 combinada / 3259 gasolina): vacio en
  // un electrico puro, sin inventar cifras.
  await LmWidget.saveWidgetData<String>(
      'range_elec', carNumStr(s.raw['expectedMileage']));
  await LmWidget.saveWidgetData<String>(
      'range_combined', carNumStr(s.raw['combinedRange']));
  await LmWidget.saveWidgetData<String>(
      'fuel_range', carNumStr(s.raw['fuelRange']));
  // Rutas recientes con velocidad media para el coche (trip_rebuild ya
  // calcula distancia/duracion/consumo/regen; aqui solo se codifican).
  try {
    final rutas = await TripRebuild.fromTrips();
    await LmWidget.saveWidgetData<String>(
        'car_trips',
        encodeCarTrips([
          for (final r in rutas)
            CarTripLine(
              startTs: r.startTs,
              endTs: r.endTs,
              km: r.km,
              kwh100: r.kwh100,
              aproximada: r.aproximada,
              reconstruida: r.reconstruida,
              regenKwh: r.regenKwh,
            )
        ]));
  } catch (_) {}
  // Lista completa de rutinas para la rejilla del coche (id::nombre por linea)
  try {
    final all = await RoutineStore.load();
    final enc = all.map((r) => r.id + '::' + r.name).join('\n');
    await LmWidget.saveWidgetData<String>('routines_all', enc);
  } catch (_) {}
  // --- Android Auto: idioma (headless, sin BuildContext) ---
  final _isEs = Platform.localeName.toLowerCase().startsWith('es');
  await LmWidget.saveWidgetData<String>('lang', _isEs ? 'es' : 'en');
  // --- Android Auto: consumo del CICLO actual (desde ultima recarga) ---
  try {
    var pts = await _readPermanentTripsMain();
    if (pts.length >= 2) {
      // Inicio del ciclo: MISMA logica que el widget (widget_chart.dart),
      // que ya da los km de ciclo correctos. Ultimo salto de SoC >=3 entre
      // puntos consecutivos = ultima recarga. No reinventar: una sola verdad.
      int rechargeIdx = 0;
      for (var i = 1; i < pts.length; i++) {
        if (pts[i].soc - pts[i - 1].soc >= 3) rechargeIdx = i - 1;
      }
      final cyclePts = pts.sublist(rechargeIdx);
      final tp = cyclePts
          .map((e) => TripPoint(ts: e.ts, totalMileage: e.km, soc: e.soc))
          .toList();
      final avgPct = TripPointStore.averageConsumptionPercentPer100km(tp);
      // km del ciclo (odometro actual - odometro al recargar)
      final cycleKmDriven = cyclePts.isNotEmpty
          ? (cyclePts.last.km - cyclePts.first.km)
          : 0;
      await LmWidget.saveWidgetData<String>('cycle_km', cycleKmDriven.toString());
      // Barras por dia (solo si el ciclo abarca >1 dia).
      // Se descartan puntos con timestamp futuro (imposibles: datos corruptos
      // que hacian aparecer fechas que aun no han llegado, p.ej. agosto en julio).
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      // Las barras por dia NO pueden depender del ciclo: cada recarga mueve
      // rechargeIdx al final, cyclePts se queda en 2-3 puntos y el historico
      // por dias desaparece (solo se veia el dia en curso). Se recorre TODO
      // el historico permanente y luego se limita a los 7 ultimos dias.
      final allTp = pts
          .map((e) => TripPoint(ts: e.ts, totalMileage: e.km, soc: e.soc))
          .toList();
      final byDay = <String, List<TripPoint>>{};
      for (final p in allTp) {
        // TripPoint.ts YA viene en milisegundos. Multiplicarlo por 1000
        // daba fechas del año 58525 y el filtro de futuro descartaba todos
        // los puntos: por eso no salia ningun dia. Se autodetecta la unidad
        // por si quedan puntos antiguos guardados en segundos.
        final ms = p.ts > 100000000000 ? p.ts : p.ts * 1000;
        if (ms > nowMs) continue; // punto en el futuro: dato invalido
        final dt = DateTime.fromMillisecondsSinceEpoch(ms);
        final key = '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}';
        (byDay[key] ??= []).add(p);
      }
      // Antes solo se generaban barras si el ciclo abarcaba mas de un dia.
      // Con carga diaria el ciclo dura 1 dia y NUNCA salian barras. Ahora se
      // publican todos los dias con datos (maximo los 7 ultimos).
      final dayParts = <String>[];
      for (final entry in byDay.entries) {
        final a = TripPointStore.averageConsumptionPercentPer100km(entry.value);
        final kwh = a == null ? '' : (a / 100.0 * gBatteryKwh).toStringAsFixed(1);
        dayParts.add('${entry.key}:$kwh');
      }
      if (dayParts.length > 7) {
        dayParts.removeRange(0, dayParts.length - 7);
      }
      // Media de los 7 ultimos dias, independiente del ciclo. Justo despues
      // de recargar el ciclo no tiene datos y el resumen sale vacio; esta
      // cifra sigue siendo util. Los tramos de carga los descarta el filtro
      // de plausibilidad de averageConsumptionPercentPer100km.
      final recent7 = <TripPoint>[];
      final keys7 = byDay.keys.toList();
      final from7 = keys7.length > 7 ? keys7.length - 7 : 0;
      for (var i = from7; i < keys7.length; i++) {
        recent7.addAll(byDay[keys7[i]]!);
      }
      recent7.sort((a, b) => a.ts.compareTo(b.ts));
      final avg7 = TripPointStore.averageConsumptionPercentPer100km(recent7);
      await LmWidget.saveWidgetData<String>(
          'avg7_kwh100',
          avg7 == null ? '' : (avg7 / 100.0 * gBatteryKwh).toStringAsFixed(1));
      // Motor de agregado diario (daily_stats.dart). Todavia NO alimenta la
      // interfaz: solo se sincroniza y deja una linea en el log para poder
      // comprobar que su avg7 coincide con el de arriba.
      try {
        await DailyStats.sync();
        await CarLogBridge.log('AGG ' + await DailyStats.diagnostic());
      } catch (e) {
        await CarLogBridge.log('AGG error ' + e.toString());
      }
      await CarLogBridge.log('CONSUMO avg7=' + (avg7 == null ? 'null' : avg7.toStringAsFixed(2)) +
          ' dias7=' + keys7.length.toString() + ' pts7=' + recent7.length.toString());
      // Diagnostico: deja en el log del coche por que salen o no los dias.
      if (tp.isNotEmpty) {
        final ultimoMs =
            tp.last.ts > 100000000000 ? tp.last.ts : tp.last.ts * 1000;
        final ultima = DateTime.fromMillisecondsSinceEpoch(ultimoMs);
        await CarLogBridge.log(
            'CONSUMO puntos=${tp.length} ultimoTs=${tp.last.ts} fecha=${ultima.toIso8601String()}');
      }
      await CarLogBridge.log(
          'CONSUMO dias=${byDay.keys.join("|")} parts=${dayParts.join("|")}');
      // Tercer campo de cada dia: los euros. Se toman del agregado diario,
      // que tiene los kWh REALES de la jornada. Calcularlo desde el kWh/100
      // seria un error: esa cifra ya viene dividida por kilometros.
      try {
        final precioDia = await EnergyPrice.load();
        final agg = await DailyStats.load();
        final eurDia = <String, String>{};
        final kmDia = <String, String>{};
        for (final ag in agg) {
          final iso = ag.d.split('-');
          if (iso.length != 3) continue;
          final k = iso[2] + '/' + iso[1];
          kmDia[k] = ag.kmAll.toStringAsFixed(0);
          if (precioDia != null) {
            var precioKwh = precioDia.eurKwh;
            if (precioDia.esPvpc) {
              try {
                final fecha = DateTime.parse(ag.d);
                final diaP = await Pvpc.dia(fecha);
                if (diaP != null) {
                  final dto = await Pvpc.descuento();
                  final media = diaP.horas.reduce((a, b) => a + b) / 24.0;
                  precioKwh = dto > 0 ? media * (1 - dto / 100.0) : media;
                }
              } catch (_) {}
            }
            eurDia[k] = (ag.soc / 100.0 * gBatteryKwh * precioKwh)
                .toStringAsFixed(2);
          }
        }
        // Formato final de cada dia: "dd/MM:kwh100:euros:km".
        for (var i = 0; i < dayParts.length; i++) {
          final k = dayParts[i].split(':').first;
          dayParts[i] =
              dayParts[i] + ':' + (eurDia[k] ?? '') + ':' + (kmDia[k] ?? '');
        }
        final tot = await buildCarTotals(precios: _preciosCache);
        await LmWidget.saveWidgetData<String>('tot_7d', tot.d7);
        await LmWidget.saveWidgetData<String>('tot_mes', tot.mes);
        await LmWidget.saveWidgetData<String>('tot_ano', tot.ano);
        // buildCarSeries va en su PROPIO try con log: metida en el try mudo de
        // arriba, cualquier excepcion suya desaparecia sin dejar rastro y las
        // tres claves simplemente no se escribian. Asi es imposible saber por
        // que el selector del coche no tenia datos.
        try {
          final ser = await buildCarSeries(precios: _preciosCache);
          await LmWidget.saveWidgetData<String>('hist_dias', ser.dias);
          await LmWidget.saveWidgetData<String>('hist_semanas', ser.semanas);
          await LmWidget.saveWidgetData<String>('hist_meses', ser.meses);
          await CarLogBridge.log('SERIES dias=' + ser.dias.length.toString() +
              ' sem=' + ser.semanas.length.toString() +
              ' mes=' + ser.meses.length.toString());
          if (ser.dias.isNotEmpty) {
            await CarLogBridge.log('SERIES muestra=' +
                (ser.dias.length > 120 ? ser.dias.substring(0, 120) : ser.dias));
          }
        } catch (e) {
          await CarLogBridge.log('SERIES FALLO: ' + e.toString());
        }
      } catch (e) {
        await CarLogBridge.log('TOTALES FALLO: ' + e.toString());
      }
      await LmWidget.saveWidgetData<String>('cycle_days', dayParts.join(','));
      // El lado Kotlin llevaba 430 y 15,6 escritos a mano, asi que Android Auto
      // seguia mostrando el objetivo del B10 aunque el perfil fuera otro coche.
      await LmWidget.saveWidgetData<String>(
          'max_range_km', gMaxRangeKm.round().toString());
      await LmWidget.saveWidgetData<String>('bat_kwh', gBatteryKwh.toString());
      await LmWidget.saveWidgetData<String>('tyre_size', gTyreSize);
      await LmWidget.saveWidgetData<String>('tyre_size_r', gTyreSizeR);
      await LmWidget.saveWidgetData<String>(
          'tyre_bar_r', gTyreBarR > 0 ? gTyreBarR.toString() : '');
      await LmWidget.saveWidgetData<String>(
          'tyre_bar', gTyreBar > 0 ? gTyreBar.toString() : '');
      await LmWidget.saveWidgetData<String>('bat_chem', gChemistry);
      await LmWidget.saveWidgetData<String>('bat_dc_kw', gDcKw.toString());
      await LmWidget.saveWidgetData<String>('bat_ac_kw', gAcKw.toString());
      // Limite de carga y horario ya vienen en config.3 del propio payload,
      // sin peticion aparte. Se reenvian para la pantalla del coche.
      try {
        final cfg = (s.raw['config'] as Map?)?['3'] as Map?;
        if (cfg != null) {
          await LmWidget.saveWidgetData<String>(
              'charge_limit', cfg['percent']?.toString() ?? '');
          await LmWidget.saveWidgetData<String>(
              'charge_window',
              (cfg['beginTime']?.toString() ?? '') + '-' +
                  (cfg['endTime']?.toString() ?? ''));
        }
      } catch (_) {}
      await LmWidget.saveWidgetData<String>('target_kwh100',
          (gBatteryKwh / gMaxRangeKm * 100.0).toStringAsFixed(1));
      if (avgPct != null) {
        final kwh100 = avgPct / 100.0 * gBatteryKwh;
        // Cap a la autonomia fisica del coche: con pocos datos el consumo
        // medio sale optimista y daria autonomias imposibles (>430).
        final estRangeRaw = kwh100 > 0 ? (gBatteryKwh / kwh100 * 100).round() : 0;
        final estRange = estRangeRaw > gMaxRangeKm.round() ? gMaxRangeKm.round() : estRangeRaw;
        await LmWidget.saveWidgetData<String>('cycle_kwh100', kwh100.toStringAsFixed(1));
        await LmWidget.saveWidgetData<String>('cycle_est_range', estRange.toString());
      } else {
        await LmWidget.saveWidgetData<String>('cycle_kwh100', '');
        await LmWidget.saveWidgetData<String>('cycle_est_range', '');
      }
    }
  } catch (_) {}
  // Grafico de consumo diario + info de carga (widget_chart.dart)
  try {
    final precioW = await EnergyPrice.load();
    final extras = await buildWidgetExtras(
        isCharging: s.isCharging,
        socPercent: s.preciseSoc ?? s.soc?.toDouble(),
        eurKwh: precioW?.eurKwh);
    // Gasto en euros: se engancha al final del grafico de texto del widget
    // (TextView monoespaciado con wrap_content, asi que crecer no rompe nada)
    // y se guarda aparte para la pantalla de Consumo del coche.
    try {
      final coste = await buildCostLines(precios: _preciosCache);
      if (coste.widget.isNotEmpty) {
        final ct = extras['chartText'] ?? '';
        extras['chartText'] =
            ct.isEmpty ? coste.widget : ct + '\n' + coste.widget;
      }
      await LmWidget.saveWidgetData<String>('cost_row', coste.car);
    } catch (_) {}
    for (final entry in extras.entries) {
      await LmWidget.saveWidgetData<String>(entry.key, entry.value);
    }
  } catch (_) {
    // El grafico nunca debe romper el refresco del widget
  }
  try {
    final favs = await RoutineStore.favorites();
    await LmWidget.saveWidgetData<String>('fav1_id', favs.isNotEmpty ? favs[0].id : '');
    await LmWidget.saveWidgetData<String>('fav1_name', favs.isNotEmpty ? favs[0].name : '');
    await LmWidget.saveWidgetData<String>('fav2_id', favs.length > 1 ? favs[1].id : '');
    await LmWidget.saveWidgetData<String>('fav2_name', favs.length > 1 ? favs[1].name : '');
  } catch (_) {}
  await LmWidget.updateWidget(androidName: 'BatteryWidgetProvider');
}

extension _TimeOfDayFormat on TimeOfDay {
  String format24Hour() => '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
}


class ChargeSession {
  final int startTs;
  int? endTs;
  final double startSoc;
  double? endSoc;

  ChargeSession({required this.startTs, this.endTs, required this.startSoc, this.endSoc});

  Map<String, dynamic> toMap() => {'startTs': startTs, 'endTs': endTs, 'startSoc': startSoc, 'endSoc': endSoc};
  factory ChargeSession.fromMap(Map<String, dynamic> m) => ChargeSession(
        startTs: m['startTs'] as int,
        endTs: m['endTs'] as int?,
        startSoc: (m['startSoc'] as num).toDouble(),
        endSoc: (m['endSoc'] as num?)?.toDouble(),
      );
}

class ChargeHistoryStore {
  static const _key = 'lm_charge_history_v1';
  static const _maxSessions = 25;

  static Future<List<ChargeSession>> load() async {
    final raw = await _storage.read(key: _key);
    if (raw == null) return [];
    try {
      final all = (json.decode(raw) as List).map((e) => ChargeSession.fromMap(Map<String, dynamic>.from(e as Map))).toList();
      // chargeState parpadea (regeneracion, enchufado sin cargar...):
      // se ocultan sesiones cerradas que fueron parpadeos: menos de 3 min
      // enchufado O ganancia de SoC despreciable (< 0.3%). Asi una carga
      // corta real (p. ej. 1% en 20 min) SI cuenta.
      return all.where((s) {
        if (s.endTs == null) return true;
        final gain = (s.endSoc ?? s.startSoc) - s.startSoc;
        final mins = (s.endTs! - s.startTs) / 60000.0;
        return gain >= 0.3 && mins >= 3.0;
      }).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _saveAll(List<ChargeSession> sessions) async {
    final trimmed = sessions.length > _maxSessions ? sessions.sublist(sessions.length - _maxSessions) : sessions;
    await _storage.write(key: _key, value: json.encode(trimmed.map((s) => s.toMap()).toList()));
  }

  static Future<void> startSession(double soc) async {
    final sessions = await load();
    // Si quedo una sesion abierta (p. ej. el TCU se durmio y no vimos el fin),
    // se cierra con su ultimo SoC conocido ANTES de abrir la nueva. Antes esto
    // bloqueaba y descartaba en silencio todas las cargas siguientes.
    if (sessions.isNotEmpty && sessions.last.endTs == null) {
      final open = sessions.last;
      final gain = soc - open.startSoc;
      final mins = (DateTime.now().millisecondsSinceEpoch - open.startTs) / 60000.0;
      if (gain >= 0.3 && mins >= 3.0) {
        open.endTs = DateTime.now().millisecondsSinceEpoch;
        open.endSoc = soc;
        await HistoryArchive.appendCharge(open.startTs, open.endTs!, open.startSoc, soc);
      } else {
        sessions.removeLast();
      }
      await _saveAll(sessions);
    }
    final fresh = await load();
    fresh.add(ChargeSession(startTs: DateTime.now().millisecondsSinceEpoch, startSoc: soc));
    await _saveAll(fresh);
  }

  /// Cierra una sesion huerfana (quedo abierta porque el sueno del TCU impidio
  /// ver el fin de la carga). Se llama en CADA refresco, antes de la deteccion
  /// normal. Cierra por evidencia; el tiempo es solo red de seguridad.
  static Future<void> reconcileOpenSession({
    required bool isPluggedIn,
    required bool chargeCompleted,
    required double? currentSoc,
  }) async {
    final sessions = await load();
    if (sessions.isEmpty || sessions.last.endTs != null) return;
    final open = sessions.last;
    final ageH =
        (DateTime.now().millisecondsSinceEpoch - open.startTs) / 3600000.0;
    final shouldClose = !isPluggedIn || chargeCompleted || ageH > 12.0;
    if (!shouldClose) return;
    final endSoc = currentSoc ?? open.startSoc;
    final gain = endSoc - open.startSoc;
    final mins = (DateTime.now().millisecondsSinceEpoch - open.startTs) / 60000.0;
    if (gain >= 0.3 && mins >= 3.0) {
      open.endTs = DateTime.now().millisecondsSinceEpoch;
      open.endSoc = endSoc;
      await _saveAll(sessions);
      await HistoryArchive.appendCharge(open.startTs, open.endTs!, open.startSoc, endSoc);
    } else {
      sessions.removeLast();
      await _saveAll(sessions);
    }
  }

  static Future<void> endSession(double soc) async {
    final sessions = await load();
    if (sessions.isEmpty || sessions.last.endTs != null) return;
    final s = sessions.last;
    if (soc - s.startSoc < 1.0) {
      // Parpadeo de chargeState: no es una carga real, se descarta.
      sessions.removeLast();
      await _saveAll(sessions);
      return;
    }
    s.endTs = DateTime.now().millisecondsSinceEpoch;
    s.endSoc = soc;
    await _saveAll(sessions);
    await HistoryArchive.appendCharge(s.startTs, s.endTs!, s.startSoc, soc);
  }
}

class TripPoint {
  final int ts;
  final int totalMileage;
  final double soc;
  final double? lat;
  final double? lon;

  /// Tension/corriente de bateria en la lectura (N3, salud de bateria).
  final double? v;
  final double? a;

  /// Temperatura de la bateria en la lectura (N3b, corte por frio).
  final double? t;
  TripPoint({required this.ts, required this.totalMileage, required this.soc, this.lat, this.lon, this.v, this.a, this.t});

  Map<String, dynamic> toMap() {
    final m = <String, dynamic>{'ts': ts, 'km': totalMileage, 'soc': soc};
    if (lat != null && lon != null) {
      m['lat'] = lat;
      m['lon'] = lon;
    }
    if (v != null) m['v'] = v;
    if (a != null) m['a'] = a;
    if (t != null) m['t'] = t;
    return m;
  }
  factory TripPoint.fromMap(Map<String, dynamic> m) => TripPoint(
      ts: m['ts'] as int,
      totalMileage: m['km'] as int,
      soc: (m['soc'] as num).toDouble(),
      lat: (m['lat'] as num?)?.toDouble(),
      lon: (m['lon'] as num?)?.toDouble(),
      v: (m['v'] as num?)?.toDouble(),
      a: (m['a'] as num?)?.toDouble(),
      t: (m['t'] as num?)?.toDouble());
}

/// Las señales crudas llegan como num o como String según el endpoint.
double? rawNum(dynamic x) {
  if (x is num) return x.toDouble();
  if (x is String) return double.tryParse(x);
  return null;
}

class TripPointStore {
  static const _key = 'lm_trip_points_v1';
  static const _maxPoints = 200;

  static Future<List<TripPoint>> load() async {
    final raw = await _storage.read(key: _key);
    if (raw == null) return [];
    try {
      return (json.decode(raw) as List).map((e) => TripPoint.fromMap(Map<String, dynamic>.from(e as Map))).toList();
    } catch (_) {
      return [];
    }
  }

  static double? _cleanCoord(double? v) =>
      (v == null || v.isNaN || v.isInfinite) ? null : v;

  static Future<void> addPoint(int totalMileage, double soc,
      {double? lat, double? lon, double? v, double? a, double? t, double? te}) async {
    final cLat = _cleanCoord(lat);
    final cLon = _cleanCoord(lon);
    final points = await load();
    final nowTs = DateTime.now().millisecondsSinceEpoch;
    points.add(TripPoint(ts: nowTs, totalMileage: totalMileage, soc: soc, lat: cLat, lon: cLon, v: v, a: a, t: t));
    await HistoryArchive.appendTrip(nowTs, totalMileage, soc, lat: cLat, lon: cLon, v: v, a: a, t: t, te: te);
    final trimmed = points.length > _maxPoints ? points.sublist(points.length - _maxPoints) : points;
    try {
      await _storage.write(key: _key, value: json.encode(trimmed.map((p) => p.toMap()).toList()));
    } catch (e) {
      // Defensa adicional: si algun dato corrupto se cuela pese al saneado
      // de arriba, no debe tumbar refreshVehicleDataInBackground() entero
      // (que se lleva por delante notificaciones y backup si esto lanza).
      await CarLogBridge.log('addPoint lm_trip_points_v1 FALLO ts=' +
          nowTs.toString() + ' km=' + totalMileage.toString() +
          ' error: ' + e.toString());
    }
  }

  /// Consumo medio en % de bateria por cada 100 km, calculado solo entre
  /// tramos donde el odometro avanzo Y la bateria bajo (se descarta si hubo carga
  /// de por medio, para no mezclar conduccion con recarga).
  static double? averageConsumptionPercentPer100km(List<TripPoint> points) {
    // Filtros calibrados con datos reales:
    //  - por tramo: solo se descarta lo fisicamente imposible (no sesga).
    //  - red de seguridad: si la media sale implausible, no se da dato. Un
    //    tramo con conduccion + carga sin muestrear hunde el consumo y
    //    disparaba la autonomia estimada a cifras falsas.
    // Escalados por capacidad (#45 REEV 18,8 kWh).
    final minInterval = kSegMinPct;
    final maxInterval = kSegMaxPct;
    final minAvg = kMinAvgPct;
    final maxAvg = kMaxAvgPct;
    double totalKm = 0;
    double totalSocDrop = 0;
    for (var i = 1; i < points.length; i++) {
      final prev = points[i - 1];
      final curr = points[i];
      final kmDelta = (curr.totalMileage - prev.totalMileage).toDouble();
      final socDelta = prev.soc - curr.soc;
      if (kmDelta <= 0 || socDelta <= 0) continue;
      final pct = socDelta / kmDelta * 100;
      if (pct < minInterval || pct > maxInterval) continue;
      totalKm += kmDelta;
      totalSocDrop += socDelta;
    }
    if (totalKm < 5) return null;
    final avg = (totalSocDrop / totalKm) * 100;
    if (avg < minAvg || avg > maxAvg) return null;
    return avg;
  }
}

/// Tarjeta con el historial de sesiones de carga detectadas.
class ChargeHistoryCard extends StatefulWidget {
  final ChargeSession? liveOpenSession;
  const ChargeHistoryCard({super.key, this.liveOpenSession});

  @override
  State<ChargeHistoryCard> createState() => _ChargeHistoryCardState();
}

class _ChargeHistoryCardState extends State<ChargeHistoryCard> {
  List<ChargeSession> _sessions = [];
  Map<int, ChargeCost> _costes = {};
  double? _precioCasa;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ChargeHistoryCard old) {
    super.didUpdateWidget(old);
    _load();
  }

  Future<void> _load() async {
    // La deteccion en vivo casi nunca llega a ver una carga: se dispara con el
    // flanco de isCharging y exige sondear mientras el coche esta enchufado,
    // algo que Doze impide de madrugada. Se toman las cargas CERRADAS de la
    // reconstruccion sobre trips.jsonl y de la deteccion en vivo se conserva
    // solo la sesion abierta, si la hubiera.
    final live = await ChargeHistoryStore.load();
    final open = live.where((s) => s.endTs == null).toList();
    final rebuilt = await ChargeRebuild.fromTrips();
    final closed = rebuilt
        .map((r) => ChargeSession(
              startTs: r.startTs,
              endTs: r.endTs,
              startSoc: r.startSoc,
              endSoc: r.endSoc,
            ))
        .toList();
    final all = <ChargeSession>[...closed, ...open];
    final costes = await ChargeCostStore.loadAll();
    final precio = await EnergyPrice.load();
    if (mounted) {
      setState(() {
        _sessions = all.reversed.take(8).toList();
        _costes = costes;
        _precioCasa = precio?.eurKwh;
      });
    }
  }

  /// Etiqueta de coste, tocable. La tilde delante avisa de que es una
  /// estimacion con el precio de casa y no un dato confirmado.
  Widget _chipCoste(ChargeSession s, Color textColor) {
    final kwh =
        ((s.endSoc ?? s.startSoc) - s.startSoc) / 100.0 * gBatteryKwh;
    final manual = _costes[s.startTs];
    var estimado = false;
    final eur = costeCarga(
      kwhBateria: kwh,
      manual: manual,
      precioCasa: _precioCasa,
      marca: (e) => estimado = e,
    );
    final texto = eur == null
        ? '+ €'
        : (estimado ? '~' : '') +
            eur.toStringAsFixed(2).replaceAll('.', ',') +
            ' €';
    return InkWell(
      onTap: () async {
        final cambiado =
            await editarCosteCarga(context, s.startTs, kwh, manual);
        if (cambiado) await _load();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          border: Border.all(color: textColor.withValues(alpha: 0.4)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          texto,
          style: TextStyle(
            color: textColor,
            fontSize: 11,
            fontWeight: estimado ? FontWeight.normal : FontWeight.bold,
            fontStyle: estimado ? FontStyle.italic : FontStyle.normal,
          ),
        ),
      ),
    );
  }

  String _fmtDate(int ts) {
    final d = DateTime.fromMillisecondsSinceEpoch(ts);
    return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFFBFE0FA);
    const textColor = Color(0xFF0D3B66);

    return Container(
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16)),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(AppLocalizations.of(context)!.chargeHistoryTitle, style: const TextStyle(fontWeight: FontWeight.bold, color: textColor, fontSize: 15)),
          const SizedBox(height: 4),
          Text(
            AppLocalizations.of(context)!.chargeHistorySubtitle,
            style: const TextStyle(color: textColor, fontSize: 10),
          ),
          Text(
            Localizations.localeOf(context).languageCode == 'es'
                ? 'Reconstruido del historial de bateria: la duracion y la potencia no se miden. Toca el precio para corregirlo; en cursiva es estimado.'
                : 'Rebuilt from battery history: duration and power are not measured. Tap a price to correct it; italics means estimated.',
            style: const TextStyle(
                color: textColor, fontSize: 10, fontStyle: FontStyle.italic),
          ),
          const SizedBox(height: 8),
          if (_sessions.isEmpty)
            Text(AppLocalizations.of(context)!.noChargeDetected, style: const TextStyle(color: textColor, fontSize: 12))
          else
            ..._sessions.map((s) {
              final ongoing = s.endTs == null;
              final endLabel = ongoing ? AppLocalizations.of(context)!.ongoingLabel : '${s.endSoc?.toStringAsFixed(0)}%';
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Icon(ongoing ? Icons.bolt : Icons.check_circle_outline, size: 15, color: textColor),
                    const SizedBox(width: 6),
                    Text(_fmtDate(s.startTs), style: const TextStyle(color: textColor, fontSize: 12)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        ongoing
                            ? '${s.startSoc.toStringAsFixed(0)}% -> $endLabel'
                            : '${s.startSoc.toStringAsFixed(0)}% -> $endLabel  -  +${(((s.endSoc ?? s.startSoc) - s.startSoc) / 100.0 * gBatteryKwh).toStringAsFixed(1)} kWh',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: textColor, fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                    ),
                    if (!ongoing) _chipCoste(s, textColor),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }
}

/// Tarjeta de consumo medio y comparacion con la autonomia reportada por el coche.
class ConsumptionCard extends StatefulWidget {
  final int? reportedRange;
  final double? currentSoc;
  const ConsumptionCard({super.key, required this.reportedRange, required this.currentSoc});

  @override
  State<ConsumptionCard> createState() => _ConsumptionCardState();
}

class _ConsumptionCardState extends State<ConsumptionCard> {
  RealRangeEstimate? _est;
  int _pointCount = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ConsumptionCard old) {
    super.didUpdateWidget(old);
    _load();
  }

  Future<void> _load() async {
    // Agregado diario (1 linea por dia), NO trips.jsonl crudo: esta tarjeta
    // se recalcula con cada refresco de estado y parsear el historico entero
    // cada vez no era viable (motivo por el que existe daily_stats).
    final days = await DailyStats.load();
    final est = computeRealRange(days, widget.currentSoc);
    final pts = puntosDe(days);
    if (mounted) setState(() { _est = est; _pointCount = pts; });
  }

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFFBFE0FA);
    const textColor = Color(0xFF0D3B66);
    final est = _est;

    return Container(
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16)),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(AppLocalizations.of(context)!.consumptionCardTitle, style: const TextStyle(fontWeight: FontWeight.bold, color: textColor, fontSize: 15)),
          const SizedBox(height: 8),
          if (est == null)
            Text(
              _pointCount < 20
                  ? AppLocalizations.of(context)!.collectingDataMsg(_pointCount)
                  : AppLocalizations.of(context)!.notEnoughDataMsg,
              style: const TextStyle(color: textColor, fontSize: 12),
            )
          else ...[
            Text(AppLocalizations.of(context)!.avgConsumptionLabel(est.pctPer100km.toStringAsFixed(1)), style: const TextStyle(color: textColor, fontSize: 13, fontWeight: FontWeight.bold)),
            const SizedBox(height: 2),
            Text(AppLocalizations.of(context)!.realRangeKwhLabel(est.kwh100.toStringAsFixed(1)), style: const TextStyle(color: textColor, fontSize: 12)),
            const SizedBox(height: 4),
            if (widget.currentSoc != null)
              Text(AppLocalizations.of(context)!.estimatedRangeLabel(est.rangeNowKm), style: const TextStyle(color: textColor, fontSize: 12)),
            Text(AppLocalizations.of(context)!.realRangeFullLabel(est.rangeFullKm), style: const TextStyle(color: textColor, fontSize: 12)),
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                est.ventana30d
                    ? AppLocalizations.of(context)!.realRangeBasisRecent(est.kmBase.round())
                    : AppLocalizations.of(context)!.realRangeBasisAll(est.kmBase.round()),
                style: const TextStyle(color: textColor, fontSize: 11, fontStyle: FontStyle.italic),
              ),
            ),
            if (widget.reportedRange != null)
              Text(AppLocalizations.of(context)!.reportedRangeLabel(widget.reportedRange!), style: const TextStyle(color: textColor, fontSize: 12)),
            if (widget.reportedRange != null && widget.currentSoc != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  est.rangeNowKm < widget.reportedRange!
                      ? AppLocalizations.of(context)!.worseEfficiencyMsg
                      : AppLocalizations.of(context)!.betterEfficiencyMsg,
                  style: const TextStyle(color: textColor, fontSize: 11, fontStyle: FontStyle.italic),
                ),
              ),
          ],
        ],
      ),
    );
  }
}



class PowerCard extends StatelessWidget {
  final VehicleStatus status;
  const PowerCard({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
    final es = Localizations.localeOf(context).languageCode == 'es';
    final kw = status.batteryPowerKw;
    const textColor = Color(0xFF0D3B66);
    if (kw == null) return const SizedBox.shrink();

    // La interpretacion la decide el ESTADO del coche, no la magnitud.
    //
    // Antes se clasificaba solo por kW, asi que con el coche aparcado y 1,1 kW
    // de consumo parasito la tarjeta decia "Consumo eficiente" — que no
    // significa nada, porque no hay nada que estar conduciendo. Y con el coche
    // quieto "Regenerando" es fisicamente imposible: no hay ruedas girando.
    //
    // Ademas, el `sign` de antes devolvia cadena vacia en las DOS ramas, asi
    // que el signo nunca llegaba a pintarse.
    // El TCU duerme unos 13 minutos despues de cerrar el coche, y a partir de
    // ahi la nube devuelve el ULTIMO estado conocido: speed, gearStatus y
    // vehicleState envejecen todos juntos. Por eso la version anterior decia
    // "consumo bajo en marcha" con el coche aparcado en el garaje: leia una
    // velocidad de horas antes.
    //
    // Ningun campo del payload salva esto, asi que la regla es no afirmar
    // contexto si el dato no es reciente. La edad viene en el propio snapshot,
    // en signal.sts (milisegundos).
    int? edadTmp;
    final sig = status.raw['signal'];
    if (sig is Map) {
      final t = sig['sts'] ?? sig['1'];
      final ms = t is num ? t.toInt() : (t is String ? int.tryParse(t) : null);
      if (ms != null && ms > 1000000000000) {
        edadTmp = DateTime.now()
            .difference(DateTime.fromMillisecondsSinceEpoch(ms))
            .inMinutes;
      }
    }
    final int edad = edadTmp ?? -1;
    final fresco = edad >= 0 && edad < 15;

    String edadTxt() {
      if (edad < 0) return '';
      if (edad < 60) return (es ? 'hace ' : '') + edad.toString() + (es ? ' min' : ' min ago');
      final h = edad ~/ 60;
      if (h < 24) return (es ? 'hace ' : '') + h.toString() + (es ? ' h' : ' h ago');
      return (es ? 'hace ' : '') + (h ~/ 24).toString() + (es ? ' d' : ' d ago');
    }

    final enMarcha = fresco && (status.speed ?? 0) > 1.0;
    final enchufado = status.isPluggedIn;
    final abs = kw.abs();
    final obj = (gMaxRangeKm > 0) ? gBatteryKwh / gMaxRangeKm * 100.0 : 0.0;
    final kmPorHora = obj > 0 ? (abs * 100.0 / obj) : 0.0;

    Color c;
    String note;
    String detalle;
    if (!fresco) {
      final e = edadTxt();
      c = const Color(0xFF5B87AC);
      note = (es ? 'Ultimo dato conocido' : 'Last known value') +
          (e.isEmpty ? '' : ', ' + e);
      detalle = es
          ? 'El coche no esta respondiendo ahora mismo, asi que no se puede saber si estaba en marcha, parado o cargando cuando se midio este valor.'
          : 'The car is not responding right now, so there is no way to tell whether it was moving, parked or charging when this was measured.';
    } else if (enchufado) {
      c = const Color(0xFF2A6FD0);
      note = es ? 'Entrando en la bateria' : 'Going into the battery';
      detalle = es
          ? 'El coche esta enchufado.'
          : 'The car is plugged in.';
    } else if (enMarcha && kw < -0.2) {
      c = const Color(0xFF2A6FD0);
      note = es ? 'Regenerando al frenar' : 'Regenerating while braking';
      detalle = es
          ? 'El motor devuelve energia a la bateria en lugar de perderla en los frenos.'
          : 'The motor is returning energy to the battery instead of wasting it as heat.';
    } else if (enMarcha) {
      if (abs <= 10) {
        c = const Color(0xFF2A9D8F);
        note = es ? 'Consumo bajo en marcha' : 'Low draw while driving';
      } else if (abs <= 30) {
        c = const Color(0xFFE9A23B);
        note = es ? 'Consumo medio en marcha' : 'Medium draw while driving';
      } else {
        c = const Color(0xFFE76F51);
        note = es ? 'Consumo alto en marcha' : 'High draw while driving';
      }
      detalle = kmPorHora > 0
          ? (es
              ? 'A este ritmo sostenido gastarias la autonomia de unos ${kmPorHora.round()} km cada hora.'
              : 'Held steady, this would use about ${kmPorHora.round()} km of range per hour.')
          : (es ? 'Potencia que sale de la bateria ahora mismo.' : 'Power leaving the battery right now.');
    } else {
      // Coche parado y sin enchufar: clima, gestion termica, electronica.
      // Aqui NO se juzga la eficiencia, porque no se esta conduciendo.
      c = abs > 3 ? const Color(0xFFE9A23B) : const Color(0xFF2A9D8F);
      note = es ? 'Consumo con el coche parado' : 'Draw while parked';
      detalle = kmPorHora > 0
          ? (es
              ? 'Climatizacion, gestion termica de la bateria y electronica. A este ritmo perderias unos ${kmPorHora.round()} km de autonomia por hora.'
              : 'Climate, battery thermal management and electronics. At this rate you would lose about ${kmPorHora.round()} km of range per hour.')
          : (es
              ? 'Climatizacion, gestion termica de la bateria y electronica.'
              : 'Climate, battery thermal management and electronics.');
    }
    final valueStr = '${abs.toStringAsFixed(1)} kW';

    return Container(
      decoration: BoxDecoration(color: const Color(0xFFBFE0FA), borderRadius: BorderRadius.circular(16)),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(es ? 'Potencia de bateria' : 'Battery power',
              style: const TextStyle(fontWeight: FontWeight.bold, color: textColor, fontSize: 15)),
          const SizedBox(height: 8),
          Row(
            children: [
              Icon((enchufado || kw < -0.2) ? Icons.battery_charging_full : Icons.bolt,
                  color: c, size: 30),
              const SizedBox(width: 8),
              Text(valueStr, style: TextStyle(color: c, fontWeight: FontWeight.bold, fontSize: 26)),
            ],
          ),
          const SizedBox(height: 4),
          Text(note, style: TextStyle(color: c, fontWeight: FontWeight.w600, fontSize: 13)),
          const SizedBox(height: 2),
          const SizedBox(height: 4),
          Text(detalle, style: const TextStyle(color: textColor, fontSize: 12)),
          const SizedBox(height: 4),
          Text(
            es
                ? 'Es una foto puntual, no un promedio.'
                : 'A single reading, not an average.',
            style: const TextStyle(color: textColor, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class TirePressureCard extends StatelessWidget {
  final VehicleStatus status;
  final String? carType;
  const TirePressureCard({super.key, required this.status, this.carType});

  String _bar(int? kpa) => kpa == null ? '--' : (kpa / 100).toStringAsFixed(2);

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFFBFE0FA);
    const textColor = Color(0xFF0D3B66);

    if (!modeloSoporta(carType, kFeatTirePressure)) {
      // B03X (Jose Manuel, issue #2): sin sensores de presion de fabrica;
      // mejor un aviso claro que cuatro ruedas con '--'.
      return Container(
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16)),
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(AppLocalizations.of(context)!.tirePressureTitle,
                style: const TextStyle(fontWeight: FontWeight.bold, color: textColor, fontSize: 15)),
            const SizedBox(height: 8),
            Text(
              Localizations.localeOf(context).languageCode == 'es'
                  ? 'Este modelo no dispone de sensores de presion de neumaticos.'
                  : 'This model has no tire pressure sensors.',
              style: const TextStyle(color: textColor, fontSize: 12),
            ),
          ],
        ),
      );
    }

    Widget tile(String label, int? kpa) => Expanded(
          child: Column(
            children: [
              Text(AppLocalizations.of(context)!.barUnit(_bar(kpa)), style: const TextStyle(color: textColor, fontWeight: FontWeight.bold, fontSize: 14)),
              Text(label, style: const TextStyle(color: textColor, fontSize: 11)),
            ],
          ),
        );

    return Container(
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16)),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(AppLocalizations.of(context)!.tirePressureTitle, style: const TextStyle(fontWeight: FontWeight.bold, color: textColor, fontSize: 15)),
          const SizedBox(height: 10),
          Row(children: [
            tile(AppLocalizations.of(context)!.tireFrontLeft, status.leftFrontTireKpa),
            tile(AppLocalizations.of(context)!.tireFrontRight, status.rightFrontTireKpa),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            tile(AppLocalizations.of(context)!.tireRearLeft, status.leftRearTireKpa),
            tile(AppLocalizations.of(context)!.tireRearRight, status.rightRearTireKpa),
          ]),
          if (status.tirePressureAlerts.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFE76F51),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      (Localizations.localeOf(context).languageCode == 'es'
                              ? 'Revisa la presion: '
                              : 'Check pressure: ') +
                          status.tirePressureAlerts.join(', '),
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}



class _Charger {
  final double lat;
  final double lon;
  final String name;
  final String? operator;
  final String? power;
  _Charger(this.lat, this.lon, this.name, this.operator, this.power);
}

class FullMapScreen extends StatefulWidget {
  final double latitude;
  final double longitude;
  const FullMapScreen({super.key, required this.latitude, required this.longitude});

  @override
  State<FullMapScreen> createState() => _FullMapScreenState();
}

class _FullMapScreenState extends State<FullMapScreen> {
  List<_Charger> _chargers = [];
  bool _loading = false;
  bool _tried = false;

  @override
  void initState() {
    super.initState();
    _loadChargers();
  }

  Future<void> _loadChargers() async {
    setState(() => _loading = true);
    try {
      final lat = widget.latitude, lon = widget.longitude;
      final q =
          '[out:json][timeout:20];node["amenity"="charging_station"](around:5000,$lat,$lon);out body 60;';
      final uri = Uri.parse('https://overpass-api.de/api/interpreter');
      final resp = await plain_http.post(uri,
          headers: {'User-Agent': 'LMB10-app (uso personal)'},
          body: {'data': q}).timeout(const Duration(seconds: 25));
      if (resp.statusCode == 200) {
        final data = json.decode(resp.body) as Map<String, dynamic>;
        final els = (data['elements'] as List?) ?? [];
        final list = <_Charger>[];
        for (final e in els) {
          final m = Map<String, dynamic>.from(e as Map);
          final la = (m['lat'] as num?)?.toDouble();
          final lo = (m['lon'] as num?)?.toDouble();
          if (la == null || lo == null) continue;
          final tags = Map<String, dynamic>.from(m['tags'] ?? {});
          final name = (tags['name'] ?? tags['operator'] ?? 'Punto de carga').toString();
          final op = tags['operator']?.toString();
          final power = (tags['maxpower'] ?? tags['socket:type2:output'] ?? tags['charging_station:output'])?.toString();
          list.add(_Charger(la, lo, name, op, power));
        }
        if (mounted) setState(() => _chargers = list);
      }
    } catch (_) {
    }
    if (mounted) setState(() { _loading = false; _tried = true; });
  }

  Future<void> _navigateTo(_Charger c) async {
    final es = Localizations.localeOf(context).languageCode == 'es';
    // Google Maps web/app: el esquema https siempre resuelve si hay navegador
    // o Maps. Intentamos primero geo: (app de mapas), luego el enlace web.
    final geo = Uri.parse('geo:${c.lat},${c.lon}?q=${c.lat},${c.lon}(${Uri.encodeComponent(c.name)})');
    final web = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=${c.lat},${c.lon}');
    try {
      final okGeo = await launchUrl(geo, mode: LaunchMode.externalApplication);
      if (okGeo) return;
    } catch (_) {}
    try {
      await launchUrl(web, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(es ? 'No se pudo abrir la navegacion' : 'Could not open navigation')));
      }
    }
  }

  void _showCharger(_Charger c) {
    final es = Localizations.localeOf(context).languageCode == 'es';
    final dist = Geolocator.distanceBetween(widget.latitude, widget.longitude, c.lat, c.lon);
    final distStr = dist >= 1000 ? '${(dist / 1000).toStringAsFixed(1)} km' : '${dist.round()} m';
    showModalBottomSheet(
      context: context,
      builder: (_) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.ev_station, color: Color(0xFF2A9D8F), size: 28),
                const SizedBox(width: 10),
                Expanded(child: Text(c.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
              ],
            ),
            const SizedBox(height: 8),
            if (c.operator != null) Text('${es ? 'Operador' : 'Operator'}: ${c.operator}'),
            if (c.power != null) Text('${es ? 'Potencia' : 'Power'}: ${c.power}'),
            Text('${es ? 'Distancia' : 'Distance'}: $distStr'),
            const SizedBox(height: 4),
            Text(
              es ? 'Datos de OpenStreetMap. Sin disponibilidad en vivo.' : 'OpenStreetMap data. No live availability.',
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () { Navigator.pop(context); _navigateTo(c); },
                icon: const Icon(Icons.directions),
                label: Text(es ? 'Ir (en el movil)' : 'Go (on phone)'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final es = Localizations.localeOf(context).languageCode == 'es';
    final point = LatLng(widget.latitude, widget.longitude);
    return Scaffold(
      appBar: AppBar(
        title: Text(es ? 'Ubicacion del vehiculo' : 'Vehicle location'),
        actions: [
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else
            IconButton(
              icon: const Icon(Icons.ev_station),
              tooltip: es ? 'Buscar cargadores' : 'Find chargers',
              onPressed: _loadChargers,
            ),
        ],
      ),
      body: Stack(
        children: [
          FlutterMap(
            options: MapOptions(initialCenter: point, initialZoom: 15.0),
            children: [
              // Mismo motivo que el mapa compacto de ubicacion: CARTO exige
              // clave desde el 26-28/08/2026 (ver comentario mas arriba).
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.txurtxil.lpb10',
              ),
              MarkerLayer(markers: [
                for (final c in _chargers)
                  Marker(
                    point: LatLng(c.lat, c.lon),
                    width: 40,
                    height: 40,
                    child: GestureDetector(
                      onTap: () => _showCharger(c),
                      child: const Icon(Icons.ev_station, color: Color(0xFF2A9D8F), size: 32),
                    ),
                  ),
                Marker(point: point, width: 46, height: 46, child: const Icon(Icons.directions_car, color: Colors.deepPurple, size: 38)),
              ]),
            ],
          ),
          if (_tried && _chargers.isEmpty && !_loading)
            Positioned(
              left: 0,
              right: 0,
              bottom: 16,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(20)),
                  child: Text(
                    es ? 'Sin cargadores mapeados cerca' : 'No mapped chargers nearby',
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}



class _AddressCache {
  static double? _lastLat;
  static double? _lastLon;
  static String? _lastAddress;

  static const _kLat = 'addr_lat_v1';
  static const _kLon = 'addr_lon_v1';
  static const _kTxt = 'addr_txt_v1';

  /// La cache era SOLO estatica en memoria, y el refresco de fondo corre en
  /// OTRO isolate con sus propias estaticas: para el siempre estaba vacia. Si
  /// se llama desde ahi sin persistir, cada refresco de WorkManager seria una
  /// peticion a Nominatim cada 15 minutos por cada usuario, que es exactamente
  /// el uso automatizado que su politica prohibe. Persistida, la regla de los
  /// 300 m funciona entre isolates y solo se llama al mover el coche.
  static Future<void> _cargarSiHaceFalta() async {
    if (_lastAddress != null) return;
    try {
      final t = await _storage.read(key: _kTxt);
      final la = double.tryParse(await _storage.read(key: _kLat) ?? '');
      final lo = double.tryParse(await _storage.read(key: _kLon) ?? '');
      if (t != null && t.isNotEmpty && la != null && lo != null) {
        _lastAddress = t;
        _lastLat = la;
        _lastLon = lo;
      }
    } catch (_) {}
  }

  static Future<void> _guardar(String txt, double lat, double lon) async {
    try {
      await _storage.write(key: _kTxt, value: txt);
      await _storage.write(key: _kLat, value: lat.toString());
      await _storage.write(key: _kLon, value: lon.toString());
    } catch (_) {}
  }

  static Future<String> resolve(double lat, double lon) async {
    await _cargarSiHaceFalta();
    // Solo vuelve a consultar Nominatim si el coche se movio > ~300 metros,
    // para respetar su politica de uso (evitar peticiones repetidas cada 90s).
    if (_lastAddress != null && _lastLat != null && _lastLon != null) {
      final movedMeters = Geolocator.distanceBetween(_lastLat!, _lastLon!, lat, lon);
      if (movedMeters < 300) return _lastAddress!;
    }
    try {
      final uri = Uri.parse(
        'https://nominatim.openstreetmap.org/reverse?format=jsonv2&lat=$lat&lon=$lon&zoom=16&addressdetails=1',
      );
      await CarLogBridge.log('NOMINATIM peticion lat=' +
          lat.toStringAsFixed(4) + ' lon=' + lon.toStringAsFixed(4));
      final response = await plain_http.get(uri, headers: {'User-Agent': 'LMB10-app (uso personal)'});
      if (response.statusCode == 200) {
        final data = json.decode(response.body) as Map<String, dynamic>;
        final address = data['address'] as Map<String, dynamic>?;
        final road = address?['road']?.toString();
        final suburb = address?['suburb']?.toString() ?? address?['city_district']?.toString();
        final resolved = road != null
            ? (suburb != null ? '$road, $suburb' : road)
            : (data['display_name']?.toString().split(',').take(2).join(',') ?? 'Ubicacion desconocida');
        _lastAddress = resolved;
        _lastLat = lat;
        _lastLon = lon;
        await _guardar(resolved, lat, lon);
        return resolved;
      }
    } catch (_) {}
    return _lastAddress ?? 'Could not resolve address';
  }
}

Widget _abrpButton(BuildContext context, VehicleStatus s) {
  final es = Localizations.localeOf(context).languageCode == 'es';
  return Padding(
    padding: const EdgeInsets.only(top: 8),
    child: SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: () {
          final url = Abrp.deepLink(
            soc: s.preciseSoc!,
            lat: s.latitude,
            lon: s.longitude,
          );
          launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
        },
        icon: const Icon(Icons.route_outlined, size: 18),
        label: Text(es ? 'Planificar en ABRP' : 'Plan in ABRP'),
      ),
    ),
  );
}

class LocationCard extends StatefulWidget {
  final double latitude;
  final double longitude;
  const LocationCard({super.key, required this.latitude, required this.longitude});

  @override
  State<LocationCard> createState() => _LocationCardState();
}

class _LocationCardState extends State<LocationCard> {
  String _address = '';
  String _distanceLabel = '';

  @override
  void initState() {
    super.initState();
    _loadAddress();
    _loadDistance();
  }

  @override
  void didUpdateWidget(covariant LocationCard old) {
    super.didUpdateWidget(old);
    if (old.latitude != widget.latitude || old.longitude != widget.longitude) {
      _loadAddress();
      _loadDistance();
    }
  }

  Future<void> _loadAddress() async {
    final addr = await _AddressCache.resolve(widget.latitude, widget.longitude);
    if (mounted) setState(() => _address = AppLocalizations.of(context)!.parkedNear(addr));
  }

  Future<void> _loadDistance() async {
    try {
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        if (mounted) setState(() => _distanceLabel = AppLocalizations.of(context)!.enableLocationPermission);
        return;
      }
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (mounted) setState(() => _distanceLabel = AppLocalizations.of(context)!.enableGps);
        return;
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.medium),
      );
      final meters = Geolocator.distanceBetween(position.latitude, position.longitude, widget.latitude, widget.longitude);
      final label = meters >= 1000 ? '${(meters / 1000).toStringAsFixed(1)} km' : '${meters.round()} m';
      if (mounted) setState(() => _distanceLabel = AppLocalizations.of(context)!.distanceFromCurrentPosition(label));
    } catch (_) {
      if (mounted) setState(() => _distanceLabel = '');
    }
  }

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFFBFE0FA);
    const textColor = Color(0xFF0D3B66);

    return GestureDetector(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => FullMapScreen(latitude: widget.latitude, longitude: widget.longitude)),
      ),
      child: Container(
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16)),
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            const Icon(Icons.location_on, color: textColor, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_address.isEmpty ? AppLocalizations.of(context)!.resolvingAddress : _address, style: const TextStyle(color: textColor, fontWeight: FontWeight.bold, fontSize: 13)),
                  if (_distanceLabel.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(_distanceLabel, style: const TextStyle(color: textColor, fontSize: 11)),
                    ),
                ],
              ),
            ),
            const Icon(Icons.open_in_full, color: textColor, size: 16),
          ],
        ),
      ),
    );
  }
}


class _TileData {
  final IconData icon;
  final String value;
  final String label;

  /// Accion opcional al pulsar el icono del panel (v3.60.189). Solo la
  /// llevan los tiles con un comando natural asociado (cerradura, maletero,
  /// estado de carga); el resto siguen siendo informativos.
  final VoidCallback? onTap;
  _TileData(this.icon, this.value, this.label, {this.onTap});
}

class _StatTile extends StatelessWidget {
  final _TileData data;
  const _StatTile({required this.data});

  @override
  Widget build(BuildContext context) {
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(data.icon, size: 22),
        const SizedBox(height: 6),
        Text(data.value, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
        Text(data.label, style: const TextStyle(fontSize: 11, color: Colors.grey)),
      ],
    );
    final onTap = data.onTap;
    if (onTap == null) {
      return Container(
        decoration: BoxDecoration(color: const Color(0xFF141414), borderRadius: BorderRadius.circular(10)),
        padding: const EdgeInsets.all(10),
        child: content,
      );
    }
    // Con accion: Material + InkWell para que el splash del toque sea visible
    // sobre el fondo oscuro del tile.
    return Material(
      color: const Color(0xFF141414),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(padding: const EdgeInsets.all(10), child: content),
      ),
    );
  }
}

// ============================================================
// Debug: estado completo (JSON crudo) del vehiculo, con snapshot/diff
// ============================================================
class DebugStatusScreen extends StatefulWidget {
  final LeapmotorApiClient client;
  final Vehicle vehicle;
  const DebugStatusScreen({super.key, required this.client, required this.vehicle});

  @override
  State<DebugStatusScreen> createState() => _DebugStatusScreenState();
}

class _DebugStatusScreenState extends State<DebugStatusScreen> {
  Map<String, dynamic>? _current;
  Map<String, dynamic>? _snapshot;
  String _text = 'Cargando...';
  bool _loading = false;
  bool _showingDiff = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; });
    try {
      final status = await widget.client.getVehicleStatus(widget.vehicle.vin);
      setState(() {
        _current = status.raw;
        _loading = false;
        if (_showingDiff && _snapshot != null) {
          _renderDiff();
        } else {
          const encoder = JsonEncoder.withIndent('  ');
          _text = encoder.convert(status.raw);
        }
      });
    } catch (e) {
      setState(() { _text = 'Error: $e'; _loading = false; });
    }
  }

  /// SONDA del endpoint de cargas. Vuelca el cuerpo crudo sin interpretarlo:
  /// se desconoce si chargeInEnergy viene en kWh o Wh, y si los timestamps del
  /// conector son segundos o milisegundos. Se decide viendo la respuesta real.
  /// SONDA del PVPC. Vuelca la respuesta CRUDA de Red Electrica sin
  /// interpretarla: no esta confirmado el nombre exacto del endpoint, ni la
  /// estructura de "included", ni si el valor viene con impuestos incluidos.
  /// Se decide viendo la respuesta, no adivinando.
  /// SONDA del agregado diario. El widget y el informe dan kilometros
  /// distintos para el mismo dia (115 vs 92, 62 vs 41) y ambos leen de aqui.
  /// Se vuelca el fichero crudo para ver si hay entradas duplicadas por dia.
  /// Fuerza la reconstruccion completa de daily_agg desde trips.jsonl y
  /// compara el antes con el despues.
  ///
  /// El codigo del bucle acumula kmAllRaw ANTES de los filtros, asi que kmAll
  /// nunca puede ser menor que km. En los datos reales el 01/08 salia kmAll=32
  /// con km=45, lo que solo se explica si ese dia se agrego con una version
  /// anterior y la reconstruccion por marca de version no llego a dispararse.
  Future<void> _probeRebuild() async {
    setState(() {
      _loading = true;
      _showingDiff = false;
      _text = 'RECONSTRUIR: leyendo estado actual...';
    });
    final buf = StringBuffer();
    try {
      final antes = await DailyStats.load();
      final mapAntes = <String, List<double>>{};
      for (final d in antes) {
        mapAntes[d.d] = [d.kmAll, d.km];
      }
      buf.writeln('ANTES: ' + antes.length.toString() + ' dias');

      await DailyStats.rebuild();
      final desp = await DailyStats.load();
      buf.writeln('DESPUES: ' + desp.length.toString() + ' dias');
      buf.writeln('');
      buf.writeln('dia         kmAll->kmAll    km->km');
      var cambios = 0;
      for (final d in desp) {
        final a = mapAntes[d.d];
        final cambio = a == null || a[0] != d.kmAll || a[1] != d.km;
        if (cambio) cambios++;
        if (cambio || desp.indexOf(d) >= desp.length - 8) {
          buf.writeln(d.d + '  ' +
              (a == null ? '--' : a[0].toStringAsFixed(0)).padLeft(6) +
              ' -> ' + d.kmAll.toStringAsFixed(0).padLeft(5) +
              '   ' + (a == null ? '--' : a[1].toStringAsFixed(0)).padLeft(5) +
              ' -> ' + d.km.toStringAsFixed(0).padLeft(5) +
              (cambio ? '  *' : ''));
        }
      }
      buf.writeln('');
      buf.writeln('DIAS QUE CAMBIARON: ' + cambios.toString());
    } catch (e) {
      buf.writeln('EXCEPCION: ' + e.toString());
    }
    if (mounted) setState(() { _text = buf.toString(); _loading = false; });
  }

  Future<void> _probeAgg() async {
    setState(() {
      _loading = true;
      _showingDiff = false;
      _text = 'Leyendo agregado diario...';
    });
    final buf = StringBuffer();
    try {
      final dias = await DailyStats.load();
      buf.writeln('ENTRADAS EN daily_agg: ' + dias.length.toString());
      buf.writeln('');

      // Duplicados por clave: si los hay, kmDia se queda con el ultimo y
      // totalizar los suma todos, y de ahi la discrepancia.
      final cuenta = <String, int>{};
      for (final d in dias) {
        cuenta[d.d] = (cuenta[d.d] ?? 0) + 1;
      }
      final dup = cuenta.entries.where((e) => e.value > 1).toList();
      buf.writeln('DIAS DUPLICADOS: ' + dup.length.toString());
      for (final e in dup) {
        buf.writeln('  ' + e.key + ' x' + e.value.toString());
      }
      buf.writeln('');

      buf.writeln('ULTIMOS 12 DIAS');
      buf.writeln('dia         kmAll     km    soc  segs  pts');
      final ult = dias.length > 12 ? dias.sublist(dias.length - 12) : dias;
      for (final d in ult) {
        buf.writeln(d.d +
            '  ' + d.kmAll.toStringAsFixed(1).padLeft(8) +
            '  ' + d.km.toStringAsFixed(1).padLeft(6) +
            '  ' + d.soc.toStringAsFixed(1).padLeft(5) +
            '  ' + d.segs.toString().padLeft(4) +
            '  ' + d.pts.toString().padLeft(4));
      }
      buf.writeln('');

      // Lo mismo que hace el informe, para comparar
      final precios = await preciosPorDia();
      for (final clave in ['2026-08-05', '2026-08-06']) {
        final sel = dias.where((a) => a.d == clave);
        final t = totalizar(sel, precios);
        buf.writeln(clave + ': entradas=' + sel.length.toString() +
            '  totalizar.km=' + t.km.toStringAsFixed(1) +
            '  kWh=' + t.kwh.toStringAsFixed(1));
      }
    } catch (e) {
      buf.writeln('EXCEPCION: ' + e.toString());
    }
    if (mounted) setState(() { _text = buf.toString(); _loading = false; });
  }

  Future<void> _probePvpc() async {
    setState(() {
      _loading = true;
      _showingDiff = false;
      _text = 'Consultando precios de Red Electrica...';
    });
    final buf = StringBuffer();
    final hoy = DateTime.now();
    String d(DateTime x) => x.year.toString().padLeft(4, '0') + '-' +
        x.month.toString().padLeft(2, '0') + '-' +
        x.day.toString().padLeft(2, '0');

    for (final prueba in [
      ['REData precios-mercados-tiempo-real',
       'https://apidatos.ree.es/es/datos/mercados/precios-mercados-tiempo-real'
           '?start_date=' + d(hoy) + 'T00:00&end_date=' + d(hoy) +
           'T23:59&time_trunc=hour&geo_limit=peninsula'],
      ['REData sin geo_limit',
       'https://apidatos.ree.es/es/datos/mercados/precios-mercados-tiempo-real'
           '?start_date=' + d(hoy) + 'T00:00&end_date=' + d(hoy) +
           'T23:59&time_trunc=hour'],
      ['preciodelaluz.org (alternativa sin token)',
       'https://api.preciodelaluz.org/v1/prices/all?zone=PCB'],
    ]) {
      buf.writeln('### ' + prueba[0]);
      try {
        final r = await plain_http
            .get(Uri.parse(prueba[1]), headers: {'Accept': 'application/json'})
            .timeout(const Duration(seconds: 15));
        var cuerpo = r.body;
        if (cuerpo.length > 1400) cuerpo = cuerpo.substring(0, 1400) + '...(recortado)';
        buf.writeln('HTTP ' + r.statusCode.toString());
        buf.writeln(cuerpo);
      } catch (e) {
        buf.writeln('EXCEPCION: ' + e.toString());
      }
      buf.writeln('');
    }
    if (mounted) setState(() { _text = buf.toString(); _loading = false; });
  }

  Future<void> _probeCharges() async {
    setState(() {
      _loading = true;
      _showingDiff = false;
      _text = 'Consultando historial de cargas en la nube...';
    });
    try {
      final raw = await widget.client.probeChargeHistoryRaw(widget.vehicle.vin);
      setState(() { _text = raw; _loading = false; });
    } catch (e) {
      setState(() { _text = 'Error en la sonda de cargas:\n\n$e'; _loading = false; });
    }
  }

  Future<void> _probeFota() async {
    setState(() {
      _loading = true;
      _showingDiff = false;
      _text = 'Sondeando centro de mensajes y claves del vehiculo...';
    });
    try {
      final raw = await widget.client.probeFotaRaw(widget.vehicle.vin);
      setState(() { _text = raw; _loading = false; });
    } catch (e) {
      setState(() { _text = 'Error en la sonda FOTA:\n\n$e'; _loading = false; });
    }
  }

  Future<void> _probeDerechos() async {
    setState(() {
      _loading = true;
      _showingDiff = false;
      _text = 'Sondeando cmdIds sin documentar (161/280/340/440/460)...';
    });
    try {
      final raw = await widget.client.probeDerechosRaw(widget.vehicle.vin);
      setState(() { _text = raw; _loading = false; });
    } catch (e) {
      setState(() { _text = 'Error en la sonda de derechos:\n\n$e'; _loading = false; });
    }
  }


  void _saveSnapshot() {
    if (_current == null) return;
    setState(() {
      _snapshot = Map<String, dynamic>.from(_current!);
      _showingDiff = false;
      _text = 'Snapshot guardado (${_snapshot!.length} campos). Ejecuta ahora el comando en Controles, vuelve aqui y pulsa "Comparar con snapshot".';
    });
  }

  void _renderDiff() {
    if (_snapshot == null || _current == null) return;
    final allKeys = {..._snapshot!.keys, ..._current!.keys}.toList()..sort();
    final buf = StringBuffer();
    var changedCount = 0;
    for (final key in allKeys) {
      final before = _snapshot![key];
      final after = _current![key];
      final beforeStr = before is Map ? '(objeto anidado, omitido)' : before.toString();
      final afterStr = after is Map ? '(objeto anidado, omitido)' : after.toString();
      if (before is Map || after is Map) continue; // el sub-mapa "signal" y "config" se listan aparte abajo
      if (beforeStr != afterStr) {
        changedCount++;
        buf.writeln('$key:');
        buf.writeln('  antes:   $beforeStr');
        buf.writeln('  despues: $afterStr');
        buf.writeln();
      }
    }
    // Tambien diffear dentro de "signal" (los IDs numericos crudos), que es donde
    // pueden aparecer campos que aun no tenemos mapeados a nombre legible.
    final beforeSignal = (_snapshot!['signal'] as Map?) ?? {};
    final afterSignal = (_current!['signal'] as Map?) ?? {};
    final signalKeys = {...beforeSignal.keys, ...afterSignal.keys}.toList()
      ..sort((a, b) => a.toString().compareTo(b.toString()));
    for (final key in signalKeys) {
      final b = beforeSignal[key];
      final a = afterSignal[key];
      if (b.toString() != a.toString()) {
        changedCount++;
        buf.writeln('signal.$key:');
        buf.writeln('  antes:   $b');
        buf.writeln('  despues: $a');
        buf.writeln();
      }
    }
    setState(() {
      _showingDiff = true;
      _text = changedCount == 0
          ? 'Sin cambios: ningun campo (ni en signal) vario respecto al snapshot guardado.'
          : '$changedCount campo(s) cambiaron respecto al snapshot:\n\n${buf.toString()}';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context)!.debugScreenTitle),
        actions: [
          IconButton(
            icon: _loading
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _current == null ? null : _saveSnapshot,
                    child: Text(AppLocalizations.of(context)!.saveSnapshotButton),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton(
                    onPressed: _snapshot == null ? null : _renderDiff,
                    child: Text(AppLocalizations.of(context)!.compareSnapshotButton),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _loading ? null : _probeCharges,
                icon: const Icon(Icons.ev_station_outlined, size: 18),
                label: Text(Localizations.localeOf(context).languageCode == 'es'
                    ? 'Sonda: historial de cargas (nube)'
                    : 'Probe: charge history (cloud)'),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _loading ? null : _probeFota,
                icon: const Icon(Icons.system_update_alt, size: 18),
                label: Text(Localizations.localeOf(context).languageCode == 'es'
                    ? 'Sonda: FOTA (mensajes y version)'
                    : 'Probe: FOTA (messages and version)'),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _loading ? null : _probeDerechos,
                icon: const Icon(Icons.key_outlined, size: 18),
                label: Text(Localizations.localeOf(context).languageCode == 'es'
                    ? 'Sonda: derechos sin documentar (5 cmdIds)'
                    : 'Probe: undocumented rights (5 cmdIds)'),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _loading ? null : _probePvpc,
                icon: const Icon(Icons.bolt_outlined, size: 18),
                label: Text(Localizations.localeOf(context).languageCode == 'es'
                    ? 'Sonda: precios PVPC (Red Electrica)'
                    : 'Probe: PVPC prices (grid operator)'),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _loading ? null : _probeAgg,
                icon: const Icon(Icons.table_chart_outlined, size: 18),
                label: Text(Localizations.localeOf(context).languageCode == 'es'
                    ? 'Sonda: agregado diario (km)'
                    : 'Probe: daily aggregate (km)'),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _loading ? null : _probeRebuild,
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(Localizations.localeOf(context).languageCode == 'es'
                    ? 'Reconstruir agregado diario'
                    : 'Rebuild daily aggregate'),
              ),
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: SelectableText(_text, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================
// Controles
// ============================================================
class ControlsScreen extends StatefulWidget {
  final LeapmotorApiClient client;
  final Vehicle vehicle;
  final String pin;
  const ControlsScreen({super.key, required this.client, required this.vehicle, required this.pin});
  @override
  State<ControlsScreen> createState() => _ControlsScreenState();
}

class _ControlsScreenState extends State<ControlsScreen> {
  bool _busy = false;
  String? _lastMessage;
  String? _armado;
  int? _windowsCommanded; // posicion comandada %, no medida (#44)
  Timer? _armTimer;
  List<String> _registro = [];
  static const _logStore = FlutterSecureStorage();
  static const _kLog = 'lm_shortcuts_log_v1';

  bool? _locked;
  int _driverSeatHeat = 0;
  int _passengerSeatHeat = 0;
  int _driverSeatVent = 0;
  int _passengerSeatVent = 0;
  double? _chargeLimit;
  bool _loadingChargeLimit = true;
  double _speedLimit = 130;
  /// Limite de velocidad TAL COMO LO TIENE EL COCHE.
  double? _carSpeedLimit;
  bool? _carSpeedActive;

  @override
  void initState() {
    super.initState();
    _loadCurrentChargeLimit();
    _cargarRegistro();
  }

  @override
  void dispose() {
    _armTimer?.cancel();
    super.dispose();
  }

  Future<void> _cargarRegistro() async {
    final raw = await _logStore.read(key: _kLog);
    if (raw == null) return;
    try {
      final lista = List<String>.from(json.decode(raw));
      if (mounted) setState(() => _registro = lista);
    } catch (_) {}
  }

  Future<void> _anotar(String accion) async {
    final ahora = DateTime.now();
    final linea = ahora.hour.toString().padLeft(2, '0') +
        ':' +
        ahora.minute.toString().padLeft(2, '0') +
        ' - ' +
        accion;
    _registro.insert(0, linea);
    if (_registro.length > 20) _registro = _registro.sublist(0, 20);
    await _logStore.write(key: _kLog, value: json.encode(_registro));
  }

  Future<void> _loadCurrentChargeLimit() async {
    try {
      final status = await widget.client.getVehicleStatus(widget.vehicle.vin);
      final sl = (status.raw['speedLimit'] as num?)?.toDouble();
      final sa = (status.raw['speedLimitActive'] as num?)?.toInt();
      setState(() {
        _chargeLimit = (status.chargeLimitPercent ?? 100).toDouble().clamp(50, 100);
        _loadingChargeLimit = false;
        _locked = status.isLocked;
        // Mismo viaje, sin peticion extra.
        if (sl != null && sl > 0) {
          _carSpeedLimit = sl;
          _speedLimit = sl.clamp(30, 150);
        }
        if (sa != null) _carSpeedActive = sa != 0;
      });
    } catch (_) {
      setState(() { _chargeLimit = 100; _loadingChargeLimit = false; });
    }
  }

  /// Arma una accion sensible: primer toque avisa, segundo dentro de 8s
  /// ejecuta de verdad. Mismo patron que el widget de escritorio.
  void _armar(String id) {
    setState(() => _armado = id);
    _armTimer?.cancel();
    _armTimer = Timer(const Duration(seconds: 8), () {
      if (mounted) setState(() => _armado = null);
    });
  }

  Future<void> _run(String label, Future<void> Function() action, {String? confirmId}) async {
    if (await modoSoloLectura()) {
      setState(() => _lastMessage = '$label: Modo solo lectura activado');
      return;
    }
    if (confirmId != null && _armado != confirmId) {
      _armar(confirmId);
      return;
    }
    _armTimer?.cancel();
    setState(() { _busy = true; _lastMessage = null; _armado = null; });
    try {
      await action();
      setState(() => _lastMessage = '$label: OK');
      await _anotar(label);
    } catch (e) {
      setState(() => _lastMessage = '$label: ${_friendlyError(e)}');
      await _anotar(label + ' (fallo)');
    } finally {
      setState(() => _busy = false);
    }
  }

  // Traduce errores crudos de la nube a mensajes utiles. "No such permission"
  // (Error 40) suele significar que la funcion no esta habilitada en el coche
  // o no la soporta este vehiculo, no que la app falle.
  String _friendlyError(Object e) {
    final es = Localizations.localeOf(context).languageCode == 'es';
    final msg = e.toString();
    if (msg.contains('No such permission') || msg.contains('Error 40')) {
      return es
          ? 'no disponible. Puede que debas activar esta funcion en los ajustes del coche, o que tu vehiculo no la soporte.'
          : 'not available. You may need to enable this function in the car settings, or your vehicle may not support it.';
    }
    return 'Error - $e';
  }

  Future<void> _toggleSoloLectura() async {
    final activo = await modoSoloLectura();
    await setModoSoloLectura(!activo);
    if (!mounted) return;
    setState(() {});
    final es = Localizations.localeOf(context).languageCode == 'es';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
      !activo
          ? (es ? 'Modo solo lectura activado' : 'Read-only mode on')
          : (es ? 'Modo solo lectura desactivado' : 'Read-only mode off'),
    )));
  }

  @override
  Widget build(BuildContext context) {
    final vin = widget.vehicle.vin;
    final pin = widget.pin;
    final c = widget.client;
    final es = Localizations.localeOf(context).languageCode == 'es';
    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context)!.controlsScreenTitle),
        actions: [
          FutureBuilder<bool>(
            future: modoSoloLectura(),
            builder: (ctx, snap) {
              final activo = snap.data ?? false;
              return IconButton(
                icon: Icon(activo ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                tooltip: es ? 'Modo solo lectura' : 'Read-only mode',
                onPressed: _toggleSoloLectura,
              );
            },
          ),
        ],
      ),
      body: AbsorbPointer(
        absorbing: _busy,
        child: ListView(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).padding.bottom),
          children: [
            if (_busy) const LinearProgressIndicator(),
            if (_lastMessage != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(_lastMessage!, style: const TextStyle(color: Colors.amber)),
              ),
            if (_locked != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: _armado == 'todo'
                          ? Colors.amber
                          : (_locked! ? const Color(0xFF8A5A12) : const Color(0xFF0D3B66)),
                      padding: const EdgeInsets.symmetric(vertical: 16),
                    ),
                    onPressed: () => _run(
                      _locked! ? 'Abrir todo' : 'Cerrar todo',
                      () async {
                        if (_locked!) {
                          await c.openTrunk(vin, pin);
                          await Future.delayed(const Duration(milliseconds: 1200));
                          await c.unlockVehicle(vin, pin);
                        } else {
                          await c.closeTrunk(vin, pin);
                          await Future.delayed(const Duration(milliseconds: 1200));
                          await c.lockVehicle(vin, pin);
                        }
                        final st = await c.getVehicleStatus(vin);
                        if (mounted) setState(() => _locked = st.isLocked);
                      },
                      confirmId: 'todo',
                    ),
                    icon: Icon(_armado == 'todo' ? Icons.help_outline : (_locked! ? Icons.lock_open : Icons.lock)),
                    label: Text(
                      _armado == 'todo'
                          ? (es ? 'Pulsa otra vez para confirmar' : 'Tap again to confirm')
                          : (_locked! ? (es ? 'Abrir todo' : 'Open all') : (es ? 'Cerrar todo' : 'Close all')),
                      style: const TextStyle(fontSize: 15),
                    ),
                  ),
                ),
              ),
            _sectionTitle(AppLocalizations.of(context)!.sectionSentry),
            _actionGrid([
              _ActionBtn(AppLocalizations.of(context)!.actionSentryOn, Icons.security, () => _run(AppLocalizations.of(context)!.actionSentryOn, () => c.sentryModeOn(vin, pin))),
              _ActionBtn(AppLocalizations.of(context)!.actionSentryOff, Icons.gpp_bad_outlined, () => _run(AppLocalizations.of(context)!.actionSentryOff, () => c.sentryModeOff(vin, pin))),
            ]),
            _sectionTitle(AppLocalizations.of(context)!.sectionActions),
            _actionGrid([
              _ActionBtn(AppLocalizations.of(context)!.actionLock, Icons.lock, () => _run(AppLocalizations.of(context)!.actionLock, () async { await markManualLockAction(); await c.lockVehicle(vin, pin); })),
              _ActionBtn(_armado == 'unlock' ? (es ? '¿Confirmar?' : 'Confirm?') : AppLocalizations.of(context)!.actionUnlock, Icons.lock_open, () => _run(AppLocalizations.of(context)!.actionUnlock, () async { await markManualLockAction(); await c.unlockVehicle(vin, pin); }, confirmId: 'unlock')),
              _ActionBtn(_armado == 'trunk' ? (es ? '¿Confirmar?' : 'Confirm?') : AppLocalizations.of(context)!.actionTrunkOpen, Icons.inventory_2, () => _run(AppLocalizations.of(context)!.actionTrunkOpen, () => c.openTrunk(vin, pin), confirmId: 'trunk')),
              if (modeloSoporta(widget.vehicle.carType, kFeatTrunkClose))
                _ActionBtn(AppLocalizations.of(context)!.actionTrunkClose, Icons.inventory_2_outlined, () => _run(AppLocalizations.of(context)!.actionTrunkClose, () => c.closeTrunk(vin, pin))),
              _ActionBtn(AppLocalizations.of(context)!.actionFindCar, Icons.location_searching, () => _run(AppLocalizations.of(context)!.actionFindCar, () => c.findVehicle(vin, pin))),
              _ActionBtn(AppLocalizations.of(context)!.actionUnlockCharger, Icons.ev_station, () => _run(AppLocalizations.of(context)!.actionUnlockCharger, () => c.unlockCharger(vin, pin))),
            ]),
            _sectionTitle(AppLocalizations.of(context)!.sectionClimate),
            _actionGrid([
              _ActionBtn(AppLocalizations.of(context)!.actionQuickHeat, Icons.whatshot, () => _run(AppLocalizations.of(context)!.actionQuickHeat, () => c.quickHeat(vin, pin))),
              _ActionBtn(AppLocalizations.of(context)!.actionQuickCool, Icons.ac_unit, () => _run(AppLocalizations.of(context)!.actionQuickCool, () => c.quickCool(vin, pin))),
              _ActionBtn(AppLocalizations.of(context)!.actionDefrost, Icons.blur_on, () => _run(AppLocalizations.of(context)!.actionDefrost, () => c.windshieldDefrost(vin, pin))),
              _ActionBtn(AppLocalizations.of(context)!.actionAcOff, Icons.power_settings_new, () => _run(AppLocalizations.of(context)!.actionAcOff, () => c.acOff(vin, pin, carType: widget.vehicle.carType))),
            ]),
            _sectionTitle(AppLocalizations.of(context)!.sectionComfort),
            _actionGrid([
              if (modeloSoporta(widget.vehicle.carType, kFeatSteeringHeat))
                _ActionBtn(AppLocalizations.of(context)!.actionSteeringHeatOn, Icons.back_hand, () => _run(AppLocalizations.of(context)!.actionSteeringHeatOn, () => c.steeringWheelHeatOn(vin, pin))),
              if (modeloSoporta(widget.vehicle.carType, kFeatSteeringHeat))
                _ActionBtn(AppLocalizations.of(context)!.actionSteeringHeatOff, Icons.back_hand_outlined, () => _run(AppLocalizations.of(context)!.actionSteeringHeatOff, () => c.steeringWheelHeatOff(vin, pin))),
              _ActionBtn(AppLocalizations.of(context)!.actionMirrorHeatOn, Icons.airline_seat_recline_extra, () => _run(AppLocalizations.of(context)!.actionMirrorHeatOn, () => c.mirrorHeatOn(vin, pin))),
              _ActionBtn(AppLocalizations.of(context)!.actionMirrorHeatOff, Icons.airline_seat_recline_normal, () => _run(AppLocalizations.of(context)!.actionMirrorHeatOff, () => c.mirrorHeatOff(vin, pin))),
            ]),
            _sectionTitle(AppLocalizations.of(context)!.sectionSunshadeWindows),
            _actionGrid([
              if (modeloSoporta(widget.vehicle.carType, kFeatSunshade))
                _ActionBtn(AppLocalizations.of(context)!.actionSunshadeOpen, Icons.blinds, () => _run(AppLocalizations.of(context)!.actionSunshadeOpen, () => c.sunshadeOpen(vin, pin))),
              if (modeloSoporta(widget.vehicle.carType, kFeatSunshade))
                _ActionBtn(AppLocalizations.of(context)!.actionSunshadeClose, Icons.blinds_closed, () => _run(AppLocalizations.of(context)!.actionSunshadeClose, () => c.sunshadeClose(vin, pin))),
              for (final pct in kWindowStopsPercent)
                _ActionBtn(
                  _armado == 'windows$pct'
                      ? (es ? '¿Confirmar?' : 'Confirm?')
                      : (es ? 'Ventanillas $pct%' : 'Windows $pct%'),
                  pct == 0 ? Icons.window_outlined : Icons.window,
                  () => _run(
                    es ? 'Ventanillas $pct%' : 'Windows $pct%',
                    () async {
                      await c.windowsToPercent(vin, pin, pct);
                      if (mounted) setState(() => _windowsCommanded = pct);
                    },
                    confirmId: pct == 0 ? null : 'windows$pct',
                  ),
                ),
            ]),
            if (_windowsCommanded != null)
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 6),
                child: Text(
                  es
                      ? 'Posición comandada: $_windowsCommanded% (las 4 a la vez; el coche no confirma el % medido)'
                      : 'Commanded position: $_windowsCommanded% (all 4 together; car does not confirm measured %)',
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
              ),
            _sectionTitle(AppLocalizations.of(context)!.sectionSpeedLimit),
            if (_carSpeedActive != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  (es
                          ? (_carSpeedActive! ? 'Activo en el coche' : 'Inactivo en el coche')
                          : (_carSpeedActive! ? 'Active in the car' : 'Inactive in the car')) +
                      (_carSpeedLimit != null ? '  -  ' + _carSpeedLimit!.round().toString() + ' km/h' : ''),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: _carSpeedActive! ? const Color(0xFFB35A00) : const Color(0xFF5B87AC),
                  ),
                ),
              ),
            Text(AppLocalizations.of(context)!.speedLimitValue(_speedLimit.round())),
            Slider(
              value: _speedLimit,
              min: 30,
              max: 150,
              divisions: 24,
              label: '${_speedLimit.round()} km/h',
              onChanged: (v) => setState(() => _speedLimit = v),
              onChangeEnd: (v) => _run('Limite de velocidad', () => c.setSpeedLimit(vin, pin, v.round())),
            ),
            Text(
              es
                  ? 'La app puede fijar el valor, pero no activar ni desactivar el limitador: eso se hace desde la pantalla del coche.'
                  : 'The app can set the value, but cannot switch the limiter on or off: that is done from the car screen.',
              style: const TextStyle(fontSize: 11, color: Color(0xFF5B87AC)),
            ),
            _sectionTitle(AppLocalizations.of(context)!.sectionBattery),
            _actionGrid([
              _ActionBtn(AppLocalizations.of(context)!.actionPreheatOn, Icons.battery_charging_full, () => _run(AppLocalizations.of(context)!.actionPreheatOn, () => c.batteryPreheatOn(vin, pin))),
              _ActionBtn(AppLocalizations.of(context)!.actionPreheatOff, Icons.battery_std, () => _run(AppLocalizations.of(context)!.actionPreheatOff, () => c.batteryPreheatOff(vin, pin))),
            ]),
            const SizedBox(height: 8),
            if (_loadingChargeLimit)
              Text(AppLocalizations.of(context)!.readingChargeLimit)
            else ...[
              Text(AppLocalizations.of(context)!.chargeLimitValue(_chargeLimit!.round())),
              Slider(
                value: _chargeLimit!,
                min: 50,
                max: 100,
                divisions: 10,
                label: '${_chargeLimit!.round()}%',
                onChanged: (v) => setState(() => _chargeLimit = v),
                onChangeEnd: (v) => _run('Limite de carga', () => c.setChargeLimit(vin, pin, v.round())),
              ),
            ],
            OutlinedButton.icon(
              icon: const Icon(Icons.edit_calendar),
              label: Text(AppLocalizations.of(context)!.editFullScheduleButton),
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => ChargeScheduleScreen(client: c, vehicle: widget.vehicle, pin: pin)),
                );
              },
            ),
            const SizedBox(height: 16),
            if (modeloSoporta(widget.vehicle.carType, kFeatSeatHeat) ||
                modeloSoporta(widget.vehicle.carType, kFeatSeatVent))
              _sectionTitle(AppLocalizations.of(context)!.sectionSeats),
            if (modeloSoporta(widget.vehicle.carType, kFeatSeatHeat))
              _seatRow(AppLocalizations.of(context)!.seatDriverHeat, _driverSeatHeat, (v) {
              setState(() => _driverSeatHeat = v);
              _run('Asiento conductor calor', () => c.seatHeat(vin, pin, position: 3, level: v));
            }),
            if (modeloSoporta(widget.vehicle.carType, kFeatSeatHeat))
              _seatRow(AppLocalizations.of(context)!.seatPassengerHeat, _passengerSeatHeat, (v) {
              setState(() => _passengerSeatHeat = v);
              _run('Asiento copiloto calor', () => c.seatHeat(vin, pin, position: 2, level: v));
            }),
            if (modeloSoporta(widget.vehicle.carType, kFeatSeatVent))
              _seatRow(AppLocalizations.of(context)!.seatDriverVent, _driverSeatVent, (v) {
              setState(() => _driverSeatVent = v);
              _run('Asiento conductor vent.', () => c.seatVentilation(vin, pin, position: 3, level: v));
            }),
            if (modeloSoporta(widget.vehicle.carType, kFeatSeatVent))
              _seatRow(AppLocalizations.of(context)!.seatPassengerVent, _passengerSeatVent, (v) {
              setState(() => _passengerSeatVent = v);
              _run('Asiento copiloto vent.', () => c.seatVentilation(vin, pin, position: 2, level: v));
            }),
            const Divider(height: 32),
            Row(
              children: [
                const Icon(Icons.science_outlined, size: 18, color: Colors.orange),
                const SizedBox(width: 6),
                Text(es ? 'Experimental' : 'Experimental', style: const TextStyle(fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              es
                  ? 'Hoy investigamos espejos calefactados y carga remota en '
                      'otros proyectos de la comunidad. No estan aqui: no '
                      'tenemos el codigo exacto que el B10 necesita, y '
                      'prefiero no adivinarlo en un boton que manda algo '
                      'real al coche. Se anadiran cuando esten verificados.'
                  : 'We looked into heated mirrors and remote charging today, '
                      'seen in other community projects. Not included yet: we '
                      'do not have the exact code the B10 needs, and would '
                      'rather not guess on a button that sends something real '
                      'to the car. Added once verified.',
              style: const TextStyle(fontSize: 12, color: Colors.grey, height: 1.35),
            ),
            const Divider(height: 32),
            Text(es ? 'Registro' : 'Log', style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            if (_registro.isEmpty)
              Text(es ? 'Todavia no se ha usado nada.' : 'Nothing used yet.', style: const TextStyle(fontSize: 12, color: Colors.grey))
            else
              ..._registro.map((l) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(l, style: const TextStyle(fontSize: 12)),
                  )),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Text(text, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
      );

  Widget _actionGrid(List<_ActionBtn> actions) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: actions
          .map((a) => SizedBox(
                width: 165,
                child: ElevatedButton.icon(
                  icon: Icon(a.icon, size: 18),
                  label: Text(a.label, style: const TextStyle(fontSize: 12)),
                  onPressed: a.onTap,
                ),
              ))
          .toList(),
    );
  }

  Widget _seatRow(String label, int value, void Function(int) onChanged) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          IconButton(icon: const Icon(Icons.remove), onPressed: value > 0 ? () => onChanged(value - 1) : null),
          Text('$value'),
          IconButton(icon: const Icon(Icons.add), onPressed: value < 3 ? () => onChanged(value + 1) : null),
        ],
      ),
    );
  }
}

class _ActionBtn {
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  _ActionBtn(this.label, this.icon, this.onTap);
}


/// Tarjeta con la foto oficial del coche (carpicture/key). Se oculta sola
/// si la consulta falla, si no hay URL o si estamos en modo demo: el
/// dashboard nunca se rompe por una imagen decorativa.
class _CarImageCard extends StatefulWidget {
  final LeapmotorApiClient client;
  final Vehicle vehicle;
  final double? soc;
  const _CarImageCard({required this.client, required this.vehicle, this.soc});

  @override
  State<_CarImageCard> createState() => _CarImageCardState();
}

class _CarImageCardState extends State<_CarImageCard> {
  String? _url;
  bool _fallo = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (widget.client.modoDemo) {
      if (mounted) setState(() => _fallo = true);
      return;
    }
    try {
      final url = await widget.client.getCarPictureUrl(widget.vehicle.vin);
      if (!mounted) return;
      setState(() {
        _url = url;
        _fallo = url == null;
      });
    } catch (_) {
      if (mounted) setState(() => _fallo = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_fallo) return const SizedBox.shrink();
    final url = _url;
    if (url == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: SizedBox(
          height: 170,
          width: double.infinity,
          child: Stack(alignment: Alignment.center, children: [
            if (widget.soc != null)
              Positioned.fill(
                  child: CustomPaint(painter: _SocArcPainter(widget.soc!))),
            Image.network(
          url,
          height: 170,
          fit: BoxFit.contain,
          loadingBuilder: (context, child, progress) => progress == null
              ? child
              : const SizedBox(
                  height: 170,
                  child: Center(child: CircularProgressIndicator()),
                ),
          errorBuilder: (context, error, stack) => const SizedBox.shrink(),
            ),
          ]),
        ),
      ),
    );
  }
}

// v257: arco de carga + aura suave detras del coche (coloreado por SoC).
class _SocArcPainter extends CustomPainter {
  final double soc;
  _SocArcPainter(this.soc);
  @override
  void paint(Canvas canvas, Size size) {
    // v258: anillo MAS GRANDE que la silueta del coche para que asome por
    // encima y a los lados (halo), centrado en la base de la imagen.
    final c = Offset(size.width / 2, size.height * 0.98);
    final r = size.width * 0.44;
    canvas.drawCircle(
        c,
        r * 1.08,
        Paint()
          ..shader = RadialGradient(colors: [
            const Color(0xFF8B7CF6).withOpacity(0.20),
            const Color(0xFF8B7CF6).withOpacity(0.0)
          ]).createShader(Rect.fromCircle(center: c, radius: r * 1.2)));
    final rect = Rect.fromCircle(center: c, radius: r);
    canvas.drawArc(
        rect,
        3.1416,
        3.1416,
        false,
        Paint()
          ..color = const Color(0xFF24242E)
          ..strokeWidth = 7
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round);
    final color = soc >= 50
        ? const Color(0xFF4CC38A)
        : (soc >= 20 ? const Color(0xFFE5A04C) : const Color(0xFFE5484D));
    canvas.drawArc(
        rect,
        3.1416,
        3.1416 * (soc / 100).clamp(0.0, 1.0),
        false,
        Paint()
          ..color = color
          ..strokeWidth = 7
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round);
  }
  @override
  bool shouldRepaint(covariant _SocArcPainter old) => old.soc != soc;
}
