package com.txurtxil.lpb10
import com.txurtxil.lpb10.BuildConfig

import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarIcon
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.Template
import androidx.core.graphics.drawable.IconCompat

/** Raiz full (sin Play): menu completo paginado, maximo 6 filas por
 * pantalla. beta.76: refresco al abrir/volver y antiguedad del dato en
 * el titulo; todo lo demas cuelga de "Mas" en dos paginas. */
class CarMainScreen(carContext: CarContext) : Screen(carContext) {

    init { refreshOnResume() }

    private fun icon(res: Int): CarIcon =
        CarIcon.Builder(IconCompat.createWithResource(carContext, res)).build()

    override fun onGetTemplate(): Template {
        val prefs = carPrefs(carContext)
        val soc = prefs.d("soc")
        val range = prefs.d("range")
        val realRange = prefs.d("realRange")
        val locked = prefs.d("locked")
        val charging = prefs.d("charging")

        val socText = if (soc.isNotEmpty()) "$soc %" else "-- %"
        val rangeText = when {
            range.isNotEmpty() && realRange.isNotEmpty() ->
                "$range km / real ~$realRange km"
            range.isNotEmpty() -> "$range km"
            else -> "-- km"
        }
        val estado = when (locked) {
            "1" -> "Cerrado"; "0" -> "Abierto"; else -> "Desconocido"
        }
        val estadoLinea = if (charging == "1") "$estado / Cargando" else estado
        val exterior = prefs.d("wx_temp")
            .let { if (it.isEmpty()) "" else " · ext. " + it.replace('.', ',') + " C" }

        val list = ItemList.Builder()
        list.addItem(carRow("Conduccion",
            "Velocidad, media, maxima, altitud y clima") {
            screenManager.push(DriveScreen(carContext))
        })
        val bateria = androidx.car.app.model.Row.Builder()
            .setTitle("Bateria  $socText")
            .addText("$rangeText  ·  $estadoLinea$exterior")
            .setImage(icon(R.drawable.ic_car_battery))
            .setBrowsable(true)
            .setOnClickListener { screenManager.push(BatteryScreen(carContext)) }
            .build()
        list.addItem(bateria)
        list.addItem(carRow("Consumo", "Ciclo, 7 dias, grafica y totales") {
            screenManager.push(ConsumoScreen(carContext))
        })
        list.addItem(carRow("Acciones rapidas",
            "Cerrar, abrir, clima, ventanillas, maletero...") {
            screenManager.push(QuickActionsScreen(carContext))
        })
        list.addItem(carRow("Cargadores cerca",
            "Puntos de carga, buscar destino y navegacion") {
            screenManager.push(ChargersScreen(carContext))
        })
        list.addItem(carRow("Mas",
            "Estado, rutas, ambiente, ruedas, rutinas, precios") {
            screenManager.push(CarMoreScreen(carContext))
        })

        return ListTemplate.Builder()
            .setSingleList(list.build())
            .setTitle("LMB10 v" + BuildConfig.VERSION_NAME + " · " + carAgeText(prefs))
            .setHeaderAction(Action.APP_ICON)
            .build()
    }
}

/** Segunda pagina del menu full (6 filas). */
class CarMoreScreen(carContext: CarContext) : Screen(carContext) {
    init { refreshOnResume() }

    override fun onGetTemplate(): Template {
        val p = carPrefs(carContext)
        val list = ItemList.Builder()
        list.addItem(carRow("Estado del coche",
            "Cierre, ventanillas, clima, centinela, odometro") {
            screenManager.push(EstadoScreen(carContext))
        })
        list.addItem(carRow("Rutas", "Distancia, duracion y velocidad media") {
            screenManager.push(RutasScreen(carContext))
        })
        list.addItem(carRow("Ambiente",
            "Clima local, barometro y temperaturas") {
            screenManager.push(AmbienteScreen(carContext))
        })
        list.addItem(carRow("Ruedas", "Presion de las 4 ruedas") {
            screenManager.push(TiresScreen(carContext))
        })
        list.addItem(carRow("Rutinas", "Ejecutar rutinas guardadas") {
            screenManager.push(RoutinesScreen(carContext))
        })
        list.addItem(carRow("Mas", "Grafica de consumo y precios") {
            screenManager.push(CarMore2Screen(carContext))
        })
        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("Mas · " + carAgeText(p)).setHeaderAction(Action.BACK).build()
    }
}

/** Tercera pagina: lo que no cabia sin pasar de 6 filas. */
class CarMore2Screen(carContext: CarContext) : Screen(carContext) {
    init { refreshOnResume() }

    override fun onGetTemplate(): Template {
        val p = carPrefs(carContext)
        val list = ItemList.Builder()
        list.addItem(carRow("Grafica de consumo", "Por dia, semana o mes") {
            screenManager.push(ConsumoChartScreen(carContext))
        })
        list.addItem(carRow("Precios y gasto",
            "PVPC, coste de carga, ultima carga") {
            screenManager.push(PreciosScreen(carContext))
        })
        list.addItem(carRow("Actualizar estado", carAgeText(p)) {
            CarRefresh.maybe(this, force = true)
        })
        return ListTemplate.Builder().setSingleList(list.build())
            .setTitle("Mas").setHeaderAction(Action.BACK).build()
    }
}
