package com.chiller3.mirrormobile.mirror

import android.content.Intent
import android.media.AudioManager
import android.provider.Settings
import android.view.KeyEvent
import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.CarIcon
import androidx.car.app.model.GridItem
import androidx.car.app.model.GridTemplate
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.car.app.model.Toggle
import androidx.core.graphics.drawable.IconCompat
import com.chiller3.mirrormobile.Preferences
import com.chiller3.mirrormobile.extension.queryLauncherApps

/** beta.84: launcher de apps en pantalla del coche (LMonitor original lo
 *  tenia en el movil; aqui se abre la app elegida en el movil y se ve en
 *  el espejo). Solo apps elegidas en ajustes del movil. */
class MirrorLauncherScreen(carContext: CarContext) : Screen(carContext) {
    override fun onGetTemplate(): Template {
        val prefs = Preferences(carContext)
        val apps = carContext.queryLauncherApps()
            .filter { it.packageName in prefs.launcherApps }
            .take(6) // beta.86: limite host 6
        val list = ItemList.Builder()
        if (apps.isEmpty()) {
            list.addItem(Row.Builder()
                .setTitle("Sin apps elegidas")
                .addText("Elige apps en el movil: LMB10 Espejo ajustes > Launcher")
                .build())
            return ListTemplate.Builder()
                .setTitle("Apps")
                .setHeaderAction(Action.BACK)
                .setSingleList(list.build())
                .build()
        }
        apps.forEach { app ->
            list.addItem(GridItem.Builder()
                .setTitle(app.label)
                .setImage(CarIcon.Builder(
                    IconCompat.createWithBitmap(
                        android.graphics.Bitmap.createBitmap(96, 96,
                            android.graphics.Bitmap.Config.ARGB_8888).also { bmp ->
                            val canvas = android.graphics.Canvas(bmp)
                            app.icon.setBounds(0, 0, 96, 96)
                            app.icon.draw(canvas)
                        })
                ).build())
                .setOnClickListener {
                    val intent = carContext.packageManager
                        .getLaunchIntentForPackage(app.packageName)
                    intent?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    if (intent != null) carContext.startActivity(intent)
                    screenManager.pop()
                }
                .build())
        }
        return GridTemplate.Builder()
            .setTitle("Apps")
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }
}

/** beta.84: ajustes del espejo desde la pantalla del coche. */
class MirrorCarSettingsScreen(carContext: CarContext) : Screen(carContext) {
    override fun onGetTemplate(): Template {
        val prefs = Preferences(carContext)
        val touchOk = MirrorTouchService.isEnabled(carContext)
        fun toggleRow(title: String, desc: String, get: () -> Boolean,
                      set: (Boolean) -> Unit): Row =
            Row.Builder().setTitle(title).addText(desc)
                .setToggle(Toggle.Builder { v -> set(v); invalidate() }
                    .setChecked(get()).build())
                .build()
        val list = ItemList.Builder()
            .addItem(Row.Builder()
                .setTitle(if (touchOk) "Tactil: activado" else "Tactil: falta permiso")
                .addText(if (touchOk) "Toca y desliza sobre el espejo"
                    else "En el movil: Ajustes > Accesibilidad > LMB10 Espejo tactil")
                .setOnClickListener {
                    if (!touchOk) {
                        val i = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        carContext.startActivity(i)
                    }
                }
                .build())
            .addItem(toggleRow("Control tactil", "Tap, deslizar y pellizco",
                { prefs.touchEnabled }, { prefs.touchEnabled = it }))
            .addItem(toggleRow("Inicio automatico", "Al conectar, parado",
                { prefs.autoStart }, { prefs.autoStart = it }))
            .addItem(toggleRow("Movil en negro", "Pantalla del movil apagada al capturar",
                { prefs.phoneBlackout }, { prefs.phoneBlackout = it }))
            .addItem(Row.Builder().setTitle("Apps")
                .addText("Launcher del espejo")
                .setOnClickListener {
                    screenManager.push(MirrorLauncherScreen(carContext))
                }.build())
            .addItem(Row.Builder().setTitle("Mas ajustes")
                .addText("Media, horizontal, desconexion")
                .setOnClickListener {
                    screenManager.push(MirrorCarMoreSettingsScreen(carContext))
                }.build())
        return ListTemplate.Builder()
            .setTitle("Espejo · ajustes")
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }

    private fun volume(dir: Int) {
        val am = carContext.getSystemService(AudioManager::class.java)
        am?.adjustStreamVolume(AudioManager.STREAM_MUSIC,
            if (dir > 0) AudioManager.ADJUST_RAISE else AudioManager.ADJUST_LOWER,
            AudioManager.FLAG_SHOW_UI)
    }
}

/** beta.86: segunda pagina de ajustes (host: max 6 filas por lista). */
class MirrorCarMoreSettingsScreen(carContext: CarContext) : Screen(carContext) {
    override fun onGetTemplate(): Template {
        val prefs = Preferences(carContext)
        fun toggleRow(title: String, desc: String, get: () -> Boolean,
                      set: (Boolean) -> Unit): Row =
            Row.Builder().setTitle(title).addText(desc)
                .setToggle(Toggle.Builder { v -> set(v); invalidate() }
                    .setChecked(get()).build())
                .build()
        // beta.87: 6 filas exactas. Media (parado; en marcha volante/voz),
        // volumen lo hace el volante, fuera filas de volumen.
        val list = ItemList.Builder()
            .addItem(Row.Builder().setTitle("Pausa / Reanudar")
                .addText("App que suena")
                .setOnClickListener {
                    MediaButtons.dispatch(carContext,
                        KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
                }.build())
            .addItem(Row.Builder().setTitle("Siguiente")
                .addText("App que suena")
                .setOnClickListener {
                    MediaButtons.dispatch(carContext,
                        KeyEvent.KEYCODE_MEDIA_NEXT)
                }.build())
            .addItem(Row.Builder().setTitle("Anterior")
                .addText("App que suena")
                .setOnClickListener {
                    MediaButtons.dispatch(carContext,
                        KeyEvent.KEYCODE_MEDIA_PREVIOUS)
                }.build())
            .addItem(toggleRow("Pantalla despierta", "Wake lock en el movil",
                { prefs.wakeLock }, { prefs.wakeLock = it }))
            .addItem(toggleRow("Forzar horizontal", "Rotacion del movil",
                { prefs.forceHorizontal }, { prefs.forceHorizontal = it }))
            .addItem(toggleRow("Parar al desconectar", "Libera la captura",
                { prefs.stopOnDisconnect }, { prefs.stopOnDisconnect = it }))
        return ListTemplate.Builder()
            .setTitle("Espejo · mas ajustes")
            .setHeaderAction(Action.BACK)
            .setSingleList(list.build())
            .build()
    }

    private fun volume(dir: Int) {
        val am = carContext.getSystemService(AudioManager::class.java)
        am?.adjustStreamVolume(AudioManager.STREAM_MUSIC,
            if (dir > 0) AudioManager.ADJUST_RAISE else AudioManager.ADJUST_LOWER,
            AudioManager.FLAG_SHOW_UI)
    }
}
