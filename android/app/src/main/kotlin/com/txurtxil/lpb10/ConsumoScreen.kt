package com.txurtxil.lpb10

import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.Template

/** Consumo full, paginado a maximo 6 filas (beta.76).
 * Antes esta pantalla podia servir 12 filas (resumen + 7 dias + totales +
 * ayuda + titulo + 7 barras) y el host la rechazaba/truncaba en marcha.
 * Pagina 0: resumen y enlaces. Pagina 1+: barras por dia, 5 + "Mas". */
class ConsumoScreen(carContext: CarContext, private val page: Int = 0) : Screen(carContext) {

    init { refreshOnResume() }

    private fun bar(value: Float, max: Float): String {
        if (max <= 0f) return ""
        val n = (value / max * 10f).toInt().coerceIn(0, 10)
        return "█".repeat(n) + "░".repeat(10 - n)
    }

    // "km|kWh|euros" -> "265 km  ·  41,1 kWh  ·  5,34 EUR"
    private fun fmtTot(raw: String): String {
        val c = raw.split("|")
        if (c.size < 2) return ""
        val base = c[0] + " km  ·  " + c[1].replace('.', ',') + " kWh"
        val eur = if (c.size > 2) c[2] else ""
        return if (eur.isNotEmpty())
            base + "  ·  " + eur.replace('.', ',') + " €"
        else base
    }

    override fun onGetTemplate(): Template {
        val p = carPrefs(carContext)
        val es = p.d("lang").ifEmpty { "es" } == "es"
        val target = p.d("target_kwh100").toFloatOrNull() ?: 15.6f
        val daysRaw = p.d("cycle_days")
        val allDays = daysRaw.split(",").filter { it.contains(":") }
        val daysWithData = allDays.filter { it.split(":").getOrNull(1)?.toFloatOrNull() != null }

        if (page > 0) return diasTemplate(es, daysWithData, target)

        val avg = p.d("cycle_kwh100")
        val estRange = p.d("cycle_est_range")
        val cycleKm = p.d("cycle_km")
        val maxRange = p.d("max_range_km").toIntOrNull() ?: 430
        val targetTxt = String.format("%.1f", target).replace('.', ',')

        val list = ItemList.Builder()

        val summaryText = if (avg.isEmpty() || estRange.isEmpty()) {
            if (es) "Media: -- (datos insuficientes)" else "Average: -- (insufficient data)"
        } else {
            val est = estRange.toIntOrNull() ?: 0
            val diff = est - maxRange
            val rel = if (es) {
                if (diff >= 0) "+$diff km sobre objetivo" else "$diff km bajo objetivo"
            } else {
                if (diff >= 0) "+$diff km over target" else "$diff km under target"
            }
            val kmPart = if (cycleKm.isNotEmpty()) {
                if (es) "$cycleKm km en este ciclo\n" else "$cycleKm km this cycle\n"
            } else ""
            if (es)
                kmPart + avg.replace('.', ',') + " kWh/100 · ~$estRange km reales\n" +
                    "Objetivo $maxRange km ($targetTxt): $rel"
            else
                kmPart + "$avg kWh/100 · ~$estRange km real\nTarget $maxRange km ($targetTxt): $rel"
        }
        list.addItem(carRow(if (es) "Ciclo actual" else "Current cycle", summaryText))

        val avg7 = p.d("avg7_kwh100")
        val tot7 = fmtTot(p.d("tot_7d"))
        if (avg7.isNotEmpty() || tot7.isNotEmpty()) {
            val texto = listOf(
                if (avg7.isNotEmpty()) avg7.replace('.', ',') + " kWh/100" else "",
                tot7
            ).filter { it.isNotEmpty() }.joinToString("\n")
            list.addItem(carRow(if (es) "Ultimos 7 dias" else "Last 7 days", texto))
        }

        val totMes = fmtTot(p.d("tot_mes"))
        val totAno = fmtTot(p.d("tot_ano"))
        if (totMes.isNotEmpty() || totAno.isNotEmpty()) {
            val texto = listOf(
                if (totMes.isNotEmpty()) (if (es) "Mes: " else "Month: ") + totMes else "",
                if (totAno.isNotEmpty()) (if (es) "Ano: " else "Year: ") + totAno else ""
            ).filter { it.isNotEmpty() }.joinToString("\n")
            list.addItem(carRow(if (es) "Totales" else "Totals", texto))
        }

        list.addItem(carRow(if (es) "Grafica" else "Chart",
            if (es) "Por dia, semana o mes" else "Per day, week or month") {
            screenManager.push(ConsumoChartScreen(carContext))
        })
        list.addItem(carRow(if (es) "Por dia" else "Per day",
            if (daysWithData.isEmpty())
                if (es) "Aun sin datos diarios" else "No daily data yet"
            else if (es) "Un dia por barra" else "One day per bar") {
            screenManager.push(ConsumoScreen(carContext, 1))
        })
        list.addItem(carRow(if (es) "Actualizar" else "Refresh", carAgeText(p)) {
            CarRefresh.maybe(this, force = true)
        })

        return ListTemplate.Builder()
            .setSingleList(list.build())
            .setTitle(if (es) "Consumo" else "Consumption")
            .setHeaderAction(Action.BACK)
            .build()
    }

    private fun diasTemplate(es: Boolean, daysWithData: List<String>, target: Float): Template {
        val list = ItemList.Builder()
        if (daysWithData.isEmpty()) {
            list.addItem(carRow(if (es) "Por dia" else "Per day",
                if (es) "Aun no hay datos diarios. Se registraran con el uso."
                else "No daily data yet. It will build up as you drive."))
        } else {
            val vals = daysWithData.mapNotNull { it.split(":").getOrNull(1)?.toFloatOrNull() }
            val maxV = (vals.maxOrNull() ?: 0f).coerceAtLeast(target)
            // 5 dias + "Mas" = 6 filas maximo.
            val pageSize = 5
            val desde = (page - 1) * pageSize
            for (d in daysWithData.drop(desde).take(pageSize)) {
                val campos = d.split(":")
                val label = campos.getOrNull(0) ?: continue
                val kwhStr = campos.getOrNull(1) ?: continue
                val kwh = kwhStr.toFloatOrNull() ?: continue
                val eur = campos.getOrNull(2) ?: ""
                val kmDia = campos.getOrNull(3) ?: ""
                val sb = StringBuilder()
                sb.append(bar(kwh, maxV)).append("  ")
                    .append(kwhStr.replace('.', ',')).append(" kWh/100")
                if (kmDia.isNotEmpty()) sb.append("  ·  ").append(kmDia).append(" km")
                if (eur.isNotEmpty())
                    sb.append("  ·  ").append(eur.replace('.', ',')).append(" €")
                list.addItem(carRow(label, sb.toString()))
            }
            if (desde + pageSize < daysWithData.size) {
                list.addItem(carRow(if (es) "Mas dias" else "More days", "") {
                    screenManager.push(ConsumoScreen(carContext, page + 1))
                })
            }
        }
        return ListTemplate.Builder()
            .setSingleList(list.build())
            .setTitle(if (es) "Consumo por dia" else "Consumption per day")
            .setHeaderAction(Action.BACK)
            .build()
    }
}
