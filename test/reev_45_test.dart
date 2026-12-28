import 'package:flutter_test/flutter_test.dart';
import 'package:lmb10/daily_stats.dart';
import 'package:lmb10/leapmotor_engine.dart';
import 'package:lmb10/vehicle_profile.dart';
import 'package:lmb10/widget_chart.dart';

void main() {
  tearDown(() { gBatteryKwh = 67.1; gMaxRangeKm = 430; });
  test('#45 REEV: umbrales escalan con 18,8 kWh', () {
    gBatteryKwh = 18.8;
    // 20 kWh/100 km = 106,4 %/100 km: antes >70 y se descartaba todo.
    expect(kSegMaxPct, greaterThan(106.4));
    expect(kMinAvgPct, lessThan(106.4));
    final dias = DailyStats.accumulate([
      [1767000000000, 10000, 90.0],
      [1767003600000, 10050, 36.8], // 50 km, -53,2% = 20 kWh/100
    ]);
    expect(dias.values.single.km, 50);
    expect(dias.values.single.soc, closeTo(53.2, 0.001));
  });
  test('#45 autonomia 0 cae a combinada 3261', () {
    final s = VehicleStatus.fromRaw({'signal': {'2188': 0, '3261': 612, '3260': 54}});
    expect(s.liveRemainingRange, 612);
    final s2 = VehicleStatus.fromRaw({'signal': {'2188': 0, '3260': 54}});
    expect(s2.liveRemainingRange, 54);
  });
  test('#45 perfil B10 REEV existe', () {
    final p = kVehicleProfiles.firstWhere((p) => p.id == 'b10_reev');
    expect(p.kwh, 18.8); expect(p.rangeKm, 86);
  });
}
