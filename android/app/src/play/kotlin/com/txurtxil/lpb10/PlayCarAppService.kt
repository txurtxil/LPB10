package com.txurtxil.lpb10

import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.car.app.CarAppService
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.Session
import androidx.car.app.model.Action
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.car.app.validation.HostValidator
import es.antonborri.home_widget.HomeWidgetPlugin

/** Android Auto para Google Play: IoT + POI, superficie minima.
 * Estado (bateria/autonomia/carga/cierre), clima on/off de un toque y
 * cargadores cercanos con navegacion delegada. Sin desbloqueo, sin
 * ajuste de temperatura ni setup en el coche. */
class PlayCarAppService : CarAppService() {
    override fun createHostValidator(): HostValidator =
        HostValidator.Builder(applicationContext)
            .addAllowedHosts(androidx.car.app.R.array.hosts_allowlist_sample)
            .build()

    override fun onCreateSession(): Session = object : Session() {
        override fun onCreateScreen(intent: Intent): Screen =
            PlayCarMainScreen(carContext)
    }
}

class PlayCarMainScreen(carContext: CarContext) : Screen(carContext) {
    override fun onGetTemplate(): Template {
        val prefs = HomeWidgetPlugin.getData(carContext)
        val soc = prefs.getString("soc", null)
        val range = prefs.getString("range", null)
        val charging = prefs.getString("charging", null)
        val locked = prefs.getString("locked", null)
        val estado = buildString {
            append(if (!soc.isNullOrEmpty()) "Bateria " + soc + " %" else "Bateria -- %")
            if (!range.isNullOrEmpty()) append(" · " + range + " km")
            if (charging == "1") append(" · Cargando")
            append(when (locked) { "1" -> " · Cerrado"; "0" -> " · Abierto"; else -> "" })
        }
        val list = ItemList.Builder()
        list.addItem(Row.Builder().setTitle("Estado del coche")
            .addText(estado).setBrowsable(true)
            .setOnClickListener { screenManager.push(PlayCarStatusScreen(carContext)) }
            .build())
        list.addItem(Row.Builder().setTitle("Clima")
            .addText("Encender o apagar, un toque").setBrowsable(true)
            .setOnClickListener { screenManager.push(PlayCarClimateScreen(carContext)) }
            .build())
        list.addItem(Row.Builder().setTitle("Cargadores cerca")
            .addText("Puntos de carga y navegacion").setBrowsable(true)
            .setOnClickListener { screenManager.push(ChargersScreen(carContext)) }
            .build())
        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("LMB10").setHeaderAction(Action.APP_ICON).build()
    }
}

class PlayCarStatusScreen(carContext: CarContext) : Screen(carContext) {
    override fun onGetTemplate(): Template {
        val prefs = HomeWidgetPlugin.getData(carContext)
        fun v(k: String, suf: String): String {
            val x = prefs.getString(k, null)
            return if (!x.isNullOrEmpty()) x + suf else "--"
        }
        val list = ItemList.Builder()
        list.addItem(Row.Builder().setTitle("Bateria").addText(v("soc", " %")).build())
        list.addItem(Row.Builder().setTitle("Autonomia").addText(v("range", " km")).build())
        list.addItem(Row.Builder().setTitle("Carga")
            .addText(if (prefs.getString("charging", null) == "1") "Cargando" else "Sin carga")
            .build())
        list.addItem(Row.Builder().setTitle("Cierre")
            .addText(when (prefs.getString("locked", null)) {
                "1" -> "Cerrado"; "0" -> "Abierto"; else -> "Desconocido" })
            .build())
        list.addItem(Row.Builder().setTitle("Actualizar")
            .addText("Pedir estado nuevo al coche").setBrowsable(true)
            .setOnClickListener {
                CarBridge.invoke("refresh", emptyMap()) {
                    Handler(Looper.getMainLooper()).post { invalidate() }
                }
            }.build())
        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("Estado del coche").setHeaderAction(Action.BACK).build()
    }
}

class PlayCarClimateScreen(carContext: CarContext) : Screen(carContext) {
    private fun send(action: String, label: String) {
        CarToast.makeText(carContext, "Enviando: " + label, CarToast.LENGTH_SHORT).show()
        CarBridge.invoke("quickAction", mapOf("action" to action)) { ok ->
            Handler(Looper.getMainLooper()).post {
                CarToast.makeText(carContext,
                    if (ok) label + ": hecho" else label + ": fallo",
                    CarToast.LENGTH_LONG).show()
            }
        }
    }
    override fun onGetTemplate(): Template =
        MessageTemplate.Builder("Clima del coche, encender o apagar.")
            .setTitle("Clima").setHeaderAction(Action.BACK)
            .addAction(Action.Builder().setTitle("Encender")
                .setOnClickListener { send("heat", "Clima") }.build())
            .addAction(Action.Builder().setTitle("Apagar")
                .setOnClickListener { send("ac_off", "Clima apagado") }.build())
            .build()
}
