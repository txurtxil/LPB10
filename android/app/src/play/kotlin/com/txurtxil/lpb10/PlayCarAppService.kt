package com.txurtxil.lpb10
import com.txurtxil.lpb10.BuildConfig

import android.content.Intent
import androidx.car.app.CarAppService
import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.Session
import androidx.car.app.model.Action
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.Template
import androidx.car.app.validation.HostValidator

/** Android Auto para Google Play: IoT + POI, maximo de la categoria.
 *
 * IoT: estado del dispositivo (bateria, carga, cierre, ventanillas,
 * temperaturas, odometro) y control de un toque en direccion segura:
 * clima calor/frio/desempanar/apagar, cerrar coche, cerrar ventanillas,
 * cerrar maletero, centinela y precalentar bateria.
 * POI: cargadores cercanos y busqueda de destinos con navegacion delegada.
 *
 * Fuera a proposito, para no romper la categoria ni la seguridad:
 * cualquier apertura del coche, rutinas (pueden contener aperturas y no
 * se puede verificar su contenido desde aqui), ajuste fino de temperatura
 * o setup en el coche, y datos de conduccion/consumo/rutas/ruedas/precio
 * de la luz (no son IoT ni POI; van solo en el flavor full).
 * beta.76: refresco al abrir/volver y antiguedad del dato visible. */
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
    init { refreshOnResume() }

    override fun onGetTemplate(): Template {
        val p = carPrefs(carContext)
        val soc = p.d("soc")
        val range = p.d("range")
        val estado = buildString {
            append(if (soc.isNotEmpty()) "Bateria $soc %" else "Bateria -- %")
            if (range.isNotEmpty()) append(" · $range km")
            if (p.d("charging") == "1") append(" · Cargando")
            append(when (p.d("locked")) {
                "1" -> " · Cerrado"; "0" -> " · Abierto"; else -> ""
            })
            append("\n").append(carAgeText(p))
        }
        val list = ItemList.Builder()
        list.addItem(carRow("Estado del coche", estado) {
            screenManager.push(PlayCarStatusScreen(carContext))
        })
        list.addItem(carRow("Clima", "Calor, frio, desempanar o apagar") {
            screenManager.push(PlayCarClimateScreen(carContext))
        })
        list.addItem(carRow("Cerrar y proteger",
            "Cerrar coche, ventanillas y maletero, centinela") {
            screenManager.push(PlayCarSecureScreen(carContext))
        })
        list.addItem(carRow("Cargadores cerca", "Puntos de carga y navegacion") {
            screenManager.push(ChargersScreen(carContext))
        })
        list.addItem(carRow("Buscar destino", "Direccion o lugar, navegar con Maps") {
            screenManager.push(AutoSearchScreen(carContext))
        })
        list.addItem(carRow("Actualizar estado", "Pedir estado nuevo al coche") {
            CarRefresh.maybe(this, force = true)
        })
        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("LMB10 v" + BuildConfig.VERSION_NAME).setHeaderAction(Action.APP_ICON).build()
    }
}

class PlayCarStatusScreen(carContext: CarContext) : Screen(carContext) {
    init { refreshOnResume() }

    override fun onGetTemplate(): Template {
        val p = carPrefs(carContext)
        fun v(k: String, suf: String): String {
            val x = p.d(k)
            return if (x.isNotEmpty()) x.replace('.', ',') + suf else "--"
        }
        val list = ItemList.Builder()

        val autonomia = listOf(
            v("range", " km"),
            p.d("realRange").let { if (it.isEmpty()) "" else "real ~$it km" }
        ).filter { it.isNotEmpty() }.joinToString(" · ")
        list.addItem(carRow("Bateria y autonomia",
            v("soc", " %") + "  ·  " + autonomia))

        val carga = ArrayList<String>()
        carga.add(when {
            p.d("charging") == "1" -> "Cargando"
            p.d("charge_completed") == "1" -> "Carga completa"
            p.d("plugged") == "1" -> "Enchufado, sin cargar"
            p.d("plugged") == "0" -> "Sin enchufar"
            else -> "Sin dato de carga"
        })
        val kw = p.d("kw")
        if (kw.isNotEmpty()) carga.add(kw.replace('.', ',') + " kW")
        val restante = p.d("chargeRemainTime").toIntOrNull()
        if (p.d("charging") == "1" && restante != null && restante > 0) {
            carga.add("completa en " + if (restante >= 60)
                "${restante / 60} h ${restante % 60} min" else "$restante min")
        }
        val limite = p.d("charge_limit")
        if (limite.isNotEmpty()) carga.add("limite $limite %")
        list.addItem(carRow("Carga", carga.joinToString(" · ")))

        val cierre = listOf(
            when (p.d("locked")) {
                "1" -> "Cerrado"; "0" -> "Abierto"; else -> "Cierre desconocido"
            },
            when (p.d("trunk_open")) {
                "1" -> "maletero abierto"; "0" -> "maletero cerrado"; else -> ""
            },
            when (p.d("windows_open")) {
                "1" -> "ventanilla abierta"; "0" -> "ventanillas cerradas"; else -> ""
            },
            when (p.d("sentry")) {
                "1" -> "centinela activo"; "0" -> "centinela apagado"; else -> ""
            }
        ).filter { it.isNotEmpty() }.joinToString(" · ")
        list.addItem(carRow("Cierre y proteccion", cierre))

        val temps = listOf(
            p.d("interiorTemp").let {
                if (it.isEmpty()) "" else "interior " + it.replace('.', ',') + " C"
            },
            "exterior " + carExteriorText(p),
            p.d("batteryTemp").let { if (it.isEmpty()) "" else "bateria $it C" }
        ).filter { it.isNotEmpty() }.joinToString("\n")
        list.addItem(carRow("Temperaturas", temps))

        val odo = p.d("odometro")
        val dir = p.d("carAddress")
        val coche = listOf(
            if (odo.isEmpty()) "" else "$odo km",
            dir
        ).filter { it.isNotEmpty() }.joinToString(" · ")
        if (coche.isNotEmpty()) list.addItem(carRow("Coche", coche))

        list.addItem(carRow("Actualizar", carAgeText(p)) {
            CarRefresh.maybe(this, force = true)
        })
        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("Estado del coche").setHeaderAction(Action.BACK).build()
    }
}

class PlayCarClimateScreen(carContext: CarContext) : Screen(carContext) {
    init { refreshOnResume() }

    override fun onGetTemplate(): Template {
        val p = carPrefs(carContext)
        val estado = listOf(
            when (p.d("ac_on")) {
                "1" -> "Encendido"; "0" -> "Apagado"; else -> "Sin dato"
            },
            p.d("interiorTemp").let {
                if (it.isEmpty()) "" else "interior " + it.replace('.', ',') + " C"
            },
            "exterior " + carExteriorText(p)
        ).filter { it.isNotEmpty() }.joinToString(" · ")
        val list = ItemList.Builder()
        list.addItem(carRow("Clima ahora", estado))
        list.addItem(carRow("Calor", "Encender calefaccion, un toque") {
            sendCarAction("heat", "Clima")
        })
        list.addItem(carRow("Frio", "Encender aire acondicionado, un toque") {
            sendCarAction("cool", "Clima")
        })
        list.addItem(carRow("Desempanar", "Parabrisas, un toque") {
            sendCarAction("defrost", "Desempanar")
        })
        list.addItem(carRow("Apagar clima", "Un toque") {
            sendCarAction("ac_off", "Clima apagado")
        })
        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("Clima").setHeaderAction(Action.BACK).build()
    }
}

/** Solo direccion segura: cerrar y proteger. Ninguna apertura en Play. */
class PlayCarSecureScreen(carContext: CarContext) : Screen(carContext) {
    init { refreshOnResume() }

    override fun onGetTemplate(): Template {
        val p = carPrefs(carContext)
        val estado = listOf(
            when (p.d("locked")) {
                "1" -> "Cerrado"; "0" -> "Abierto"; else -> "Cierre desconocido"
            },
            when (p.d("windows_open")) {
                "1" -> "ventanilla abierta"; "0" -> "ventanillas cerradas"; else -> ""
            },
            when (p.d("sentry")) {
                "1" -> "centinela activo"; "0" -> "centinela apagado"; else -> ""
            }
        ).filter { it.isNotEmpty() }.joinToString(" · ")
        val list = ItemList.Builder()
        list.addItem(carRow("Ahora", estado))
        list.addItem(carRow("Cerrar coche", "Un toque") {
            sendCarAction("lock", "Cerrar")
        })
        list.addItem(carRow("Cerrar ventanillas", "Las cuatro, un toque") {
            sendCarAction("windows_close", "Ventanillas cerradas")
        })
        list.addItem(carRow("Cerrar maletero", "Un toque") {
            sendCarAction("trunk_close", "Cerrar maletero")
        })
        list.addItem(carRow("Centinela ON", "Activar vigilancia, un toque") {
            sendCarAction("sentry_on", "Centinela")
        })
        list.addItem(carRow("Precalentar bateria", "Un toque") {
            sendCarAction("preheat", "Precalentar")
        })
        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("Cerrar y proteger").setHeaderAction(Action.BACK).build()
    }
}
