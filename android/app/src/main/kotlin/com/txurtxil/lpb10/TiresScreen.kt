package com.txurtxil.lpb10

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarIcon
import androidx.car.app.model.Pane
import androidx.car.app.model.PaneTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.core.graphics.drawable.IconCompat
import es.antonborri.home_widget.HomeWidgetPlugin

/**
 * Ruedas, con silueta del coche y la presion de cada una en su esquina.
 *
 * La version anterior pintaba una barra de bloques que NO media nada: era
 * binaria, llena si la rueda estaba bien y a medias si estaba en alerta,
 * porque solo llegaba tireAlerts con los nombres de las ruedas afectadas.
 * Ahora viajan tambien tireKpa y tireState desde Dart.
 *
 * Lienzo CUADRADO 960x960 con margen seguro: la ranura de imagen del
 * Pane recorta los laterales. beta.77/78 dibujaba 960x560 (coche a la
 * izquierda, barras a la derecha) y en el coche salia todo cortado:
 * ese era el fallo de ruedas, no las senales (orden DI/DD/TI/TD y
 * kPa/100=bar verificados en leapmotor_engine/main).
 */
class TiresScreen(carContext: CarContext) : Screen(carContext) {
    init { refreshOnResume() }

    override fun onGetTemplate(): Template {
        val p = HomeWidgetPlugin.getData(carContext)
        val es = (p.getString("lang", "es") ?: "es").startsWith("es")

        val kpa = (p.getString("tireKpa", "") ?: "").split("|")
        val estado = (p.getString("tireState", "") ?: "").split("|")
        val alertsRaw = p.getString("tireAlerts", "") ?: ""
        val alerts = alertsRaw.split("|").filter { it.isNotEmpty() }

        val valores = (0..3).map { kpa.getOrNull(it)?.toIntOrNull() }
        val malas = (0..3).map { (estado.getOrNull(it)?.toIntOrNull() ?: 0) != 0 }
        val hayDatos = valores.any { it != null }

        val medida = p.getString("tyre_size", "") ?: ""
        val recom = (p.getString("tyre_bar", "") ?: "").toFloatOrNull() ?: 0f
        val medidaR = p.getString("tyre_size_r", "") ?: ""
        val recomR = (p.getString("tyre_bar_r", "") ?: "").toFloatOrNull() ?: 0f

        val pane = Pane.Builder()

        if (hayDatos) {
            try {
                pane.setImage(
                    CarIcon.Builder(IconCompat.createWithBitmap(dibuja(valores, malas, recom, recomR))).build())
                CarLog.log(carContext, "RUE", "bitmap ok, kpa=" + kpa.joinToString(","))
            } catch (e: Exception) {
                CarLog.log(carContext, "RUE", "bitmap fallo: " + e)
            }
        }

        val resumen = when {
            alerts.isNotEmpty() -> (if (es) "Revisa: " else "Check: ") + alerts.joinToString(", ")
            hayDatos -> if (es) "Las cuatro ruedas correctas" else "All four tyres OK"
            else -> if (es) "Sin lectura de presiones" else "No pressure readings"
        }
        pane.addRow(
            Row.Builder()
                .setTitle(if (es) "Estado" else "Status")
                .addText(resumen + "\n" + carAgeText(p))
                .build()
        )

        if (hayDatos) {
            val leidas = valores.filterNotNull()
            val dif = if (leidas.size >= 2) leidas.max() - leidas.min() else 0
            val sb = StringBuilder()
            sb.append(dif.toString()).append(" kPa  ·  ").append(fmtBar(dif)).append(" bar")
            if (dif >= 20) {
                sb.append("\n").append(if (es)
                    "Una diferencia asi entre ruedas suele indicar una perdida lenta."
                    else "A spread like this usually means a slow leak.")
            }
            pane.addRow(
                Row.Builder()
                    .setTitle(if (es) "Diferencia entre ruedas" else "Spread between tyres")
                    .addText(sb.toString())
                    .build()
            )

            // Comparacion con la recomendada. Es el dato que de verdad dice si
            // hay que inflar: el coche solo avisa cuando ya esta muy baja.
            if (recom > 0f) {
                val del = listOfNotNull(valores.getOrNull(0), valores.getOrNull(1))
                val tra = listOfNotNull(valores.getOrNull(2), valores.getOrNull(3))
                val refT = if (recomR > 0f) recomR else recom
                val mediaBar = if (recomR > 0f && del.isNotEmpty())
                    del.average().toFloat() / 100f
                    else leidas.average().toFloat() / 100f
                val delta = mediaBar - recom
                val txt = StringBuilder()
                txt.append(if (es) "Recomendada " else "Recommended ")
                txt.append(String.format("%.2f", recom).replace('.', ',')).append(" bar")
                txt.append("  ·  ")
                txt.append(when {
                    delta < -0.15f -> (if (es) "estas " else "you are ") +
                        String.format("%.2f", -delta).replace('.', ',') +
                        (if (es) " bar por debajo" else " bar below")
                    delta > 0.25f -> (if (es) "estas " else "you are ") +
                        String.format("%.2f", delta).replace('.', ',') +
                        (if (es) " bar por encima" else " bar above")
                    else -> if (es) "dentro de rango" else "within range"
                })
                if (recomR > 0f && tra.isNotEmpty()) {
                    val mediaT = tra.average().toFloat() / 100f
                    val dT = mediaT - refT
                    txt.append("\n")
                    txt.append(if (es) "Traseras " else "Rear ")
                    txt.append(String.format("%.2f", refT).replace('.', ',')).append(" bar")
                    txt.append("  -  ")
                    txt.append(when {
                        dT < -0.15f -> (if (es) "estas " else "you are ") +
                            String.format("%.2f", -dT).replace('.', ',') +
                            (if (es) " bar por debajo" else " bar below")
                        dT > 0.25f -> (if (es) "estas " else "you are ") +
                            String.format("%.2f", dT).replace('.', ',') +
                            (if (es) " bar por encima" else " bar above")
                        else -> if (es) "dentro de rango" else "within range"
                    })
                }
                pane.addRow(
                    Row.Builder()
                        .setTitle(if (es) "Frente a la recomendada" else "Against recommended")
                        .addText(txt.toString())
                        .build()
                )
            }

            // Medida y consejo. La presion sube al rodar, asi que una lectura
            // en caliente da de mas y no sirve para decidir si hay que inflar.
            val info = StringBuilder()
            if (medida.isNotEmpty()) {
                if (medidaR.isNotEmpty() && medidaR != medida) {
                    info.append(if (es) "Delanteras " else "Front ").append(medida)
                    info.append(if (es) "  -  Traseras " else "  -  Rear ").append(medidaR)
                } else {
                    info.append(medida)
                }
                info.append(" (")
                info.append(if (es) "segun la pegatina de tu puerta"
                            else "from your door sticker")
                info.append(")\n")
            }
            info.append(if (es)
                "Mide en frio: rodando la presion sube unos 0,3 bar y parece correcta cuando no lo esta."
                else "Check cold: driving raises pressure by about 0.3 bar and hides a low tyre.")
            pane.addRow(
                Row.Builder()
                    .setTitle(if (es) "Neumaticos" else "Tyres")
                    .addText(info.toString())
                    .build()
            )
        } else {
            pane.addRow(
                Row.Builder()
                    .setTitle(if (es) "Sin datos" else "No data")
                    .addText(if (es)
                        "El coche no esta reportando presiones ahora mismo."
                        else "The car is not reporting pressures right now.")
                    .build()
            )
        }

        return PaneTemplate.Builder(pane.build())
            .setTitle(if (es) "Ruedas" else "Tyres")
            .setHeaderAction(Action.BACK)
            .build()
    }

    private fun fmtBar(kpa: Int): String =
        String.format("%.2f", kpa / 100f).replace('.', ',')

    private fun dibuja(v: List<Int?>, malas: List<Boolean>, recom: Float, recomR: Float): Bitmap {
        // Cuadrado con margen: nada importante fuera de 70..890.
        val bmp = Bitmap.createBitmap(960, 960, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        val p = Paint(Paint.ANTI_ALIAS_FLAG)

        // Silueta centrada arriba, valores en su esquina.
        p.style = Paint.Style.STROKE
        p.strokeWidth = 6f
        p.color = Color.parseColor("#55FFFFFF")
        c.drawRoundRect(RectF(355f, 45f, 605f, 405f), 70f, 70f, p)
        c.drawLine(480f, 120f, 480f, 330f, p)

        val posX = listOf(300f, 660f, 300f, 660f)
        val posY = listOf(135f, 135f, 330f, 330f)
        for (i in 0..3) {
            val lectura = v.getOrNull(i)
            val mala = malas.getOrNull(i) ?: false
            p.style = Paint.Style.FILL
            p.color = when {
                lectura == null -> Color.parseColor("#66FFFFFF")
                mala -> Color.parseColor("#E63946")
                else -> Color.parseColor("#2A9D8F")
            }
            c.drawRoundRect(
                RectF(posX[i] - 30f, posY[i] - 52f, posX[i] + 30f, posY[i] + 52f), 16f, 16f, p)
            p.color = Color.WHITE
            p.textAlign = Paint.Align.CENTER
            p.isFakeBoldText = true
            p.textSize = 40f
            val tx = if (i % 2 == 0) posX[i] - 95f else posX[i] + 95f
            c.drawText(if (lectura == null) "--" else fmtBar(lectura), tx, posY[i] + 2f, p)
            p.isFakeBoldText = false
            p.textSize = 24f
            p.color = Color.parseColor("#99FFFFFF")
            c.drawText("bar", tx, posY[i] + 34f, p)
        }

        // Barras de DESVIACION frente a la recomendada (centro = recomendada,
        // eje -0,60..+0,60 bar): se lee de un vistazo cuanto falta/sobra.
        // Sin recomendada guardada, barra absoluta 0..3,40 bar.
        val nombres = listOf("Del. izq.", "Del. der.", "Tra. izq.", "Tra. der.")
        val bx0 = 110f; val bx1 = 850f; val centro = (bx0 + bx1) / 2f
        p.textAlign = Paint.Align.LEFT; p.isFakeBoldText = true; p.textSize = 28f
        p.color = Color.WHITE
        c.drawText(
            if (recom > 0f) "Desviacion vs recomendada (bar)" else "Presion (bar)",
            bx0, 485f, p)
        for (i in 0..3) {
            val y = 545f + i * 105f
            val lectura = v.getOrNull(i)
            val ref = if (i >= 2 && recomR > 0f) recomR else recom
            p.isFakeBoldText = false; p.textSize = 24f
            p.color = Color.parseColor("#CCFFFFFF")
            c.drawText(nombres[i], bx0, y - 14f, p)
            if (lectura != null) {
                p.textAlign = Paint.Align.RIGHT; p.isFakeBoldText = true
                p.color = Color.WHITE; p.textSize = 28f
                val delta = if (ref > 0f) lectura / 100f - ref else 0f
                val deltaTxt = if (ref > 0f)
                    "  (" + (if (delta >= 0f) "+" else "") +
                        String.format("%.2f", delta).replace('.', ',') + ")"
                else ""
                c.drawText(fmtBar(lectura) + " bar" + deltaTxt, bx1, y - 14f, p)
                p.textAlign = Paint.Align.LEFT
            }
            p.style = Paint.Style.FILL; p.color = Color.parseColor("#33FFFFFF")
            c.drawRoundRect(RectF(bx0, y, bx1, y + 30f), 8f, 8f, p)
            if (lectura != null) {
                val bar = lectura / 100f
                p.color = if (malas.getOrNull(i) == true) Color.parseColor("#E63946")
                    else Color.parseColor("#2A9D8F")
                if (ref > 0f) {
                    val frac = ((bar - ref) / 0.60f).coerceIn(-1f, 1f)
                    val fx = centro + frac * (bx1 - centro)
                    c.drawRoundRect(
                        RectF(minOf(centro, fx), y, maxOf(centro, fx), y + 30f), 8f, 8f, p)
                } else {
                    val fx = bx0 + (bx1 - bx0) * (bar / 3.40f).coerceIn(0f, 1f)
                    c.drawRoundRect(RectF(bx0, y, fx, y + 30f), 8f, 8f, p)
                }
            }
            if (ref > 0f) {
                p.color = Color.WHITE
                c.drawRect(centro - 2f, y - 6f, centro + 2f, y + 36f, p)
            }
        }
        if (recom > 0f) {
            p.isFakeBoldText = false; p.textSize = 22f
            p.color = Color.parseColor("#99FFFFFF")
            c.drawText("-0,60", bx0, 945f, p)
            p.textAlign = Paint.Align.CENTER
            c.drawText("recomendada", centro, 945f, p)
            p.textAlign = Paint.Align.RIGHT
            c.drawText("+0,60", bx1, 945f, p)
            p.textAlign = Paint.Align.LEFT
        }
        return bmp
    }
}
