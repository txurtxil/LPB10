/// Datos para Android Auto (beta.76): codificacion pura de lo que Flutter
/// publica en prefs (HomeWidget) y Kotlin lee en las pantallas del coche.
///
/// Solo viajan datos reales ya calculados por la app: rutas reconstruidas
/// (trip_rebuild.dart) y senales del coche con semantica conocida. Nada de
/// senales inventadas: si un dato no consta, viaja vacio y el coche pinta
/// "--", nunca un cero que parezca una lectura.

/// Una ruta lista para la pantalla del coche.
class CarTripLine {
  final int startTs;
  final int endTs;
  final double km;
  final double? kwh100;

  /// Duracion aproximada (hueco largo de muestreo dentro de la ruta).
  final bool aproximada;

  /// Ruta deducida de un salto de odometro: km y consumo exactos, pero la
  /// duracion real no se sabe (solo la ventana), asi que NO hay velocidad
  /// media que mostrar sin enganar.
  final bool reconstruida;
  final double? regenKwh;

  const CarTripLine({
    required this.startTs,
    required this.endTs,
    required this.km,
    this.kwh100,
    this.aproximada = false,
    this.reconstruida = false,
    this.regenKwh,
  });

  int get durMin => ((endTs - startTs) / 60000).round();

  /// Velocidad media km/h, o null si no se puede saber (reconstruida o
  /// duracion nula). Con duracion aproximada la cifra es aproximada y la
  /// pantalla la marca con "~".
  double? get avgKmh {
    if (reconstruida || endTs <= startTs || km <= 0) return null;
    return km / ((endTs - startTs) / 3600000.0);
  }
}

String _two(int n) => n.toString().padLeft(2, '0');

/// Codifica las rutas mas recientes para prefs `car_trips`, una por linea:
/// `dd/MM HH:mm|km|durMin|avgKmh|kwh100|regenKwh|flags`
/// flags: `a` aproximada, `r` reconstruida. Campo vacio = sin dato.
String encodeCarTrips(List<CarTripLine> trips, {int max = 15}) {
  final lines = <String>[];
  for (final t in trips.take(max)) {
    final d = DateTime.fromMillisecondsSinceEpoch(t.startTs);
    final fecha =
        '${_two(d.day)}/${_two(d.month)} ${_two(d.hour)}:${_two(d.minute)}';
    final avg = t.avgKmh;
    lines.add([
      fecha,
      t.km.toStringAsFixed(0),
      t.reconstruida ? '' : t.durMin.toString(),
      avg == null ? '' : avg.toStringAsFixed(0),
      t.kwh100 == null ? '' : t.kwh100!.toStringAsFixed(1),
      (t.regenKwh != null && t.regenKwh! >= 0.05)
          ? t.regenKwh!.toStringAsFixed(1)
          : '',
      '${t.aproximada ? 'a' : ''}${t.reconstruida ? 'r' : ''}',
    ].join('|'));
  }
  return lines.join('\n');
}

/// Ventanillas para prefs `windows`: `estado:porcentaje` por ventanilla
/// (del. izq, del. der, tras. izq, tras. der), vacio = sin lectura.
/// Estado: flags 1693-1696 (1 o 2 = abierta, 0 = cerrada). El porcentaje
/// (644/645/865/866) en el B10 solo vale como signo, no como cifra: viaja
/// por si el flag falta, pero la pantalla no lo pinta como porcentaje real.
String encodeWindows(List<int?> states, List<int?> percents) {
  final parts = <String>[];
  for (var i = 0; i < 4; i++) {
    final s = i < states.length ? states[i] : null;
    final p = i < percents.length ? percents[i] : null;
    parts.add('${s ?? ''}:${p ?? ''}');
  }
  return parts.join(',');
}

/// Tri-estado para prefs: '1' si, '0' no, '' sin dato.
String carTriState(bool? v) => v == null ? '' : (v ? '1' : '0');

/// Numero crudo de una senal a texto de prefs. '' si no consta.
/// Los enteros que llegan como double (22.0) se pintan sin decimal.
String carNumStr(dynamic v) {
  if (v == null) return '';
  if (v is num) {
    if (v == v.roundToDouble()) return v.round().toString();
    return v.toString();
  }
  final s = v.toString().trim();
  return s;
}
