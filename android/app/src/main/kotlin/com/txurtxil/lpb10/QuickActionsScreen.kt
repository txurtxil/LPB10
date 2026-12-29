package com.txurtxil.lpb10

import android.os.Handler
import android.os.Looper
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarIcon
import androidx.car.app.model.GridItem
import androidx.car.app.model.GridTemplate
import androidx.car.app.model.ItemList
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Template
import androidx.core.graphics.drawable.IconCompat

class QuickActionsScreen(carContext: CarContext, private val page: Int = 0) : Screen(carContext) {

    private data class QA(
        val action: String,
        val label: String,
        val icon: Int,
        val confirm: Boolean = false
    )

    // Acciones utiles en el coche. Iconos: reutilizamos los vectoriales que hay.
    // beta.76: TODAS las acciones que carQuickAction ya sabe ejecutar,
    // paginadas de 5 en 5 + "Mas". Las que abren el coche confirman.
    private val actions = listOf(
        QA("lock", "Cerrar", R.drawable.ic_qa_lock),
        QA("unlock", "Abrir", R.drawable.ic_qa_unlock, confirm = true),
        QA("heat", "Calor", R.drawable.ic_qa_heat),
        QA("cool", "Frio", R.drawable.ic_qa_cool),
        QA("ac_off", "Apagar clima", R.drawable.ic_car_climate),
        QA("defrost", "Desempanar", R.drawable.ic_qa_defrost),
        QA("windows_close", "Cerrar ventanillas", R.drawable.ic_car_climate),
        QA("windows_20", "Ventanillas 20 %", R.drawable.ic_car_climate, confirm = true),
        QA("windows_50", "Ventanillas 50 %", R.drawable.ic_car_climate, confirm = true),
        QA("windows_open", "Abrir ventanillas", R.drawable.ic_car_climate, confirm = true),
        QA("trunk", "Maletero", R.drawable.ic_qa_trunk, confirm = true),
        QA("trunk_close", "Cerrar maletero", R.drawable.ic_qa_trunk_close),
        QA("sentry_on", "Centinela ON", R.drawable.ic_qa_sentry),
        QA("sentry_off", "Centinela OFF", R.drawable.ic_qa_sentry),
        QA("preheat", "Precalentar", R.drawable.ic_qa_preheat),
        QA("preheat_off", "Precalentar OFF", R.drawable.ic_qa_preheat),
        QA("wheel_heat", "Volante calef.", R.drawable.ic_qa_wheel),
        QA("find", "Buscar coche", R.drawable.ic_qa_find),
        QA("sunshade_open", "Abrir persiana", R.drawable.ic_car_climate),
        QA("sunshade_close", "Cerrar persiana", R.drawable.ic_car_climate),
        QA("charger_unlock", "Liberar cargador", R.drawable.ic_qa_charger, confirm = true),
        QA("closeall", "Cerrar todo", R.drawable.ic_qa_lock),
        QA("openall", "Abrir todo", R.drawable.ic_qa_unlock, confirm = true)
    )

    private fun icon(res: Int): CarIcon =
        CarIcon.Builder(IconCompat.createWithResource(carContext, res)).build()

    override fun onGetTemplate(): Template {
        val list = ItemList.Builder()
        val pageSize = 5
        val from = page * pageSize
        for (qa in actions.drop(from).take(pageSize)) {
            list.addItem(
                GridItem.Builder()
                    .setTitle(qa.label)
                    .setImage(icon(qa.icon))
                    .setOnClickListener { fire(qa) }
                    .build()
            )
        }
        if (from + pageSize < actions.size) {
            list.addItem(GridItem.Builder().setTitle("Mas acciones")
                .setOnClickListener { screenManager.push(QuickActionsScreen(carContext, page + 1)) }
                .build())
        }
        return GridTemplate.Builder()
            .setSingleList(list.build())
            .setTitle("Acciones rapidas")
            .setHeaderAction(Action.BACK)
            .build()
    }

    // Las acciones con confirm = true pasan por una pantalla intermedia.
    // Motivo: "Abrir" esta pegada a "Cerrar" en la parrilla y fire() enviaba el
    // comando al instante, sin red de seguridad. Un dedo que resbala en un
    // bache y el coche queda desbloqueado en marcha. Igual con el maletero.
    private fun fire(qa: QA) {
        if (qa.confirm) {
            screenManager.push(ConfirmScreen(carContext, qa.label) { send(qa) })
        } else {
            send(qa)
        }
    }

    private fun send(qa: QA) {
        CarToast.makeText(carContext, "Enviando: " + qa.label, CarToast.LENGTH_SHORT).show()
        CarLog.log(carContext, "QUICK", "accion " + qa.action)
        CarBridge.invoke("quickAction", mapOf("action" to qa.action)) { ok ->
            Handler(Looper.getMainLooper()).post {
                val msg = if (ok) qa.label + ": hecho" else qa.label + ": fallo"
                CarToast.makeText(carContext, msg, CarToast.LENGTH_LONG).show()
            }
        }
    }

    private class ConfirmScreen(
        carContext: CarContext,
        private val label: String,
        private val onOk: () -> Unit
    ) : Screen(carContext) {
        override fun onGetTemplate(): Template {
            return MessageTemplate.Builder(label + "?")
                .setTitle("Confirmar accion")
                .setHeaderAction(Action.BACK)
                .addAction(
                    Action.Builder()
                        .setTitle("Confirmar")
                        .setOnClickListener {
                            CarLog.log(carContext, "QUICK", "confirmado " + label)
                            screenManager.pop()
                            onOk()
                        }
                        .build()
                )
                .addAction(
                    Action.Builder()
                        .setTitle("Cancelar")
                        .setOnClickListener {
                            CarLog.log(carContext, "QUICK", "cancelado " + label)
                            screenManager.pop()
                        }
                        .build()
                )
                .build()
        }
    }
}
