package com.txurtxil.lpb10
import com.txurtxil.lpb10.BuildConfig

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.location.LocationListener
import android.location.LocationManager
import android.os.Handler
import android.os.Looper
import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarIcon
import androidx.car.app.model.Pane
import androidx.car.app.model.PaneTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.Template
import androidx.core.graphics.drawable.IconCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import es.antonborri.home_widget.HomeWidgetPlugin
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.cos
import kotlin.math.sin

// Cuadro de conduccion (issue #18, idea de @MF_Pau): velocimetro moderno
// dibujado en bitmap (Canvas -> CarIcon, mismo truco que ConsumoChartScreen)
// + velocidad por GPS del movil (1 s, sin nube; respaldo: senal del coche
// via prefs). El resto de datos sigue viniendo de la nube (refresh ~24 s).
class DriveScreen(carContext: CarContext) : Screen(carContext) {

    private val handler = Handler(Looper.getMainLooper())
    private var ticks = 0
    private var phoneSpeedKmh: Float? = null
    private var lastFixMs: Long = 0
    private var lastAlt: Double? = null
    private var startAlt: Double? = null
    private var climb = 0.0
    private var descent = 0.0
    private var maxAlt: Double? = null
    private var minAlt: Double? = null
    private var maxSpd = 0f
    // beta.76: velocidad media de la sesion desde el GPS del movil
    // (distancia integrada / tiempo; y media en movimiento >5 km/h).
    private var sessionStartMs = System.currentTimeMillis()
    private var distM = 0.0
    private var movingMs = 0L
    private var lastLoc: android.location.Location? = null
    private var lastLocMs = 0L
    // beta.77: historial de sesion para la grafica en tiempo real
    // (velocidad GPS, energia nube, altitud GPS; 1 muestra/s, 10 min).
    private val histSpd = ArrayDeque<Float>()
    private val histKw = ArrayDeque<Float>()
    private val histAlt = ArrayDeque<Float>()

    private val refresher = object : Runnable {
        override fun run() {
            ticks++
            if (ticks % 15 == 1) CarBridge.invoke("refresh", null) { }
            // muestra de sesion cada segundo para la grafica
            histSpd.addLast(currentSpeed())
            histKw.addLast(d("kw").toFloatOrNull() ?: 0f)
            histAlt.addLast((lastAlt ?: 0.0).toFloat())
            while (histSpd.size > 600) { histSpd.removeFirst(); histKw.removeFirst(); histAlt.removeFirst() }
            invalidate()
            handler.postDelayed(this, 1000)
        }
    }

    private val locListener = LocationListener { loc ->
        val ahoraMs = System.currentTimeMillis()
        val prev = lastLoc
        if (prev != null && ahoraMs - lastLocMs in 1..10000L) {
            val seg = prev.distanceTo(loc).toDouble()
            val dtS = (ahoraMs - lastLocMs) / 1000.0
            // Descarta saltos GPS imposibles (>216 km/h de tramo).
            if (seg / dtS < 60.0) {
                distM += seg
                if (loc.hasSpeed() && loc.speed * 3.6f > 5f) {
                    movingMs += ahoraMs - lastLocMs
                }
            }
        }
        lastLoc = loc
        lastLocMs = ahoraMs
        if (loc.hasSpeed()) {
            val k = loc.speed * 3.6f
            phoneSpeedKmh = k
            if (k > maxSpd) maxSpd = k
            lastFixMs = System.currentTimeMillis()
        }
        if (loc.hasAltitude()) {
            val a = loc.altitude
            val prev = lastAlt
            if (prev != null) {
                val dd = a - prev
                if (dd > 2.0) climb += dd
                else if (dd < -2.0) descent += -dd
            } else {
                startAlt = a
            }
            lastAlt = a
            maxAlt = if (maxAlt == null || a > maxAlt!!) a else maxAlt
            minAlt = if (minAlt == null || a < minAlt!!) a else minAlt
        }
        invalidate()
    }

    init {
        val lm = carContext.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        if (carContext.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED) {
            try {
                if (android.os.Build.VERSION.SDK_INT >= 31) {
                    lm.requestLocationUpdates(LocationManager.FUSED_PROVIDER, 500L, 0f, locListener)
                } else {
                    lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 500L, 0f, locListener)
                }
            } catch (_: SecurityException) { }
        }
        // FIX LAG (beta.6/7): sin esto la velocidad solo se repintaba con
        // el refresher de 3 s; ahora cada fix GPS repinta al momento.
        handler.post { invalidate() }
        lifecycle.addObserver(LifecycleEventObserver { _, ev ->
            if (ev == Lifecycle.Event.ON_DESTROY) {
                lm.removeUpdates(locListener)
                handler.removeCallbacks(refresher)
            }
        })
        CarBridge.invoke("refresh", null) { }
        handler.post(refresher)
    }

    private fun d(name: String): String =
        HomeWidgetPlugin.getData(carContext).getString(name, "") ?: ""

    override fun onGetTemplate(): Template {
        val speed = currentSpeed()
        val kwS = d("kw")
        val range = d("range")
        val soc = d("soc")
        val hora = SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date())
        val wxT2 = d("wx_temp")
        val wxX2 = d("wx_txt")
        val kwh100 = instantConsumption(speed, kwS)

        val gauge = dibujaGauge(speed, kwS, soc, range, kwh100, hora)

        // GridTemplate: el gauge como GridItem de imagen GRANDE. La
        // plantilla de lista lo achataba a miniatura; en grid ocupa la
        // celda completa. La info de texto va DENTRO del bitmap (fila
        // SoC/autonomia/consumo/hora dibujada en el propio gauge).
        // PaneTemplate + pane.setImage: la ranura de imagen del PANE se
        // ve GRANDE en el host (como el dibujo de las ruedas de
        // TiresScreen); las imagenes de fila/grid salen diminutas.
        // Solo la fila API: las demas filas estrechan la zona de imagen
        // del pane; con una sola el gauge ocupa mas.
        val elapsedH = (System.currentTimeMillis() - sessionStartMs) / 3600000.0
        val media = if (elapsedH > 0.005 && distM > 50) distM / 1000.0 / elapsedH else null
        val mediaMov = if (movingMs > 30000L && distM > 50)
            distM / 1000.0 / (movingMs / 3600000.0) else null
        val mediaTxt = when {
            mediaMov != null -> "media en marcha %.0f · max %.0f km/h".format(mediaMov, maxSpd)
            media != null -> "media %.0f · max %.0f km/h".format(media, maxSpd)
            else -> "media -- · max %.0f km/h".format(maxSpd)
        }
        val pane = Pane.Builder()
            .setImage(CarIcon.Builder(IconCompat.createWithBitmap(gauge)).build())
            .addRow(Row.Builder().setTitle("%.0f km/h".format(speed)).addText(mediaTxt).build())
            .addRow(Row.Builder().setTitle(if (kwS.isEmpty()) "-- kW" else "$kwS kW")
                .addText(if (kwh100 == "--") "Energia" else "Energia · $kwh100 kWh/100").build())
            .addRow(Row.Builder().setTitle((if (lastAlt == null) "-- m" else "%.0f m".format(lastAlt)) + "  (+" + "%.0f".format(climb) + " / -" + "%.0f".format(descent) + " m)").addText("Altitud y desnivel").build())
            .addRow(Row.Builder().setTitle((if (range.isEmpty()) "-- km" else range) + "  ·  " + (if (soc.isEmpty()) "--" else soc) + " %")
                .addText("Autonomia y bateria · " + carAgeText(carPrefs(carContext))).build())
            .build()
        return PaneTemplate.Builder(pane)
            .setTitle("LMB10 v" + BuildConfig.VERSION_NAME + " · API " + carContext.carAppApiLevel)
            .setHeaderAction(Action.BACK)
            .build()
    }

    private fun row(t: String, b: String): Row =
        Row.Builder().setTitle(t).addText(b).build()

    private fun currentSpeed(): Float {
        val gps = phoneSpeedKmh?.takeIf { System.currentTimeMillis() - lastFixMs < 6000 }
        if (gps != null) return gps
        return d("speed").toFloatOrNull() ?: 0f
    }

    private fun instantConsumption(speedKmh: Float, kwS: String): String {
        val kw = kwS.toFloatOrNull() ?: return "--"
        if (speedKmh < 5f) return "--"
        return "%.1f".format(kw / speedKmh * 100f)
    }

    // ---- velocimetro moderno ----------------------------------------------
    private fun dibujaGauge(speedKmh: Float, kwS: String, soc: String,
                            rangeS: String, kwh100: String, hora: String): Bitmap {
        val w = 960
        val h = 760
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)

        val bg = Paint().apply { color = Color.rgb(17, 19, 24); isAntiAlias = true }
        c.drawRect(0f, 0f, w.toFloat(), h.toFloat(), bg)

        // margen seguro: el host RECORTA ~10-15% por lado del bitmap
        val cx = w * 0.40f
        val cy = h * 0.62f
        val r = w * 0.25f
        val startAng = 135f
        val fullSweep = 270f
        val maxSpeed = 160f
        val frac = (speedKmh / maxSpeed).coerceIn(0f, 1f)

        fun pt(angleDeg: Float, rad: Float): Pair<Float, Float> {
            val a = Math.toRadians((angleDeg - 90f).toDouble())
            return (cx + rad * cos(a)).toFloat() to (cy + rad * sin(a)).toFloat()
        }

        // pista
        val pista = Paint().apply {
            color = Color.rgb(42, 46, 55)
            style = Paint.Style.STROKE
            strokeWidth = r * 0.075f
            isAntiAlias = true
            strokeCap = Paint.Cap.ROUND
        }
        c.drawArc(RectF(cx - r, cy - r, cx + r, cy + r), startAng, fullSweep, false, pista)

        // progreso (arco de acento) + halo suave
        val accent = if (kwS.toFloatOrNull() ?: 0f < 0f) Color.rgb(46, 204, 168) else Color.rgb(155, 124, 255)
        val halo = Paint(pista).apply { color = Color.argb(70, Color.red(accent), Color.green(accent), Color.blue(accent)); strokeWidth = r * 0.12f }
        val prog = Paint(pista).apply { color = accent }
        if (frac > 0.003f) {
            c.drawArc(RectF(cx - r, cy - r, cx + r, cy + r), startAng, fullSweep * frac, false, halo)
            c.drawArc(RectF(cx - r, cy - r, cx + r, cy + r), startAng, fullSweep * frac, false, prog)
        }

        // marcas
        val tickMajor = Paint().apply { color = Color.rgb(235, 237, 242); strokeWidth = r * 0.014f; isAntiAlias = true }
        val tickMinor = Paint(tickMajor).apply { color = Color.rgb(120, 126, 138); strokeWidth = r * 0.008f }
        val numP = Paint().apply {
            color = Color.rgb(190, 195, 205)
            textSize = r * 0.10f
            textAlign = Paint.Align.CENTER
            isAntiAlias = true
        }
        var v = 0
        while (v <= maxSpeed.toInt()) {
            val ang = startAng + fullSweep * (v / maxSpeed)
            val major = v % 40 == 0
            val (x1, y1) = pt(ang, r * if (major) 0.86f else 0.90f)
            val (x2, y2) = pt(ang, r * 0.965f)
            c.drawLine(x1, y1, x2, y2, if (major) tickMajor else tickMinor)
            if (major && v > 0) {
                val (tx, ty) = pt(ang, r * 0.74f)
                c.drawText("$v", tx, ty + numP.textSize * 0.35f, numP)
            }
            v += 10
        }

        // aguja
        val needleAng = startAng + fullSweep * frac
        val (nx, ny) = pt(needleAng, r * 0.80f)
        val needle = Paint().apply {
            color = Color.rgb(250, 250, 252)
            strokeWidth = r * 0.016f
            isAntiAlias = true
            strokeCap = Paint.Cap.ROUND
        }
        c.drawLine(cx, cy, nx, ny, needle)
        val hub = Paint().apply { color = accent; isAntiAlias = true }
        c.drawCircle(cx, cy, r * 0.045f, hub)

        // centro digital
        val spdP = Paint().apply {
            color = Color.WHITE
            textSize = r * 0.42f
            textAlign = Paint.Align.CENTER
            isAntiAlias = true
            typeface = android.graphics.Typeface.DEFAULT_BOLD
        }
        c.drawText("%.0f".format(speedKmh), cx, cy - r * 0.10f, spdP)
        val unitP = Paint().apply {
            color = Color.rgb(150, 155, 165)
            textSize = r * 0.11f
            textAlign = Paint.Align.CENTER
            isAntiAlias = true
        }
        c.drawText("km/h", cx, cy + r * 0.02f, unitP)

        // linea de info (SoC · autonomia · consumo · hora)
        val infoP = Paint().apply {
            color = Color.rgb(205, 209, 218)
            textSize = r * 0.115f
            textAlign = Paint.Align.CENTER
            isAntiAlias = true
        }
        val info = listOf(
            if (soc.isEmpty()) "-- %" else "$soc %",
            if (rangeS.isEmpty()) "-- km" else "$rangeS km",
            if (kwh100 == "--") "-- kWh/100" else "$kwh100 kWh/100",
            hora
        ).joinToString("   ")
        c.drawText(info, cx, cy + r * 0.22f, infoP)

        // kW abajo
        val kwP = Paint().apply {
            color = if ((kwS.toFloatOrNull() ?: 0f) < 0f) Color.rgb(46, 204, 168) else Color.rgb(190, 195, 205)
            textSize = r * 0.10f
            textAlign = Paint.Align.CENTER
            isAntiAlias = true
        }
        c.drawText(if (kwS.isEmpty()) "-- kW" else "$kwS kW", cx, cy + r * 0.34f, kwP)

        // columna derecha (dentro del margen seguro): ALTITUD + CLIMA
        val rx = w * 0.72f
        fun rp(color: Int, size: Float, bold: Boolean = false) = Paint().apply {
            this.color = color; textSize = size; isAntiAlias = true
            textAlign = Paint.Align.CENTER
            if (bold) typeface = android.graphics.Typeface.DEFAULT_BOLD
        }
        val wxT = d("wx_temp")
        val wxX = d("wx_txt")
        val wxW = d("wx_wind")
        c.drawText("ALTITUD", rx, 150f, rp(Color.rgb(150, 155, 165), 24f))
        c.drawText(if (lastAlt == null) "-- m" else "%.0f m".format(lastAlt), rx, 235f, rp(Color.WHITE, 56f, bold = true))
        c.drawText("desde inicio " + (if (startAlt == null || lastAlt == null) "--" else "%+.0f m".format(lastAlt!! - startAlt!!)), rx, 275f, rp(Color.rgb(46, 204, 168), 22f))
        val elH = (System.currentTimeMillis() - sessionStartMs) / 3600000.0
        val medBmp = if (movingMs > 30000L && distM > 50)
            distM / 1000.0 / (movingMs / 3600000.0)
            else if (elH > 0.005 && distM > 50) distM / 1000.0 / elH else null
        c.drawText("media " + (if (medBmp == null) "--" else "%.0f".format(medBmp)) +
            " · max %.0f km/h".format(maxSpd), rx, 310f, rp(Color.rgb(150, 155, 165), 22f))
        c.drawText("CLIMA", rx, 360f, rp(Color.rgb(150, 155, 165), 24f))
        c.drawText(if (wxT.isEmpty()) "-- C" else "$wxT C", rx, 430f, rp(Color.rgb(155, 124, 255), 44f, bold = true))
        c.drawText(if (wxX.isEmpty()) "clima local" else wxX, rx, 472f, rp(Color.rgb(205, 209, 218), 24f))
        c.drawText("viento " + (if (wxW.isEmpty()) "--" else wxW) + " km/h", rx, 520f, rp(Color.rgb(150, 155, 165), 24f))

        // beta.77: grafica de sesion en tiempo real (ultimos 10 min).
        // Velocidad violeta, energia verde/rojo segun signo, altitud azul.
        val gx0 = 90f; val gx1 = 870f; val gy0 = 585f; val gy1 = 715f
        val eje = Paint().apply { color = Color.rgb(60, 64, 74); strokeWidth = 2f; isAntiAlias = true }
        c.drawLine(gx0, gy1, gx1, gy1, eje); c.drawLine(gx0, gy0, gx0, gy1, eje)
        fun serie(datos: List<Float>, minV: Float, maxV: Float, color: Int) {
            if (datos.size < 2 || maxV <= minV) return
            val lp = Paint().apply { this.color = color; strokeWidth = 3.5f; isAntiAlias = true
                style = Paint.Style.STROKE; strokeJoin = Paint.Join.ROUND }
            val path = android.graphics.Path()
            datos.forEachIndexed { i, v ->
                val x = gx0 + (gx1 - gx0) * i / (datos.size - 1).coerceAtLeast(1)
                val y = gy1 - (gy1 - gy0) * ((v - minV) / (maxV - minV)).coerceIn(0f, 1f)
                if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
            c.drawPath(path, lp)
        }
        val spdMax = maxOf(60f, histSpd.maxOrNull() ?: 60f)
        serie(histSpd.toList(), 0f, spdMax, Color.rgb(155, 124, 255))
        val kwMax = maxOf(40f, histKw.maxOfOrNull { kotlin.math.abs(it) } ?: 40f)
        serie(histKw.toList(), -kwMax, kwMax, Color.rgb(46, 204, 168))
        val altVals = histAlt.filter { it != 0f }
        if (altVals.size > 2) serie(histAlt.toList(),
            (altVals.minOrNull() ?: 0f) - 5f, (altVals.maxOrNull() ?: 0f) + 5f,
            Color.rgb(90, 170, 255))
        val leg = Paint().apply { textSize = 21f; isAntiAlias = true; textAlign = Paint.Align.LEFT }
        leg.color = Color.rgb(155, 124, 255); c.drawText("velocidad", gx0, gy0 - 12f, leg)
        leg.color = Color.rgb(46, 204, 168); c.drawText("energia kW", gx0 + 150f, gy0 - 12f, leg)
        leg.color = Color.rgb(90, 170, 255); c.drawText("altitud", gx0 + 310f, gy0 - 12f, leg)
        leg.color = Color.rgb(150, 155, 165); leg.textAlign = Paint.Align.RIGHT
        c.drawText("sesion " + histSpd.size + " s", gx1, gy0 - 12f, leg)

        return bmp
    }
}
