// Coste de la energia consumida.
//
// Que mide: los kWh que el coche ha GASTADO conduciendo, sacados del agregado
// diario (daily_stats.dart), multiplicados por el precio que el usuario haya
// configurado.
//
// Que NO mide, y es importante: no son los kWh que marca el contador de casa.
// Nosotros partimos del SoC, o sea de la energia que entra en la bateria; entre
// el enchufe y la bateria se pierde un 10-15% en el proceso de carga. Se decidio
// (27/07/2026) no aplicar factor de correccion, asi que la cifra sale por debajo
// de lo que factura la comercializadora. La interfaz lo advierte.

import 'dart:convert';

import 'package:flutter/material.dart';

import 'charge_cost.dart';
import 'daily_stats.dart';
import 'day_history_screen.dart';
import 'price_screen.dart';
import 'pvpc.dart';
import 'maintenance.dart';
import 'widget_chart.dart' show gBatteryKwh;
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

// Fix #33 (beta.17): los precios no son secretos. flutter_secure_storage
// puede colgar PERMANENTE en dispositivos con Keystore roto (la lectura del
// precio se hace en el arranque -> app "colgada" siempre). Se migra a
// SharedPreferences; no se lee el valor viejo del secure storage precisamente
// porque esa lectura es la que puede bloquear (el usuario reintroduce precios).
class _PriceStorage {
  Future<String?> read({required String key}) async =>
      (await SharedPreferences.getInstance()).getString(key);
  Future<void> write({required String key, String? value}) async {
    final p = await SharedPreferences.getInstance();
    if (value == null) {
      await p.remove(key);
    } else {
      await p.setString(key, value);
    }
  }

  Future<void> delete({required String key}) async =>
      (await SharedPreferences.getInstance()).remove(key);
}

final _priceStorage = _PriceStorage();
const kEnergyPriceKey = 'lm_energy_price_v1';

/// Se guarda como estructura y no como numero suelto, para poder anadir tramos
/// horarios (valle/llano/punta) sin migrar lo ya guardado:
///   {"mode":"single","eur_kwh":0.1234}
///   {"mode":"pvpc","eur_kwh":0.1234}
///   {"mode":"bands","eur_kwh":0.1048,"p1":0.20,"p2":0.15,"p3":0.08}
/// En modo bands, eur_kwh lleva la media semanal ponderada (5 laborables con
/// 8 h de cada tramo + fin de semana todo valle), para que los consumidores
/// que solo conocen un precio plano sigan dando una cifra razonable.
class EnergyPrice {
  final String mode;
  final double eurKwh;
  final double? p1; // EUR/kWh punta
  final double? p2; // EUR/kWh llano
  final double? p3; // EUR/kWh valle

  const EnergyPrice(
      {this.mode = 'single', required this.eurKwh, this.p1, this.p2, this.p3});

  static EnergyPrice? _fromJson(String raw) {
    try {
      final m = Map<String, dynamic>.from(json.decode(raw) as Map);
      final v = m['eur_kwh'];
      if (v is! num || v <= 0) return null;
      double? d(dynamic x) => x is num && x > 0 ? x.toDouble() : null;
      return EnergyPrice(
        mode: (m['mode'] as String?) ?? 'single',
        eurKwh: v.toDouble(),
        p1: d(m['p1']),
        p2: d(m['p2']),
        p3: d(m['p3']),
      );
    } catch (_) {
      return null;
    }
  }

  // Migracion #33 (beta.18): si SharedPreferences esta vacio, intentar
  // recuperar el precio del viejo secure storage CON CARRERA DE 3 SEGUNDOS.
  // Si el Keystore del dispositivo esta roto, esa lectura se cuelga para
  // siempre; preferimos perder el precio antiguo antes que colgar el arranque.
  static Future<String?> _readLegacyWithTimeout() async {
    final done = Completer<String?>();
    // ignore: unawaited
    _legacyRead().then((v) {
      if (!done.isCompleted) done.complete(v);
    }).catchError((_) {
      if (!done.isCompleted) done.complete(null);
    });
    Timer(const Duration(seconds: 3), () {
      if (!done.isCompleted) done.complete(null);
    });
    return done.future;
  }

  static Future<String?> _legacyRead() async {
    const storage = FlutterSecureStorage();
    return storage.read(key: kEnergyPriceKey);
  }

  static Future<EnergyPrice?> load() async {
    try {
      final raw = await _priceStorage.read(key: kEnergyPriceKey);
      if (raw != null && raw.isNotEmpty) return _fromJson(raw);
      final legacy = await _readLegacyWithTimeout();
      if (legacy != null && legacy.isNotEmpty) {
        final parsed = _fromJson(legacy);
        if (parsed != null) {
          await _priceStorage.write(key: kEnergyPriceKey, value: legacy);
        }
        return parsed;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// true si el usuario tiene tarifa regulada con precio horario.
  bool get esPvpc => mode == 'pvpc';

  /// true si el usuario tiene tarifa por tramos (2.0TD: punta/llano/valle)
  /// con los tres precios rellenos.
  bool get esBandas =>
      mode == 'bands' && p1 != null && p2 != null && p3 != null;

  static Future<void> save(double eurKwh, {bool pvpc = false}) async {
    await _priceStorage.write(
        key: kEnergyPriceKey,
        value:
            json.encode({'mode': pvpc ? 'pvpc' : 'single', 'eur_kwh': eurKwh}));
  }

  static Future<void> saveBands(double p1, double p2, double p3) async {
    await _priceStorage.write(
        key: kEnergyPriceKey,
        value: json.encode({
          'mode': 'bands',
          'eur_kwh': mediaSemanalBandas(p1, p2, p3),
          'p1': p1,
          'p2': p2,
          'p3': p3,
        }));
  }

  static Future<void> clear() async {
    await _priceStorage.delete(key: kEnergyPriceKey);
  }

  /// Media EUR/kWh de una semana tipo 2.0TD: 5 laborables con 8 h de cada
  /// tramo y 2 dias de fin de semana enteros en valle.
  static double mediaSemanalBandas(double p1, double p2, double p3) =>
      (5 * (8 * p1 + 8 * p2 + 8 * p3) + 48 * p3) / 168.0;

  /// Tramo 2.0TD de una hora local concreta: 1 = punta, 2 = llano, 3 = valle.
  ///
  /// Laborables: punta 10-14 y 18-22; llano 8-10, 14-18 y 22-24; valle 0-8.
  /// Sabados y domingos: valle todo el dia. Los festivos nacionales se
  /// tratan como laborable: es la aproximacion que cabe sin arrastrar un
  /// calendario de festivos.
  static int tramo2_0TD(DateTime t) {
    if (t.weekday == DateTime.saturday || t.weekday == DateTime.sunday) {
      return 3;
    }
    final h = t.hour;
    if ((h >= 10 && h < 14) || (h >= 18 && h < 22)) return 1;
    if (h >= 8) return 2; // 8-10, 14-18 y 22-24
    return 3; // 0-8
  }

  /// Precio medio EUR/kWh de un intervalo con tarifa de 3 tramos. La energia
  /// se reparte por igual entre inicio y fin (misma aproximacion que el
  /// PVPC): el coche no dice cuantos kWh entraron en cada hora. Devuelve
  /// null si el intervalo es invalido.
  static double? precioFranjaBandas(
      double p1, double p2, double p3, DateTime ini, DateTime fin) {
    if (!fin.isAfter(ini)) return null;
    var suma = 0.0;
    var minutos = 0;
    var t = ini;
    while (t.isBefore(fin)) {
      final finHora = DateTime(t.year, t.month, t.day, t.hour)
          .add(const Duration(hours: 1));
      final corte = finHora.isBefore(fin) ? finHora : fin;
      final m = corte.difference(t).inMinutes;
      if (m > 0) {
        final tr = tramo2_0TD(t);
        suma += (tr == 1
                ? p1
                : tr == 2
                    ? p2
                    : p3) *
            m;
        minutos += m;
      }
      t = corte;
    }
    if (minutos == 0) return null;
    return suma / minutos;
  }
}

/// kWh que representa un agregado. DayAgg.soc es la caida de bateria acumulada
/// de los tramos que pasaron el filtro de plausibilidad.
double kwhOf(DayAgg a) => a.soc / 100.0 * gBatteryKwh;

/// Euros por kWh aplicables a cada dia, segun la ULTIMA carga anterior.
///
/// Asi el coste deja de asumir que siempre se carga en casa: si el martes
/// cargaste en un rapido a 0,59, los kilometros del miercoles se cobran a ese
/// precio. Y si la siguiente carga no se toca, vuelve sola al precio de casa.
///
/// El precio se expresa por kWh que ENTRARON EN LA BATERIA. Cuando el usuario
/// anota el total pagado, ese precio ya lleva dentro las perdidas de carga,
/// porque pago la energia que entrego el cargador y no la que llego a la
/// bateria. Es mas exacto que la estimacion con el precio de casa.
Future<Map<String, double>> preciosPorDia() async {
  final out = <String, double>{};
  try {
    final cfg = await EnergyPrice.load();
    final casa = cfg?.eurKwh;
    final esPvpc = cfg?.esPvpc ?? false;
    final esBandas = cfg?.esBandas ?? false;
    final b1 = cfg?.p1, b2 = cfg?.p2, b3 = cfg?.p3;
    final days = await DailyStats.sync();
    if (days.isEmpty) return out;
    final cargas = await ChargeRebuild.fromTrips();
    final costes = await ChargeCostStore.loadAll();

    final tramos = <List<double>>[]; // [endTs, precio]
    for (final c in cargas) {
      final kwh = c.kwh;
      if (kwh <= 0) continue;
      final m = costes[c.startTs];
      double? p;
      if (m != null && m.gratuita) {
        p = 0.0;
      } else if (m != null && m.eur != null) {
        p = m.eur! / kwh;
      } else if (m != null && m.eurKwh != null) {
        p = m.eurKwh! * (m.kwhCargador ?? kwh) / kwh;
      } else if (esPvpc && c.endTs != null) {
        // Tarifa regulada: se pide el precio medio de la franja en la que
        // ocurrio la carga. Es APROXIMADO, se reparte la energia de forma
        // uniforme entre inicio y fin porque el coche no dice cuantos kWh
        // entraron en cada hora.
        //
        // Si REE no responde o no hay datos de ese dia, cae al precio fijo:
        // NUNCA se inventa un precio.
        p = await Pvpc.precioFranja(
                DateTime.fromMillisecondsSinceEpoch(c.startTs),
                DateTime.fromMillisecondsSinceEpoch(c.endTs!)) ??
            casa;
      } else if (esBandas && b1 != null && b2 != null && b3 != null) {
        // Tarifa de 3 tramos: se cobra el precio medio de la franja 2.0TD
        // en la que ocurrio la carga. Misma aproximacion que el PVPC: la
        // energia se reparte de forma uniforme entre inicio y fin.
        p = EnergyPrice.precioFranjaBandas(
                b1,
                b2,
                b3,
                DateTime.fromMillisecondsSinceEpoch(c.startTs),
                DateTime.fromMillisecondsSinceEpoch(c.endTs)) ??
            casa;
      } else {
        p = casa;
      }
      if (p != null) tramos.add([c.endTs.toDouble(), p]);
    }
    tramos.sort((a, b) => a[0].compareTo(b[0]));

    for (final d in days) {
      DateTime dia;
      try {
        dia = DateTime.parse(d.d);
      } catch (_) {
        continue;
      }
      final finDia =
          dia.add(const Duration(days: 1)).millisecondsSinceEpoch.toDouble();
      double? p;
      for (final t in tramos) {
        if (t[0] <= finDia) {
          p = t[1];
        } else {
          break;
        }
      }
      p ??= casa;
      if (p != null) out[d.d] = p;
    }
  } catch (_) {}
  return out;
}

/// Suma km, kWh y euros de un conjunto de dias aplicando el precio de cada uno.
({double km, double kwh, double eur, bool hayEur}) totalizar(
    Iterable<DayAgg> ds, Map<String, double> precios) {
  var km = 0.0, kwh = 0.0, eur = 0.0;
  var hay = false;
  for (final a in ds) {
    final k = kwhOf(a);
    km += a.kmAll;
    kwh += k;
    final p = precios[a.d];
    if (p != null) {
      eur += k * p;
      hay = true;
    }
  }
  return (km: km, kwh: kwh, eur: eur, hayEur: hay);
}

class EnergyCostCard extends StatefulWidget {
  const EnergyCostCard({super.key});

  @override
  State<EnergyCostCard> createState() => _EnergyCostCardState();
}

class _EnergyCostCardState extends State<EnergyCostCard> {
  static const _bg = Color(0xFFD6E9FF);
  static const _fg = Color(0xFF0D3B66);

  EnergyPrice? _price;
  bool _loading = true;
  double _kwhHoy = 0, _kwhAyer = 0, _kwh7 = 0, _kwhMes = 0;
  double _kmHoy = 0, _kmAyer = 0, _km7 = 0, _kmMes = 0;
  double _eurHoy = 0, _eurAyer = 0, _eur7 = 0, _eurMes = 0;
  bool _hayEur = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant EnergyCostCard old) {
    super.didUpdateWidget(old);
    _load();
  }

  Future<void> _load() async {
    final p = await EnergyPrice.load();
    final days = await DailyStats.sync();
    final ahora = DateTime.now();
    final hoyKey = DailyStats.dayKey(ahora);
    final ayerKey = DailyStats.dayKey(ahora.subtract(const Duration(days: 1)));
    final mesKey = DailyStats.monthKey(ahora);

    final precios = await preciosPorDia();
    final last7 = days.length > 7 ? days.sublist(days.length - 7) : days;
    final tHoy = totalizar(days.where((a) => a.d == hoyKey), precios);
    final tAyer = totalizar(days.where((a) => a.d == ayerKey), precios);
    final tMes = totalizar(days.where((a) => a.d.startsWith(mesKey)), precios);
    final t7 = totalizar(last7, precios);

    if (!mounted) return;
    setState(() {
      _price = p;
      _kwhHoy = tHoy.kwh;
      _kmHoy = tHoy.km;
      _eurHoy = tHoy.eur;
      _kwhAyer = tAyer.kwh;
      _kmAyer = tAyer.km;
      _eurAyer = tAyer.eur;
      _kwh7 = t7.kwh;
      _km7 = t7.km;
      _eur7 = t7.eur;
      _kwhMes = tMes.kwh;
      _kmMes = tMes.km;
      _eurMes = tMes.eur;
      _hayEur = tHoy.hayEur || tAyer.hayEur || t7.hayEur || tMes.hayEur;
      _loading = false;
    });
  }

  Widget _fila(String titulo, double kwh, double km, double eurCalc) {
    final eur = _hayEur ? eurCalc : null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child:
                Text(titulo, style: const TextStyle(color: _fg, fontSize: 13)),
          ),
          Expanded(
            flex: 2,
            child: Text('${km.toStringAsFixed(0)} km',
                textAlign: TextAlign.end,
                style: const TextStyle(color: _fg, fontSize: 13)),
          ),
          Expanded(
            flex: 3,
            child: Text('${kwh.toStringAsFixed(1)} kWh',
                textAlign: TextAlign.end,
                style: const TextStyle(color: _fg, fontSize: 13)),
          ),
          Expanded(
            flex: 3,
            child: Text(eur == null ? '--' : '${eur.toStringAsFixed(2)} \u20AC',
                textAlign: TextAlign.end,
                style: const TextStyle(
                    color: _fg, fontSize: 14, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Future<void> _abrirPrecio() async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const PriceScreen()));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final es = Localizations.localeOf(context).languageCode == 'es';
    if (_loading) return const SizedBox.shrink();

    return Card(
      color: _bg,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(es ? 'Coste de la energia' : 'Energy cost',
                      style: const TextStyle(
                          color: _fg,
                          fontSize: 16,
                          fontWeight: FontWeight.bold)),
                ),
                InkWell(
                  onTap: _abrirPrecio,
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(Icons.tune, color: _fg, size: 20),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_price == null)
              InkWell(
                onTap: _abrirPrecio,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    es
                        ? 'Toca el icono de arriba para indicar cuanto pagas por kWh. Sin ese dato solo se muestran los kilovatios.'
                        : 'Tap the icon above to set your price per kWh. Without it only kilowatt-hours are shown.',
                    style: const TextStyle(color: _fg, fontSize: 12),
                  ),
                ),
              ),
            _fila(es ? 'Hoy' : 'Today', _kwhHoy, _kmHoy, _eurHoy),
            _fila(es ? 'Ayer' : 'Yesterday', _kwhAyer, _kmAyer, _eurAyer),
            _fila(es ? 'Ultimos 7 dias' : 'Last 7 days', _kwh7, _km7, _eur7),
            _fila(es ? 'Este mes' : 'This month', _kwhMes, _kmMes, _eurMes),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                icon: const Icon(Icons.calendar_view_month, size: 18),
                label: Text(es ? 'Ver todos los dias' : 'View all days'),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const DayHistoryScreen())),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              es
                  ? 'Energia gastada al conducir, medida en la bateria. Tu factura sera algo mayor: cargar tiene perdidas que aqui no se cuentan.'
                  : 'Energy used while driving, measured at the battery. Your bill will be somewhat higher: charging losses are not included here.',
              style: const TextStyle(
                  color: _fg, fontSize: 10, fontStyle: FontStyle.italic),
            ),
          ],
        ),
      ),
    );
  }
}

/// Lineas de gasto para el widget de inicio y para Android Auto.
///
/// Se calcula aqui y NO en widget_chart.dart a proposito: energy_cost.dart ya
/// importa widget_chart.dart para gBatteryKwh, y hacerlo al reves crearia
/// una dependencia circular.
///
/// Devuelve cadenas vacias si el usuario no ha puesto precio o si aun no hay
/// agregado. En ese caso no se pinta nada: mejor que filas con guiones
/// ocupando sitio en un widget donde el espacio es oro.
Future<({String widget, String car})> buildCostLines(
    {Map<String, double>? precios}) async {
  const vacio = (widget: '', car: '');
  try {
    final days = await DailyStats.sync();
    if (days.isEmpty) return vacio;
    precios ??= await preciosPorDia();
    if (precios.isEmpty) return vacio;

    final ahora = DateTime.now();
    final hoyKey = DailyStats.dayKey(ahora);
    final mesKey = DailyStats.monthKey(ahora);
    final last7 = days.length > 7 ? days.sublist(days.length - 7) : days;

    final tHoy = totalizar(days.where((a) => a.d == hoyKey), precios);
    final tMes = totalizar(days.where((a) => a.d.startsWith(mesKey)), precios);
    final t7 = totalizar(last7, precios);
    // Coma decimal: el resto del widget ya la usa (_d1 en widget_chart.dart).
    String eur(double v) => v.toStringAsFixed(2).replaceAll('.', ',');
    String km(double v) => v.toStringAsFixed(0);

    // Mismo ancho de 19 caracteres que la tabla diaria, para que las columnas
    // de km y euros queden en la misma vertical en todo el widget:
    //   etiqueta(7) km(5) euro(7).
    final w = StringBuffer()
      ..writeln('Totales' + 'km'.padLeft(5) + '\u20AC'.padLeft(7))
      ..writeln(
          'Hoy'.padRight(7) + km(tHoy.km).padLeft(5) + eur(tHoy.eur).padLeft(7))
      ..writeln(
          '7 dias'.padRight(7) + km(t7.km).padLeft(5) + eur(t7.eur).padLeft(7))
      ..write('Mes'.padRight(7) +
          km(tMes.km).padLeft(5) +
          eur(tMes.eur).padLeft(7));

    final c = 'Hoy ' +
        eur(tHoy.eur) +
        ' \u20AC  \u00B7  7 dias ' +
        eur(t7.eur) +
        ' \u20AC  \u00B7  Mes ' +
        eur(tMes.eur) +
        ' \u20AC';

    return (widget: w.toString(), car: c);
  } catch (_) {
    return vacio;
  }
}

/// Totales para la pantalla de Consumo del coche.
///
/// Cada cadena viene como "km|kWh|euros". Los euros van vacios si el usuario
/// no ha configurado precio, y entonces el coche solo pinta km y kWh.
///
/// El ano arranca donde arranque el historico: si la app se instalo en julio,
/// el total anual son los meses que haya, no doce.
/// Series para el grafico del coche: dias, semanas y meses.
///
/// Cada elemento es "etiqueta:kwh100:euros:km". Se agrupa desde el archivo
/// permanente con las mismas claves que usa DailyStats, y los euros se
/// calculan sumando los dias de cada grupo: aplicar totalizar() sobre un
/// agregado ya reducido no encontraria su precio, porque los precios van por
/// dia y la clave de una semana no es la de ningun dia.
Future<({String dias, String semanas, String meses})> buildCarSeries(
    {Map<String, double>? precios}) async {
  const vacio = (dias: '', semanas: '', meses: '');
  try {
    final days = await DailyStats.sync();
    if (days.isEmpty) return vacio;
    final Map<String, double> preciosSeguro = precios ?? await preciosPorDia();

    String serie(String Function(DateTime) clave, int max) {
      final grupos = <String, List<DayAgg>>{};
      for (final a in days) {
        final dt = DateTime.tryParse(a.d);
        if (dt == null) continue;
        (grupos[clave(dt)] ??= []).add(a);
      }
      final claves = grupos.keys.toList()..sort();
      final recorte =
          claves.length > max ? claves.sublist(claves.length - max) : claves;
      final out = <String>[];
      for (final k in recorte) {
        final g = grupos[k]!;
        final t = totalizar(g, preciosSeguro);
        if (t.km <= 0) continue;
        final socTot = g.fold<double>(0, (s, a) => s + a.soc);
        final kmTot = g.fold<double>(0, (s, a) => s + a.km);
        if (kmTot <= 0) continue;
        final kwh100 = socTot / kmTot * gBatteryKwh;
        out.add(k.split('-').last +
            ':' +
            kwh100.toStringAsFixed(1) +
            ':' +
            (t.hayEur ? t.eur.toStringAsFixed(2) : '') +
            ':' +
            t.km.toStringAsFixed(0));
      }
      return out.join(',');
    }

    return (
      dias: serie((t) => t.toIso8601String().substring(0, 10), 14),
      semanas: serie(DailyStats.weekKey, 8),
      meses: serie(DailyStats.monthKey, 12),
    );
  } catch (_) {
    return vacio;
  }
}

Future<({String d7, String mes, String ano})> buildCarTotals(
    {Map<String, double>? precios}) async {
  const vacio = (d7: '', mes: '', ano: '');
  try {
    final days = await DailyStats.sync();
    if (days.isEmpty) return vacio;
    final Map<String, double> preciosSeguro = precios ?? await preciosPorDia();
    final ahora = DateTime.now();
    final mesKey = DailyStats.monthKey(ahora);
    final anoKey = ahora.year.toString() + '-';

    String linea(Iterable<DayAgg> ds) {
      final t = totalizar(ds, preciosSeguro);
      if (t.km <= 0) return '';
      final eur = t.hayEur ? t.eur.toStringAsFixed(2) : '';
      return t.km.toStringAsFixed(0) +
          '|' +
          t.kwh.toStringAsFixed(1) +
          '|' +
          eur;
    }

    final last7 = days.length > 7 ? days.sublist(days.length - 7) : days;
    return (
      d7: linea(last7),
      mes: linea(days.where((a) => a.d.startsWith(mesKey))),
      ano: linea(days.where((a) => a.d.startsWith(anoKey))),
    );
  } catch (_) {
    return vacio;
  }
}

/// Gasto total del vehiculo este año: cargas + lo que se haya anotado de
/// seguro e impuesto de circulacion, siempre que la fecha anotada caiga
/// dentro del año en curso. NO incluye el resto de mantenimiento (frenos,
/// filtros, revision...) porque a esos no se les pide importe.
Future<double> gastoAnual({Map<String, double>? precios}) async {
  try {
    final ahora = DateTime.now();
    final anoInicio = DateTime(ahora.year, 1, 1);
    final anoKey = ahora.year.toString() + '-';

    final days = await DailyStats.sync();
    precios ??= await preciosPorDia();
    final tAno = totalizar(days.where((a) => a.d.startsWith(anoKey)), precios);
    final cargas = tAno.hayEur ? tAno.eur : 0.0;

    final reg = await Mantenimiento.cargar();
    double montoDe(String id) {
      final r = reg[id];
      if (r == null || r.importe == null || r.fechaMs <= 0) return 0.0;
      final f = DateTime.fromMillisecondsSinceEpoch(r.fechaMs);
      return !f.isBefore(anoInicio) ? r.importe! : 0.0;
    }

    return cargas + montoDe('seguro') + montoDe('impuesto_circulacion');
  } catch (_) {
    return 0.0;
  }
}
