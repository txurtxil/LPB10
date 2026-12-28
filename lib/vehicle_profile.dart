import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'widget_chart.dart' show gBatteryKwh, gMaxRangeKm;

/// Perfil de vehiculo: capacidad de bateria y autonomia de catalogo.
///
/// Hasta la v3.60.26 estas dos cifras estaban cableadas al B10 (67,1 kWh y
/// 430 km) y de ellas salian TODOS los kWh y euros de la app. En cualquier
/// otro modelo los porcentajes y kilometros eran correctos pero las cifras de
/// energia no.
///
/// Ojo con dos trampas al elegir perfil:
///   - El B05 tiene DOS baterias con el mismo nombre de modelo (56,2 y 67,1).
///   - El B05 ProMax comparte bateria con el B10 pero no autonomia (482 vs
///     430), asi que capacidad y autonomia son campos independientes.
///
/// REEV (#45): perfil B10 REEV 18,8 kWh / 86 km electricos. Ojo: con el
/// generador en marcha la bateria sube conduciendo y el consumo por caida
/// neta de SoC sale bajo o no fiable; los umbrales ya escalan por capacidad,
/// pero el coste electrico de esos km no es el coste total (falta gasolina).
class VehicleProfile {
  final String id;
  final String label;
  final double kwh;
  final double rangeKm;

  /// Datos de ficha tecnica. El coche NO los reporta: no viajan en el payload,
  /// asi que salen de aqui. Un 0 o una cadena vacia significan "no verificado"
  /// y la interfaz simplemente no muestra ese dato, en vez de inventarlo.
  final String chemistry;
  final int dcKw;
  final int acKw;

  const VehicleProfile(this.id, this.label, this.kwh, this.rangeKm,
      {this.chemistry = '', this.dcKw = 0, this.acKw = 0});
}

const kVehicleProfiles = <VehicleProfile>[
  VehicleProfile('b10_life', 'B10 Life - 56,2 kWh - 361 km', 56.2, 361.0, chemistry: 'LFP', dcKw: 140, acKw: 11),
  VehicleProfile('b10', 'B10  ·  67,1 kWh  ·  430 km', 67.1, 430.0, chemistry: 'LFP', dcKw: 168, acKw: 11),
  VehicleProfile('b10_reev', 'B10 REEV  ·  18,8 kWh  ·  86 km electricos', 18.8, 86.0, chemistry: 'LFP', dcKw: 46, acKw: 7),
  VehicleProfile('b05_pro', 'B05 Pro  ·  56,2 kWh  ·  401 km', 56.2, 401.0, chemistry: 'LFP'),
  VehicleProfile('b05_promax', 'B05 ProMax  ·  67,1 kWh  ·  482 km', 67.1, 482.0, chemistry: 'LFP'),
  VehicleProfile('c10_life', 'C10 Life  -  69,9 kWh  -  420 km', 69.9, 420.0, chemistry: 'LFP'),
  VehicleProfile('c10_promax_rwd', 'C10 ProMax RWD  -  81,9 kWh  -  510 km', 81.9, 510.0, chemistry: 'LFP'),
  VehicleProfile('c10_promax_awd', 'C10 ProMax AWD  -  81,9 kWh  -  437 km', 81.9, 437.0, chemistry: 'LFP'),
  // B03X (A10 global, 2026): dos baterias LFP. Cifras de ficha europea:
  // 39,8 kWh brutos / ~39 utiles -> 292 km WLTP (DC ~100 kW, 2.5C);
  // 53,0 kWh brutos / 52 utiles -> 382 km WLTP (DC 133 kW, 2.5C).
  // AC 11 kW en ambas. El usuario elige segun su version (Pro / Pro Max).
  VehicleProfile('b03x_pro', 'B03X Pro  ·  39 kWh utiles (39,8 brutos)  ·  292 km', 39.0, 292.0, chemistry: 'LFP', dcKw: 100, acKw: 11),
  VehicleProfile('b03x_promax', 'B03X Pro Max  ·  52 kWh utiles (53 brutos)  ·  382 km', 52.0, 382.0, chemistry: 'LFP', dcKw: 133, acKw: 11),
  VehicleProfile('custom', 'Otro  ·  a mano', 67.1, 430.0),
];

const _pStore = FlutterSecureStorage();
const _kProfileId = 'lm_profile_id_v1';
const _kTyreSize = 'lm_tyre_size_v1';
const _kTyreBar = 'lm_tyre_bar_v1';
const _kTyreSizeR = 'lm_tyre_size_r_v1';
const _kTyreBarR = 'lm_tyre_bar_r_v1';
const _kProfileKwh = 'lm_profile_kwh_v1';
const _kProfileRange = 'lm_profile_range_v1';

/// Id del perfil elegido. 'b10' mientras nadie elija otra cosa, que es lo que
/// hacia la app antes y mantiene el comportamiento para los usuarios actuales.
String gProfileId = 'b10';

/// Ficha del perfil activo. Vacio o cero = dato no verificado para ese modelo.
String gChemistry = 'LFP';

/// Neumaticos. Los introduce el usuario: varian con el acabado y la llanta, y
/// la presion recomendada esta en la pegatina de la puerta, no en el payload.
String gTyreSize = '';
double gTyreBar = 0;
String gTyreSizeR = '';
double gTyreBarR = 0;
int gDcKw = 168;
int gAcKw = 11;

void _aplicarFicha(String id) {
  for (final p in kVehicleProfiles) {
    if (p.id == id) {
      gChemistry = p.chemistry;
      gDcKw = p.dcKw;
      gAcKw = p.acKw;
      return;
    }
  }
}

/// Carga el perfil y fija las globales. DEBE llamarse antes de runApp Y
/// tambien en el isolate de segundo plano del WorkManager: si no, el refresco
/// del widget de madrugada usaria los valores por defecto y daria cifras
/// distintas a las de la app en primer plano.
Future<void> loadVehicleProfile() async {
  try {
    final id = await _pStore.read(key: _kProfileId);
    final kwh = double.tryParse(await _pStore.read(key: _kProfileKwh) ?? '');
    final range = double.tryParse(await _pStore.read(key: _kProfileRange) ?? '');
    if (id != null) gProfileId = id;
    _aplicarFicha(gProfileId);
    gTyreSize = await _pStore.read(key: _kTyreSize) ?? '';
    gTyreBar = double.tryParse(await _pStore.read(key: _kTyreBar) ?? '') ?? 0;
    gTyreSizeR = await _pStore.read(key: _kTyreSizeR) ?? '';
    gTyreBarR = double.tryParse(await _pStore.read(key: _kTyreBarR) ?? '') ?? 0;
    if (kwh != null && kwh > 5 && kwh < 250) gBatteryKwh = kwh;
    if (range != null && range > 50 && range < 1200) gMaxRangeKm = range;
  } catch (_) {}
}

/// Resumen corto del perfil activo, para el subtitulo en Ajustes.
String vehicleProfileSummary() =>
    gBatteryKwh.toStringAsFixed(1).replaceAll('.', ',') +
    ' kWh  \u00b7  ' + gMaxRangeKm.round().toString() + ' km';

Future<void> saveTyreInfo(String size, double bar,
    {String sizeR = '', double barR = 0}) async {
  gTyreSize = size;
  gTyreBar = bar;
  gTyreSizeR = sizeR;
  gTyreBarR = barR;
  await _pStore.write(key: _kTyreSize, value: size);
  await _pStore.write(key: _kTyreBar, value: bar.toString());
  await _pStore.write(key: _kTyreSizeR, value: sizeR);
  await _pStore.write(key: _kTyreBarR, value: barR.toString());
}

Future<void> saveVehicleProfile({
  required String id,
  required double kwh,
  required double rangeKm,
}) async {
  gProfileId = id;
  gBatteryKwh = kwh;
  gMaxRangeKm = rangeKm;
  _aplicarFicha(id);
  await _pStore.write(key: _kProfileId, value: id);
  await _pStore.write(key: _kProfileKwh, value: kwh.toString());
  await _pStore.write(key: _kProfileRange, value: rangeKm.toString());
}
