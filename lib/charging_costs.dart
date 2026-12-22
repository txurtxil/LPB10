// Costes de carga (clon de LeapMotor Mate): detecta las sesiones de carga
// del historico local (trips.jsonl), las clasifica en AC / DC / HPC por la
// potencia pico y les aplica las tarifas del usuario para dar el coste por
// sesion y los totales del mes.
//
// La energia es la misma integral de tension x corriente que usa la salud
// de la bateria: es la que ENTRA al paquete. La energia de red (la que
// factura el cargador) es algo mayor por las perdidas de conversion; se
// indica en la pantalla.
//
// Modulo puro (testable, sin IO): las tarifas se guardan fuera.

import 'battery_health.dart' show MuestraBat, kMinAmperiosCarga;
import 'charge_cost.dart' show ChargeCost;

/// Eficiencia de carga AC observada (energia al paquete / energia de red),
/// MEDIANA de las sesiones anotadas con kWh de red (y no gratuitas). Necesita
/// al menos 3 cargas; null si no hay datos suficientes. v254: corrige la
/// estimacion de coste por las perdidas del cargador.
({double efic, int n})? eficienciaCargadorObservada(
    List<SesionCarga> sesiones, Map<int, ChargeCost> costes) {
  final ratios = <double>[];
  for (final ses in sesiones) {
    if (ses.tipo != TipoCarga.ac || ses.energiaKwh <= 0) continue;
    final cc = costes[ses.iniMs];
    if (cc == null || cc.gratuita) continue;
    final red = cc.kwhCargador;
    if (red == null || red <= 0) continue;
    ratios.add(ses.energiaKwh / red);
  }
  if (ratios.length < 3) return null;
  ratios.sort();
  final mediana = ratios[ratios.length ~/ 2];
  return (efic: mediana.clamp(0.60, 0.99), n: ratios.length);
}

/// Tipo de carga por potencia pico (mismos cortes que Mate).
enum TipoCarga { ac, dc, hpc }

/// Potencia pico maxima para considerar una sesion AC (kW).
const double kKwAcMax = 11.0;

/// Potencia pico a partir de la cual una sesion DC rapida cuenta como HPC.
const double kKwHpcMin = 100.0;

/// Energia minima de una sesion para no ser ruido (kWh).
const double kMinKwhSesion = 0.3;

/// Una sesion de carga detectada en el historico.
class SesionCarga {
  final int iniMs;
  final int finMs;
  final double socIni;
  final double socFin;

  /// Energia integrada V x A durante la sesion (kWh, al paquete).
  final double energiaKwh;

  /// Potencia pico de la sesion (kW).
  final double potMaxKw;
  final TipoCarga tipo;

  const SesionCarga({
    required this.iniMs,
    required this.finMs,
    required this.socIni,
    required this.socFin,
    required this.energiaKwh,
    required this.potMaxKw,
    required this.tipo,
  });
}

/// Tarifas del usuario en EUR/kWh; null = sin configurar (no hay coste).
class Tarifas {
  final double? ac;
  final double? dc;
  final double? hpc;
  const Tarifas({this.ac, this.dc, this.hpc});

  double? para(TipoCarga t) =>
      t == TipoCarga.ac ? ac : (t == TipoCarga.dc ? dc : hpc);
}

TipoCarga clasificar(double potMaxKw) => potMaxKw <= kKwAcMax
    ? TipoCarga.ac
    : (potMaxKw < kKwHpcMin ? TipoCarga.dc : TipoCarga.hpc);

/// Coste de una sesion con las tarifas dadas, o null si la tarifa de su
/// tipo no esta configurada. [eficienciaAc] (0-1, energia al paquete /
/// energia de red) corrige las cargas AC por las perdidas del cargador,
/// estimadas de las cargas anotadas con kWh de red (v254).
double? costeSesion(SesionCarga s, Tarifas t, {double? eficienciaAc}) {
  final tarifa = t.para(s.tipo);
  if (tarifa == null) return null;
  var eur = s.energiaKwh * tarifa;
  if (s.tipo == TipoCarga.ac && eficienciaAc != null && eficienciaAc > 0) {
    eur /= eficienciaAc;
  }
  return eur;
}

/// Detecta sesiones de carga: tramos consecutivos con corriente por encima
/// del minimo (>= 2 A, como Mate) y el coche parado (km constante). Una
/// muestra sin corriente, por debajo del minimo, o un cambio de km, cierra
/// la sesion. Se descartan las de energia infima (ruido).
List<SesionCarga> detectarSesiones(List<MuestraBat> m) {
  if (m.length < 2) return const [];
  final orden = List<MuestraBat>.from(m)..sort((a, b) => a.ts.compareTo(b.ts));
  final out = <SesionCarga>[];

  List<MuestraBat> sesion = [];

  bool cargando(MuestraBat s) => s.a != null && s.a!.abs() >= kMinAmperiosCarga;

  void cerrar() {
    if (sesion.length >= 2) {
      var energia = 0.0;
      var potMax = 0.0;
      final pots = <double>[];
      for (var i = 1; i < sesion.length; i++) {
        final p = sesion[i - 1], c = sesion[i];
        if (p.v != null && p.a != null && c.v != null && c.a != null) {
          final potP = (p.v! * p.a!).abs();
          final potC = (c.v! * c.a!).abs();
          energia += (potP + potC) / 2.0 / 1000.0 * ((c.ts - p.ts) / 3600000.0);
          if (potP / 1000.0 > potMax) potMax = potP / 1000.0;
          if (potC / 1000.0 > potMax) potMax = potC / 1000.0;
          pots.add(potP / 1000.0);
          pots.add(potC / 1000.0);
        }
      }
      // v3.60.212: se muestran TODAS las sesiones con energia apreciable.
      // El filtro de "SoC debe subir" de la v211 oculto cargas REALES: en
      // los datos de los testers el SoC registrado durante la carga sale
      // PLANO ("76>76" con 10,8 kWh), imposible en una carga real, lo que
      // apunta a un segundo bug en la grabacion de muestras pendiente de
      // diagnosticar con datos reales. Mientras tanto: lista completa y
      // clasificacion robusta (percentil 90). Las sesiones con SoC
      // decreciente (gestion termica del coche parado) pueden seguir
      // saliendo: limitacion conocida hasta el diagnostico.
      if (energia >= kMinKwhSesion) {
        // Clasificacion por percentil 90 de la potencia, no por el pico:
        // un pico aislado (arranque de la bomba, regeneracion) no debe
        // cambiar AC por DC. Las cargas reales sostienen su potencia.
        pots.sort();
        final potP90 = pots.isEmpty
            ? potMax
            : pots[((pots.length - 1) * 0.9).round().clamp(0, pots.length - 1)];
        out.add(SesionCarga(
          iniMs: sesion.first.ts,
          finMs: sesion.last.ts,
          socIni: sesion.first.soc,
          socFin: sesion.last.soc,
          energiaKwh: energia,
          potMaxKw: potMax,
          tipo: clasificar(potP90),
        ));
      }
    }
    sesion = [];
  }

  MuestraBat? prev;
  for (final cur in orden) {
    if (prev != null && cur.ts <= prev.ts) continue;
    if (cargando(cur) &&
        (prev == null ||
            sesion.isEmpty ||
            (cargando(prev) && cur.km == prev.km))) {
      sesion.add(cur);
    } else {
      cerrar();
    }
    prev = cur;
  }
  cerrar();
  return out;
}

/// Puntos (timestamp, kW) de la curva de potencia de una sesion, para la
/// grafica de detalle. Solo muestras con v y a presentes.
List<(int, double)> curvaPotencia(List<MuestraBat> m, int iniMs, int finMs) {
  final out = <(int, double)>[];
  for (final s in m) {
    if (s.ts < iniMs || s.ts > finMs) continue;
    if (s.v == null || s.a == null) continue;
    out.add((s.ts, (s.v! * s.a!).abs() / 1000.0));
  }
  out.sort((a, b) => a.$1.compareTo(b.$1));
  return out;
}

/// Eficiencia real de una carga: lo que entro al paquete entre lo que
/// marco el cargador (%). null si no se anoto el dato del cargador.
double? eficienciaReal(double kwhPaquete, double? kwhCargador) =>
    (kwhCargador == null || kwhCargador <= 0)
        ? null
        : kwhPaquete / kwhCargador * 100.0;

/// Totales de un mes: energia por tipo y coste (solo de las sesiones cuya
/// tarifa esta configurada; null si no hubo ninguna con tarifa).
class MesCarga {
  double kwhAc = 0, kwhDc = 0, kwhHpc = 0;
  double? coste;
  int sesiones = 0;
  int gratuitas = 0;
  double kwhGratis = 0;
  double ahorroGratis = 0; // lo que habria costado por tarifa
  double get kwhTotal => kwhAc + kwhDc + kwhHpc;
  double? get precioMedio =>
      (coste == null || kwhTotal <= 0) ? null : coste! / kwhTotal;
}

/// Coste real de una sesion: gratuita 0, manual anotado, o tarifa (#40).
double? costeSesionReal(SesionCarga s, Tarifas t,
    {Map<int, ChargeCost> costes = const {}, double? eficienciaAc}) {
  final cc = costes[s.iniMs];
  if (cc != null) {
    if (cc.gratuita) return 0.0;
    if (cc.eur != null) return cc.eur;
    if (cc.eurKwh != null) {
      return cc.eurKwh! * (cc.kwhCargador ?? s.energiaKwh);
    }
  }
  return costeSesion(s, t, eficienciaAc: eficienciaAc);
}

/// Precio efectivo EUR/kWh de una sesion (0 si gratuita).
double? precioSesion(SesionCarga s, Tarifas t,
    {Map<int, ChargeCost> costes = const {}, double? eficienciaAc}) {
  if (s.energiaKwh <= 0) return null;
  final c = costeSesionReal(s, t, costes: costes, eficienciaAc: eficienciaAc);
  return c == null ? null : c / s.energiaKwh;
}

enum OrdenCarga { fecha, kwh, coste, duracion, precio }

List<SesionCarga> ordenarSesiones(List<SesionCarga> sesiones, OrdenCarga o,
    {Tarifas tarifas = const Tarifas(),
    Map<int, ChargeCost> costes = const {},
    double? eficienciaAc}) {
  final out = List<SesionCarga>.from(sesiones);
  double coste(SesionCarga s) =>
      costeSesionReal(s, tarifas, costes: costes, eficienciaAc: eficienciaAc) ??
      -1;
  double precio(SesionCarga s) =>
      precioSesion(s, tarifas, costes: costes, eficienciaAc: eficienciaAc) ??
      -1;
  out.sort((a, b) {
    switch (o) {
      case OrdenCarga.fecha:
        return b.iniMs.compareTo(a.iniMs);
      case OrdenCarga.kwh:
        return b.energiaKwh.compareTo(a.energiaKwh);
      case OrdenCarga.coste:
        return coste(b).compareTo(coste(a));
      case OrdenCarga.duracion:
        return (b.finMs - b.iniMs).compareTo(a.finMs - a.iniMs);
      case OrdenCarga.precio:
        return precio(b).compareTo(precio(a));
    }
  });
  return out;
}

/// Estadisticas del bloque #41/#42 sobre sesiones ya detectadas.
class EstadisticasCarga {
  final int sesiones;
  final double kwh;
  final double? coste;
  final double? precioMedio;
  final double? precioMin;
  final double? precioMax;
  final double duracionMediaMin;
  final double duracionTotalMin;
  final int gratuitas;
  final double kwhGratis;
  final double ahorroGratis;
  const EstadisticasCarga({
    required this.sesiones,
    required this.kwh,
    required this.coste,
    required this.precioMedio,
    required this.precioMin,
    required this.precioMax,
    required this.duracionMediaMin,
    required this.duracionTotalMin,
    required this.gratuitas,
    required this.kwhGratis,
    required this.ahorroGratis,
  });
}

EstadisticasCarga estadisticasCarga(List<SesionCarga> sesiones, Tarifas t,
    {Map<int, ChargeCost> costes = const {}, double? eficienciaAc}) {
  var kwh = 0.0, dur = 0.0, kwhG = 0.0, ahorro = 0.0;
  double? coste, pMin, pMax;
  var gratis = 0;
  for (final s in sesiones) {
    kwh += s.energiaKwh;
    dur += (s.finMs - s.iniMs) / 60000.0;
    final c = costeSesionReal(s, t, costes: costes, eficienciaAc: eficienciaAc);
    if (c != null) coste = (coste ?? 0) + c;
    final p = precioSesion(s, t, costes: costes, eficienciaAc: eficienciaAc);
    if (p != null) {
      if (pMin == null || p < pMin) pMin = p;
      if (pMax == null || p > pMax) pMax = p;
    }
    if (costes[s.iniMs]?.gratuita == true) {
      gratis++;
      kwhG += s.energiaKwh;
      ahorro += costeSesion(s, t, eficienciaAc: eficienciaAc) ?? 0;
    }
  }
  return EstadisticasCarga(
    sesiones: sesiones.length,
    kwh: kwh,
    coste: coste,
    precioMedio: (coste == null || kwh <= 0) ? null : coste / kwh,
    precioMin: pMin,
    precioMax: pMax,
    duracionMediaMin: sesiones.isEmpty ? 0 : dur / sesiones.length,
    duracionTotalMin: dur,
    gratuitas: gratis,
    kwhGratis: kwhG,
    ahorroGratis: ahorro,
  );
}

/// Velocidad de carga en km de autonomia por hora, al consumo dado.
double? velocidadCargaKmH(SesionCarga s, double kwh100) {
  final h = (s.finMs - s.iniMs) / 3600000.0;
  if (h <= 0 || kwh100 <= 0) return null;
  return s.energiaKwh / h * 100.0 / kwh100;
}

/// Calculadora #42: kWh y km tras cargar X minutos a Y kW.
double kwhTrasTiempo(double kw, double minutos) =>
    (kw <= 0 || minutos <= 0) ? 0 : kw * minutos / 60.0;
double kmTrasTiempo(double kw, double minutos, double kwh100) =>
    kwh100 <= 0 ? 0 : kwhTrasTiempo(kw, minutos) * 100.0 / kwh100;

/// Coste real de un trayecto en EUR (#41).
double? costeTrayectoEur(double km, double? kwh100, double? eurKwh) =>
    (km <= 0 || kwh100 == null || kwh100 <= 0 || eurKwh == null)
        ? null
        : km * kwh100 / 100.0 * eurKwh;

/// Agrupa las sesiones por mes ('2026-09' -> totales).
Map<String, MesCarga> agregarPorMes(List<SesionCarga> sesiones, Tarifas t,
    {double? eficienciaAc, Map<int, ChargeCost> costes = const {}}) {
  final out = <String, MesCarga>{};
  for (final s in sesiones) {
    final d = DateTime.fromMillisecondsSinceEpoch(s.finMs);
    final clave = '${d.year}-${d.month.toString().padLeft(2, '0')}';
    final mes = out.putIfAbsent(clave, () => MesCarga());
    mes.sesiones++;
    if (s.tipo == TipoCarga.ac) {
      mes.kwhAc += s.energiaKwh;
    } else if (s.tipo == TipoCarga.dc) {
      mes.kwhDc += s.energiaKwh;
    } else {
      mes.kwhHpc += s.energiaKwh;
    }
    final c = costeSesionReal(s, t, costes: costes, eficienciaAc: eficienciaAc);
    if (c != null) mes.coste = (mes.coste ?? 0) + c;
    if (costes[s.iniMs]?.gratuita == true) {
      mes.gratuitas++;
      mes.kwhGratis += s.energiaKwh;
      mes.ahorroGratis += costeSesion(s, t, eficienciaAc: eficienciaAc) ?? 0;
    }
  }
  return out;
}
