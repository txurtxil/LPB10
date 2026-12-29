package com.txurtxil.lpb10

import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.Template

/** beta.76 (full): pantallas que faltaban para ver TODO lo que la app ya
 * sabe del coche. Todas paginadas a maximo 6 filas, con refresco al
 * abrir/volver y antiguedad del dato visible. */

/** Estado general: cierre, maletero, ventanillas, clima, centinela,
 * odometro y direccion. Solo senales con semantica conocida. */
class EstadoScreen(carContext: CarContext) : Screen(carContext) {
    init { refreshOnResume() }

    override fun onGetTemplate(): Template {
        val p = carPrefs(carContext)
        val list = ItemList.Builder()

        val cierre = when (p.d("locked")) {
            "1" -> "Cerrado"; "0" -> "Abierto"; else -> "Desconocido"
        }
        val maletero = when (p.d("trunk_open")) {
            "1" -> "maletero abierto"; "0" -> "maletero cerrado"; else -> ""
        }
        list.addItem(carRow("Cierre", listOf(cierre, maletero)
            .filter { it.isNotEmpty() }.joinToString(" · ")))

        val vent = when (p.d("windows_open")) {
            "1" -> "Alguna ventanilla abierta"
            "0" -> "Ventanillas cerradas"
            else -> "Sin dato de ventanillas"
        }
        list.addItem(carRow("Ventanillas", vent) {
            screenManager.push(VentanillasScreen(carContext))
        })

        val climaOn = when (p.d("ac_on")) {
            "1" -> "Encendido"; "0" -> "Apagado"; else -> "Sin dato"
        }
        val consigna = p.d("ac_set").toFloatOrNull()
            ?.takeIf { it in 14f..34f }
            ?.let { "consigna " + String.format("%.0f", it) + " C" } ?: ""
        val interior = p.d("interiorTemp")
            .let { if (it.isEmpty()) "" else "interior " + it.replace('.', ',') + " C" }
        list.addItem(carRow("Clima", listOf(climaOn, consigna, interior)
            .filter { it.isNotEmpty() }.joinToString(" · ")))

        list.addItem(carRow("Exterior (clima local)",
            carExteriorText(p) + carWxAgeText(p).let { if (it.isEmpty()) "" else "\n$it" }))

        val centinela = when (p.d("sentry")) {
            "1" -> "Centinela activo"; "0" -> "Centinela apagado"; else -> "Centinela sin dato"
        }
        val termico = when (p.d("thermal")) {
            "1" -> "gestion termica activa"; "0" -> "gestion termica normal"; else -> ""
        }
        val odo = p.d("odometro")
        val dir = p.d("carAddress")
        val coche = listOf(
            centinela, termico,
            if (odo.isEmpty()) "" else "$odo km",
            dir
        ).filter { it.isNotEmpty() }.joinToString(" · ")
        list.addItem(carRow("Coche", coche))

        list.addItem(carRow("Actualizar", carAgeText(p)) {
            CarRefresh.maybe(this, force = true)
        })

        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("Estado del coche").setHeaderAction(Action.BACK).build()
    }
}

/** Ventanillas una a una (flags 1693-1696: 1/2 abierta, 0 cerrada).
 * El porcentaje crudo del B10 no es fiable como cifra y no se pinta. */
class VentanillasScreen(carContext: CarContext) : Screen(carContext) {
    init { refreshOnResume() }

    override fun onGetTemplate(): Template {
        val p = carPrefs(carContext)
        val nombres = listOf("Delantera izquierda", "Delantera derecha",
            "Trasera izquierda", "Trasera derecha")
        val partes = p.d("windows").split(",")
        val list = ItemList.Builder()
        for (i in 0..3) {
            val estado = partes.getOrNull(i)?.substringBefore(":")?.toIntOrNull()
            val pct = partes.getOrNull(i)?.substringAfter(":", "")?.toIntOrNull()
            val texto = when {
                estado == 1 || estado == 2 -> "Abierta"
                estado != null -> "Cerrada"
                pct != null && pct > 0 -> "Abierta (sin flag, por porcentaje)"
                pct != null -> "Cerrada (sin flag, por porcentaje)"
                else -> "Sin dato"
            }
            list.addItem(carRow(nombres[i], texto))
        }
        list.addItem(carRow("Mover ventanillas", "Paradas 0 / 20 / 50 / 100 %") {
            screenManager.push(VentanillasAccionesScreen(carContext))
        })
        list.addItem(carRow("Actualizar", carAgeText(p)) {
            CarRefresh.maybe(this, force = true)
        })
        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("Ventanillas").setHeaderAction(Action.BACK).build()
    }
}

/** Paradas discretas reales del B10 (cmdId 230: 0/2/5/10). Abrir, aunque
 * sea al 20 %, pasa por confirmacion. */
class VentanillasAccionesScreen(carContext: CarContext) : Screen(carContext) {
    override fun onGetTemplate(): Template {
        val list = ItemList.Builder()
        list.addItem(carRow("Cerrar (0 %)", "Las cuatro a la vez") {
            sendCarAction("windows_close", "Ventanillas cerradas")
        })
        for ((accion, etiqueta) in listOf(
            "windows_20" to "Abrir al 20 %",
            "windows_50" to "Abrir al 50 %",
            "windows_open" to "Abrir del todo (100 %)"
        )) {
            list.addItem(carRow(etiqueta, "Las cuatro a la vez") {
                screenManager.push(CarConfirmScreen(carContext, etiqueta) {
                    sendCarAction(accion, etiqueta)
                })
            })
        }
        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("Mover ventanillas").setHeaderAction(Action.BACK).build()
    }
}

/** Rutas recientes con velocidad media (km/duracion de trip_rebuild).
 * Reconstruida = sin duracion fiable: se dice, no se inventa la media. */
class RutasScreen(carContext: CarContext, private val page: Int = 0) : Screen(carContext) {
    init { refreshOnResume() }

    override fun onGetTemplate(): Template {
        val p = carPrefs(carContext)
        val lineas = p.d("car_trips").split("\n").filter { it.contains("|") }
        val list = ItemList.Builder()
        if (lineas.isEmpty()) {
            list.addItem(carRow("Sin rutas todavia",
                "Se registran con el uso; abre LMB10 en el movil una vez."))
        } else {
            val pageSize = 5
            for (linea in lineas.drop(page * pageSize).take(pageSize)) {
                val c = linea.split("|")
                val fecha = c.getOrNull(0) ?: ""
                val km = c.getOrNull(1) ?: ""
                val dur = c.getOrNull(2)?.toIntOrNull()
                val media = c.getOrNull(3) ?: ""
                val kwh = c.getOrNull(4) ?: ""
                val regen = c.getOrNull(5) ?: ""
                val flags = c.getOrNull(6) ?: ""
                val partes = ArrayList<String>()
                if (km.isNotEmpty()) partes.add("$km km")
                if (dur != null) {
                    partes.add(if (dur >= 60) "${dur / 60} h ${dur % 60} min" else "$dur min")
                }
                if (media.isNotEmpty()) {
                    partes.add("media " + (if (flags.contains('a')) "~" else "") + "$media km/h")
                }
                if (kwh.isNotEmpty()) partes.add(kwh.replace('.', ',') + " kWh/100")
                if (regen.isNotEmpty()) partes.add("regen " + regen.replace('.', ',') + " kWh")
                if (flags.contains('r')) partes.add("duracion desconocida")
                list.addItem(carRow(fecha, partes.joinToString(" · ")))
            }
            if ((page + 1) * pageSize < lineas.size) {
                list.addItem(carRow("Mas rutas", "Anteriores") {
                    screenManager.push(RutasScreen(carContext, page + 1))
                })
            }
        }
        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("Rutas").setHeaderAction(Action.BACK).build()
    }
}

/** Precio de la luz (PVPC), gasto y ultima carga: datos que Flutter ya
 * publicaba para el widget y el coche no mostraba. Solo full: no es
 * IoT ni POI, asi que no va en Play. */
class PreciosScreen(carContext: CarContext) : Screen(carContext) {
    init { refreshOnResume() }

    override fun onGetTemplate(): Template {
        val p = carPrefs(carContext)
        val list = ItemList.Builder()

        val ahora = p.d("pvpc_ahora")
        if (ahora.isNotEmpty()) {
            val nivel = p.d("pvpc_nivel")
            list.addItem(carRow("PVPC ahora",
                ahora.replace('.', ',') + " EUR/kWh" +
                    if (nivel.isNotEmpty()) " · $nivel" else ""))
            val hb = p.d("pvpc_hora_barata"); val pb = p.d("pvpc_precio_barato")
            val hc = p.d("pvpc_hora_cara"); val pc = p.d("pvpc_precio_caro")
            val manana = if (p.d("pvpc_barato_manana") == "1") " (manana)" else ""
            val horas = listOf(
                if (hb.isNotEmpty() && pb.isNotEmpty())
                    "barata ${hb}h$manana: " + pb.replace('.', ',') else "",
                if (hc.isNotEmpty() && pc.isNotEmpty())
                    "cara ${hc}h: " + pc.replace('.', ',') else ""
            ).filter { it.isNotEmpty() }.joinToString("\n")
            if (horas.isNotEmpty()) list.addItem(carRow("Horas PVPC", horas))
        }

        // Coste y gasto en UNA fila: con PVPC, ultima carga, mantenimiento
        // y Actualizar ya van 6; una fila mas reventaria el limite.
        val coste = p.d("cost_row")
        val gasto = p.d("gasto_anual_total")
        val costeGasto = listOf(
            coste,
            if (gasto.isNotEmpty())
                "Gasto del ano: " + gasto.replace('.', ',') + " EUR" else ""
        ).filter { it.isNotEmpty() }.joinToString("\n")
        if (costeGasto.isNotEmpty()) list.addItem(carRow("Coste y gasto", costeGasto))

        val ultima = p.d("lastCharge")
        if (ultima.isNotEmpty()) list.addItem(carRow("Ultima carga", ultima))

        val mant = p.d("mant_aviso")
        if (mant.isNotEmpty()) list.addItem(carRow("Mantenimiento", mant))

        list.addItem(carRow("Actualizar", carAgeText(p)) {
            CarRefresh.maybe(this, force = true)
        })

        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("Precios y gasto").setHeaderAction(Action.BACK).build()
    }
}
