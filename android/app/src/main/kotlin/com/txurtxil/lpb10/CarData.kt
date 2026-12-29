package com.txurtxil.lpb10

import android.content.SharedPreferences
import android.os.Handler
import android.os.Looper
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import es.antonborri.home_widget.HomeWidgetPlugin

/** beta.76: helpers comunes de Android Auto (full y Play).
 *
 * Reglas que se aplican en todas las pantallas:
 *  - Maximo 6 filas por pantalla (el host rechaza/trunca en marcha):
 *    lo que no cabe se pagina con una fila "Mas".
 *  - Refresco al abrir y al volver (ON_RESUME), con freno global para no
 *    martillear la nube al navegar entre pantallas.
 *  - La antiguedad del dato se ve: un dato de hace 3 h no puede parecer
 *    de ahora (el TCU se duerme y la nube devuelve el ultimo conocido).
 */

fun carPrefs(ctx: CarContext): SharedPreferences = HomeWidgetPlugin.getData(ctx)

fun SharedPreferences.d(key: String): String = getString(key, "") ?: ""

/** "hace 3 min" / "hace 2 h" / "ahora mismo" desde updatedTs. */
fun carAgeText(p: SharedPreferences): String {
    val ts = p.d("updatedTs").toLongOrNull() ?: return "sin fecha de actualizacion"
    val min = (System.currentTimeMillis() - ts) / 60000L
    return when {
        min < 1L -> "actualizado ahora mismo"
        min < 60L -> "actualizado hace $min min"
        min < 60L * 24L -> "actualizado hace ${min / 60L} h ${min % 60L} min"
        else -> "actualizado hace ${min / (60L * 24L)} dias"
    }
}

/** Antiguedad del clima local (wx_ts), o "" si no consta. */
fun carWxAgeText(p: SharedPreferences): String {
    val ts = p.d("wx_ts").toLongOrNull() ?: return ""
    val min = (System.currentTimeMillis() - ts) / 60000L
    return when {
        min < 2L -> "clima local de ahora"
        min < 60L -> "clima local de hace $min min"
        else -> "clima local de hace ${min / 60L} h"
    }
}

/** Exterior honesto: NO hay senal de temperatura exterior del coche en el
 * payload (verificado en kSignalToNamed); es clima local Open-Meteo en la
 * posicion del movil, y se etiqueta como tal. */
fun carExteriorText(p: SharedPreferences): String {
    val t = p.d("wx_temp")
    if (t.isEmpty()) return "--"
    val txt = p.d("wx_txt")
    val wind = p.d("wx_wind")
    val sb = StringBuilder()
    sb.append(t.replace('.', ',')).append(" C")
    if (txt.isNotEmpty()) sb.append(" · ").append(txt)
    if (wind.isNotEmpty()) sb.append(" · viento ").append(wind).append(" km/h")
    return sb.toString()
}

object CarRefresh {
    private var lastMs = 0L

    /** Pide estado nuevo a Dart y repinta al volver. Freno global de 25 s:
     * navegar raiz->bateria->volver no dispara tres refrescos de nube. */
    fun maybe(screen: Screen, force: Boolean = false) {
        val now = System.currentTimeMillis()
        if (!force && now - lastMs < 25000L) return
        lastMs = now
        CarBridge.invoke("refresh", emptyMap()) {
            Handler(Looper.getMainLooper()).post {
                try { screen.invalidate() } catch (_: Throwable) { }
            }
        }
    }
}

/** Refresco al abrir la pantalla y cada vez que se vuelve a ella. */
fun Screen.refreshOnResume() {
    lifecycle.addObserver(LifecycleEventObserver { _, ev ->
        if (ev == Lifecycle.Event.ON_RESUME) CarRefresh.maybe(this)
    })
}

fun carRow(title: String, text: String? = null, onClick: (() -> Unit)? = null): Row {
    val b = Row.Builder().setTitle(title)
    if (!text.isNullOrEmpty()) b.addText(text)
    if (onClick != null) {
        b.setBrowsable(true)
        b.setOnClickListener { onClick() }
    }
    return b.build()
}

/** Envia una accion rapida y avisa del resultado; repinta al terminar. */
fun Screen.sendCarAction(action: String, label: String) {
    CarToast.makeText(carContext, "Enviando: $label", CarToast.LENGTH_SHORT).show()
    CarLog.log(carContext, "QUICK", "accion $action")
    CarBridge.invoke("quickAction", mapOf("action" to action)) { ok ->
        Handler(Looper.getMainLooper()).post {
            CarToast.makeText(
                carContext,
                if (ok) "$label: hecho" else "$label: fallo",
                CarToast.LENGTH_LONG
            ).show()
            // El estado ha cambiado: refresco forzado y repintado.
            CarRefresh.maybe(this, force = true)
        }
    }
}

/** Confirmacion para acciones que abren el coche (full; en Play no hay
 * ninguna accion de apertura). */
class CarConfirmScreen(
    carContext: CarContext,
    private val label: String,
    private val onOk: () -> Unit
) : Screen(carContext) {
    override fun onGetTemplate(): Template =
        MessageTemplate.Builder("$label?")
            .setTitle("Confirmar accion")
            .setHeaderAction(Action.BACK)
            .addAction(
                Action.Builder().setTitle("Confirmar")
                    .setOnClickListener {
                        CarLog.log(carContext, "QUICK", "confirmado $label")
                        screenManager.pop()
                        onOk()
                    }.build()
            )
            .addAction(
                Action.Builder().setTitle("Cancelar")
                    .setOnClickListener { screenManager.pop() }.build()
            )
            .build()
}
