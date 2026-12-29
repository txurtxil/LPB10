package com.txurtxil.lpb10

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.constraints.ConstraintManager
import androidx.car.app.model.Action
import androidx.car.app.model.ActionStrip
import androidx.car.app.model.CarIcon
import androidx.car.app.model.Pane
import androidx.car.app.model.PaneTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.core.graphics.drawable.IconCompat
import es.antonborri.home_widget.HomeWidgetPlugin

/**
 * Grafico de consumo por dia, como bitmap.
 *
 * Se cuelga EN LUGAR de ConsumoScreen desde el menu principal, y desde aqui se
 * llega al detalle en texto. Motivo: ConsumoScreen ya reventaba al pasar de 11
 * a 12 filas, y CarMainScreen va por 7. Meter filas en cualquiera de las dos
 * arriesga tumbar algo que ya funciona.
 *
 * El lienzo es CUADRADO aunque un grafico de barras pida apaisado: la ranura de
 * imagen del Pane recorta los laterales. Comprobado en el B10 el 30/07, con un
 * arco de 320x320 que se vio entero y una pila de 240x120 que salio cortada.
 */
class ConsumoChartScreen(carContext: CarContext) : Screen(carContext) {

    // 0 dias, 1 semanas, 2 meses. La pantalla se redibuja con invalidate().
    private var modo = 0

    init { refreshOnResume() }


    override fun onGetTemplate(): Template {
        val p = HomeWidgetPlugin.getData(carContext)
        val es = (p.getString("lang", "es") ?: "es").startsWith("es")
        // Series completas desde el archivo permanente. cycle_days solo tiene
        // el ciclo actual y por eso no se veia mas alla de la semana en curso.
        val serie = when (modo) {
            1 -> p.getString("hist_semanas", "") ?: ""
            2 -> p.getString("hist_meses", "") ?: ""
            else -> p.getString("hist_dias", "") ?: ""
        }
        val daysRaw = if (serie.isNotEmpty()) serie else (p.getString("cycle_days", "") ?: "")
        val unidad = when (modo) {
            1 -> if (es) "semana" else "week"
            2 -> if (es) "mes" else "month"
            else -> if (es) "dia" else "day"
        }
        val avg7 = (p.getString("avg7_kwh100", "") ?: "").replace(",", ".").toFloatOrNull()

        // Formato por dia: dd/MM:kwh100:euros:km
        val dias = daysRaw.split(",")
            .filter { it.contains(":") }
            .mapNotNull { d ->
                val c = d.split(":")
                val v = c.getOrNull(1)?.replace(",", ".")?.toFloatOrNull()
                if (v == null || v <= 0f) null else Pair(c[0], v)
            }
            .takeLast(if (modo == 0) 10 else 12)

        val pane = Pane.Builder()

        if (dias.isEmpty()) {
            pane.addRow(
                Row.Builder()
                    .setTitle(if (es) "Sin datos todavia" else "No data yet")
                    .addText(if (es) "Hacen falta dias con kilometros registrados."
                             else "Needs days with recorded kilometres.")
                    .build()
            )
        } else {
            // Media de LA SERIE que se esta mostrando, no la fija de 7 dias.
            val mediaSerie: Float? = if (modo == 0) avg7
                else dias.map { it.second }.average().toFloat()
            try {
                pane.setImage(
                    CarIcon.Builder(
                        IconCompat.createWithBitmap(dibuja(dias, mediaSerie, es))).build()
                )
                CarLog.log(carContext, "GRAF", "bitmap ok, dias=" + dias.size)
            } catch (e: Exception) {
                CarLog.log(carContext, "GRAF", "bitmap fallo: " + e)
            }

            // "km|kWh|euros" -> "265 km  ·  41,1 kWh  ·  5,34 EUR"
            fun fmtTot(raw: String): String {
                val c = raw.split("|")
                if (c.size < 2) return ""
                var t = c[0] + " km  \u00B7  " + c[1].replace('.', ',') + " kWh"
                if (c.size > 2 && c[2].isNotEmpty())
                    t += "  \u00B7  " + c[2].replace('.', ',') + " \u20AC"
                return t
            }

            val tot7 = fmtTot(p.getString("tot_7d", "") ?: "")
            pane.addRow(
                Row.Builder()
                    .setTitle(if (es) "Ultimos 7 dias" else "Last 7 days")
                    .addText((if (avg7 != null) fmt(avg7) + " kWh/100 km" else "--") +
                        (if (tot7.isEmpty()) "" else "\n" + tot7) +
                        "\n" + carAgeText(p))
                    .build()
            )

            val totMes = fmtTot(p.getString("tot_mes", "") ?: "")
            if (totMes.isNotEmpty()) {
                pane.addRow(Row.Builder()
                    .setTitle(if (es) "Este mes" else "This month")
                    .addText(totMes).build())
            }

            val totAno = fmtTot(p.getString("tot_ano", "") ?: "")
            if (totAno.isNotEmpty()) {
                pane.addRow(Row.Builder()
                    .setTitle(if (es) "Este año" else "This year")
                    .addText(totAno).build())
            }

            // Dia mas caro. OJO: cycle_days es del CICLO actual, desde la
            // ultima recarga, NO del mes. Se etiqueta asi para no mentir.
            var caroDia = ""
            var caroEur = -1f
            for (d in daysRaw.split(",")) {
                val c = d.split(":")
                val e = c.getOrNull(2)?.replace(",", ".")?.toFloatOrNull() ?: continue
                if (e > caroEur) { caroEur = e; caroDia = c.getOrNull(0) ?: "" }
            }
            if (caroEur > 0f) {
                val tituloCaro = when (modo) {
                    1 -> if (es) "Semana mas cara" else "Priciest week"
                    2 -> if (es) "Mes mas caro" else "Priciest month"
                    else -> if (es) "Dia mas caro" else "Priciest day"
                }
                pane.addRow(Row.Builder()
                    .setTitle(tituloCaro)
                    .addText(caroDia + "  \u00B7  " +
                        String.format("%.2f", caroEur).replace('.', ',') + " \u20AC")
                    .build())
            }
        }

        pane.addAction(
            Action.Builder()
                .setTitle(if (es) "Ver detalle" else "See detail")
                .setOnClickListener { screenManager.push(ConsumoScreen(carContext)) }
                .build()
        )

        // Con el coche en marcha el host rechaza la plantilla por el ActionStrip
        // y muestra "no usar mientras conduce". Se consulta cuantas filas
        // permite ahora mismo: si el limite baja respecto al de parado, es que
        // estamos conduciendo y se omite el selector.
        var enMarcha = false
        try {
            val cm = carContext.getCarService(ConstraintManager::class.java)
            val lim = cm.getContentLimit(ConstraintManager.CONTENT_LIMIT_TYPE_LIST)
            enMarcha = lim <= 4
            CarLog.log(carContext, "GRAF", "limite filas=" + lim)
        } catch (e: Exception) {
            CarLog.log(carContext, "GRAF", "ConstraintManager no disponible: " + e)
        }

        var tira: ActionStrip? = null
        try {
            if (enMarcha) throw Exception("en marcha, sin selector")
            val etiqueta = when (modo) {
                1 -> if (es) "Ver meses" else "Show months"
                2 -> if (es) "Ver dias" else "Show days"
                else -> if (es) "Ver semanas" else "Show weeks"
            }
            tira = ActionStrip.Builder()
                .addAction(
                    Action.Builder()
                        .setTitle(etiqueta)
                        .setOnClickListener {
                            modo = (modo + 1) % 3
                            android.os.Handler(android.os.Looper.getMainLooper())
                                .post { invalidate() }
                        }
                        .build()
                )
                .build()
        } catch (e: Exception) {
            CarLog.log(carContext, "GRAF", "ActionStrip rechazado: " + e)
        }

        val b = PaneTemplate.Builder(pane.build())
        if (tira != null) b.setActionStrip(tira)
        return b
            .setTitle(if (es) "Consumo por " + unidad else "Consumption per " + unidad)
            .setHeaderAction(Action.BACK)
            .build()
    }

    private fun fmt(v: Float): String {
        val s = String.format("%.1f", v)
        return s.replace('.', ',')
    }

    private fun dibuja(dias: List<Pair<String, Float>>, avg: Float?, es: Boolean): Bitmap {
        val n = 480
        val bmp = Bitmap.createBitmap(n, n, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        val p = Paint(Paint.ANTI_ALIAS_FLAG)

        val izq = 22f
        val der = n - 22f
        val arriba = 74f
        val abajo = n - 58f
        val alto = abajo - arriba

        val maxDato = dias.maxOf { it.second }
        val techo = (if (avg != null) maxOf(maxDato, avg) else maxDato) * 1.18f

        // La media va en la LEYENDA, no rotulada sobre su linea. En el coche,
        // el 30/07, las barras que valian casi lo mismo que la media pintaban
        // su etiqueta justo encima del rotulo y se solapaban los tres numeros.
        p.color = Color.WHITE
        p.textAlign = Paint.Align.LEFT
        p.textSize = 28f
        p.isFakeBoldText = true
        c.drawText("kWh/100 km", izq, 34f, p)
        p.isFakeBoldText = false
        if (avg != null && avg > 0f) {
            p.color = Color.parseColor("#CCFFFFFF")
            p.textSize = 24f
            c.drawText((if (es) "media " else "avg ") + fmt(avg), izq, 62f, p)
        }

        p.color = Color.parseColor("#44FFFFFF")
        p.strokeWidth = 2f
        c.drawLine(izq, abajo, der, abajo, p)

        val ancho = (der - izq) / dias.size
        val barra = ancho * 0.58f

        for (i in dias.indices) {
            val (etiqueta, valor) = dias[i]
            val cx = izq + ancho * i + ancho / 2f
            val h = (valor / techo) * alto
            val color = if (avg != null && valor > avg)
                Color.parseColor("#E9A23B") else Color.parseColor("#2A9D8F")

            p.style = Paint.Style.FILL
            p.color = color
            c.drawRoundRect(
                RectF(cx - barra / 2f, abajo - h, cx + barra / 2f, abajo), 7f, 7f, p)

            p.color = Color.WHITE
            p.textAlign = Paint.Align.CENTER
            p.textSize = 23f
            c.drawText(fmt(valor), cx, abajo - h - 10f, p)

            // Solo el dia del mes: "24/07" siete veces no cabe a este tamano y
            // las fechas acababan tocandose.
            p.color = Color.parseColor("#AAFFFFFF")
            p.textSize = 24f
            c.drawText(etiqueta.substringBefore("/"), cx, abajo + 30f, p)
        }

        // Linea de media sin rotulo, encima de las barras.
        if (avg != null && avg > 0f) {
            val y = abajo - (avg / techo) * alto
            p.style = Paint.Style.STROKE
            p.strokeWidth = 3f
            p.color = Color.parseColor("#DDFFFFFF")
            var x = izq
            while (x < der) {
                c.drawLine(x, y, minOf(x + 12f, der), y, p)
                x += 22f
            }
            p.style = Paint.Style.FILL
        }
        return bmp
    }
}