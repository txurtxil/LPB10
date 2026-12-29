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
 * Fuera a proposito: cualquier apertura, rutinas y ajuste fino. El espejo
 * LMonitor (proyeccion) no puede ir en Play por categoria: beta.79 deja
 * fila visible en raiz con instrucciones honestas; el espejo funcional
 * es el servicio LMB10 Espejo del APK full (GitHub).
 * beta.78: el usuario no veia cambio porque Conduccion/Ruedas/graficas
 * quedaron solo en full. Raiz Play reordenada con Estado, Conduccion y
 * grafica de sesion (DriveScreen) y Ruedas presion (TiresScreen) arriba.
 * Ruedas = estado del dispositivo IoT defendible; velocidad/grafica de
 * conduccion es el riesgo de categoria en revision de produccion: esta
 * beta va a internal, no a produccion, hasta veredicto de Google/usuario.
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
        list.addItem(carRow("Conduccion y grafica",
            "Velocidad, energia, altitud y grafica en tiempo real") {
            screenManager.push(DriveScreen(carContext))
        })
        list.addItem(carRow("Ruedas presion",
            "Presion de las 4 ruedas frente a la recomendada") {
            screenManager.push(TiresScreen(carContext))
        })
        list.addItem(carRow("Clima", "Calor, frio, desempanar o apagar") {
            screenManager.push(PlayCarClimateScreen(carContext))
        })
        list.addItem(carRow("Espejo LMonitor",
            "Pantalla del movil en el coche: como abrirlo") {
            screenManager.push(PlayLMonitorScreen(carContext))
        })
        list.addItem(carRow("Cargadores cerca", "Puntos de carga y navegacion") {
            screenManager.push(ChargersScreen(carContext))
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

        list.addItem(carRow("Ruedas presion",
            "Barras de presion frente a la recomendada") {
            screenManager.push(TiresScreen(carContext))
        })
        list.addItem(carRow("Cerrar y proteger",
            "Cerrar coche, ventanillas y maletero, centinela") {
            screenManager.push(PlayCarSecureScreen(carContext))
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

/** Espejo LMonitor en Play: solo instrucciones, sin proyeccion.
 * Google no permite espejo de pantalla en la categoria IoT/POI de Play;
 * el espejo funcional vive en el APK full como servicio "LMB10 Espejo"
 * en el launcher de Android Auto. Esta pantalla lo dice sin prometerlo. */
class PlayLMonitorScreen(carContext: CarContext) : Screen(carContext) {
    override fun onGetTemplate(): Template {
        val list = ItemList.Builder()
        list.addItem(carRow("En esta version de Play",
            "Google no permite espejo de pantalla en esta categoria"))
        list.addItem(carRow("Como abrir el espejo",
            "Instala el APK full de LMB10 desde GitHub Releases"))
        list.addItem(carRow("En el coche",
            "Launcher de Android Auto: abre LMB10 Espejo"))
        list.addItem(carRow("En el movil, parado",
            "Acepta el permiso de captura de pantalla"))
        list.addItem(carRow("Seguridad",
            "El espejo se detiene al conducir; usalo parado"))
        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("Espejo LMonitor").setHeaderAction(Action.BACK).build()
    }
}
