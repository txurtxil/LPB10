// Beta.72: #40/#26 carga gratuita, #41 estadisticas, #42 orden/calculadora.
import 'package:flutter_test/flutter_test.dart';
import 'package:lmb10/charge_cost.dart';
import 'package:lmb10/charging_costs.dart';

SesionCarga ses(int ini, double kwh, int min, TipoCarga t) => SesionCarga(
    iniMs: ini,
    finMs: ini + min * 60000,
    socIni: 20,
    socFin: 80,
    energiaKwh: kwh,
    potMaxKw: t == TipoCarga.ac ? 7 : 50,
    tipo: t);

void main() {
  const tarifas = Tarifas(ac: 0.10, dc: 0.40);
  final a = ses(1000, 10, 120, TipoCarga.ac);
  final b = ses(2000, 20, 30, TipoCarga.dc);
  final costes = {
    1000: const ChargeCost(ts: 1000, eur: 0, gratuita: true),
  };

  test('#40 gratuita: coste 0 exacto y no vacia', () {
    var est = true;
    expect(
        costeCarga(
            kwhBateria: 10,
            manual: costes[1000],
            precioCasa: 0.10,
            marca: (e) => est = e),
        0.0);
    expect(est, isFalse);
    expect(costes[1000]!.vacio, isFalse);
    expect(costeSesionReal(a, tarifas, costes: costes), 0.0);
    expect(precioSesion(a, tarifas, costes: costes), 0.0);
  });

  test('#41 estadisticas: medio/min/max/duracion/ahorro gratis', () {
    final st = estadisticasCarga([a, b], tarifas, costes: costes);
    expect(st.sesiones, 2);
    expect(st.kwh, 30);
    expect(st.coste, closeTo(8.0, 1e-9)); // 0 + 20*0.40
    expect(st.precioMedio, closeTo(8 / 30, 1e-9));
    expect(st.precioMin, 0.0);
    expect(st.precioMax, closeTo(0.40, 1e-9));
    expect(st.duracionMediaMin, 75);
    expect(st.gratuitas, 1);
    expect(st.ahorroGratis, closeTo(1.0, 1e-9));
  });

  test('#41 mes: precio medio y gratuita en agregado', () {
    final ini = DateTime(2026, 12, 1).millisecondsSinceEpoch;
    final s1 = ses(ini, 10, 60, TipoCarga.ac);
    final meses = agregarPorMes([s1], tarifas,
        costes: {ini: ChargeCost(ts: ini, eur: 0, gratuita: true)});
    expect(meses['2026-12']!.coste, 0.0);
    expect(meses['2026-12']!.precioMedio, 0.0);
    expect(meses['2026-12']!.gratuitas, 1);
  });

  test('#42 orden por coste/kwh/duracion/precio', () {
    expect(
        ordenarSesiones([a, b], OrdenCarga.coste,
                tarifas: tarifas, costes: costes)
            .first
            .iniMs,
        2000);
    expect(ordenarSesiones([a, b], OrdenCarga.duracion).first.iniMs, 1000);
    expect(ordenarSesiones([b, a], OrdenCarga.fecha).first.iniMs, 2000);
  });

  test('#42 calculadora y velocidad km/h y coste trayecto', () {
    expect(kwhTrasTiempo(7, 60), 7);
    expect(kmTrasTiempo(7, 60, 14), closeTo(50, 1e-9));
    expect(velocidadCargaKmH(a, 20), closeTo(25, 1e-9)); // 5kW, 20kWh/100
    expect(costeTrayectoEur(100, 20, 0.10), closeTo(2.0, 1e-9));
    expect(costeTrayectoEur(100, null, 0.10), isNull);
  });
}
