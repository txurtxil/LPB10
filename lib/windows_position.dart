/// Ventanillas (#44/#36): el B10 solo actua en paradas discretas
/// cmdId 230 escala 0-10 -> 0/20/50/100% (valores 0/2/5/10), las 4 a la vez.
/// Otros valores la nube los acepta y el coche los ignora: no ofrecerlos.
const List<int> kWindowStopsPercent = [0, 20, 50, 100];

/// Valor cmdId 230 para una parada, o null si no es parada valida.
int? windowStopValue(int percent) => switch (percent) {
      0 => 0,
      20 => 2,
      50 => 5,
      100 => 10,
      _ => null,
    };

/// Alguna ventanilla abierta segun flags 1693-1696.
/// Mate (B10): 2 = abierta, 0 = cerrada. LPB10 leia solo 1 = abierta;
/// aceptar 1 y 2 para no mostrar cerradas unas abiertas (Z253).
/// Si no hay flags, respaldo por porcentaje >0 (no fiable en B10, solo signo).
/// null = sin datos.
bool? anyWindowOpen(List<int?> states, List<int?> percents) {
  if (states.any((v) => v == 1 || v == 2)) return true;
  if (states.every((v) => v != null)) return false;
  if (percents.any((v) => v != null && v > 0)) return true;
  if (percents.every((v) => v != null)) return false;
  return null;
}
