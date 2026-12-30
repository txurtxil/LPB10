package com.chiller3.mirrormobile.mirror

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.os.Bundle
import android.net.Uri
import android.provider.Settings
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView
import com.chiller3.mirrormobile.Preferences
import com.chiller3.mirrormobile.extension.queryLauncherApps

/** beta.84: ajustes del espejo en el movil (equivalente a SettingsScreen de
 *  LMonitor original, que la integracion no trajo). Sin Compose: vistas. */
class MirrorSettingsActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val prefs = Preferences(this)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(48, 48, 48, 48)
        }
        fun title(t: String) = TextView(this).apply {
            text = t; textSize = 20f; setPadding(0, 32, 0, 8)
        }
        fun switch(label: String, get: () -> Boolean, set: (Boolean) -> Unit) =
            Switch(this).apply {
                text = label; isChecked = get(); textSize = 16f
                setOnCheckedChangeListener { _, v -> set(v) }
            }
        root.addView(TextView(this).apply {
            text = "LMB10 Espejo · ajustes"; textSize = 24f
        })
        root.addView(TextView(this).apply {
            text = "Precaucion: activa el espejo solo parado. En marcha no se " +
                "puede iniciar; si ya estaba activo, la pantalla del coche " +
                "no debe distraerte de la conduccion."
            setPadding(0, 16, 0, 16)
        })
        root.addView(title("Tactil desde el coche"))
        val touchState = TextView(this)
        fun refreshTouch() {
            touchState.text = if (MirrorTouchService.isEnabled(this))
                "Servicio tactil: ACTIVADO. Toca y desliza en la pantalla del coche."
            else
                "Servicio tactil: DESACTIVADO. Sin el solo se ve el video."
        }
        refreshTouch()
        root.addView(touchState)
        root.addView(Button(this).apply {
            text = "Activar tactil (Accesibilidad)"
            setOnClickListener {
                startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            }
        })
        root.addView(switch("Control tactil activado",
            { prefs.touchEnabled }, { prefs.touchEnabled = it }))
        root.addView(title("Pantalla del movil oscura"))
        root.addView(switch("Movil oscuro mientras captura (brillo minimo)",
            { prefs.phoneBlackout }, { prefs.phoneBlackout = it }))
        val blackoutState = TextView(this)
        blackoutState.text = if (PhoneBlackout.canWriteSettings(this))
            "Brillo minimo: permiso CONCEDIDO. Al capturar, el movil baja " +
                "al brillo minimo y el coche sigue viendo la app normal; " +
                "al parar el espejo se restaura tu brillo."
        else
            "Brillo minimo: falta permiso de modificar ajustes del " +
                "sistema. Sin el, el movil queda encendido mientras " +
                "captura (la capa negra de beta.87 se replicaba en el " +
                "coche y ya no se usa por defecto)."
        root.addView(blackoutState)
        root.addView(Button(this).apply {
            text = "Permitir brillo minimo (ajustes del sistema)"
            setOnClickListener {
                startActivity(Intent(
                    Settings.ACTION_MANAGE_WRITE_SETTINGS,
                    Uri.parse("package:" + packageName)))
            }
        })
        root.addView(switch(
            "Experimental: capa negra overlay (puede replicarse en el coche)",
            { prefs.blackoutOverlayExperimental },
            { prefs.blackoutOverlayExperimental = it }))
        root.addView(Button(this).apply {
            text = "Permitir overlay experimental"
            setOnClickListener {
                startActivity(Intent(
                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:" + packageName)))
            }
        })
        root.addView(title("En marcha sin tocar pantalla"))
        root.addView(switch("Botones del volante (media session)",
            { prefs.mediaButtons }, { prefs.mediaButtons = it }))
        root.addView(TextView(this).apply {
            text = "Volante: pausa/reanudar, siguiente, anterior y volumen " +
                "controlan la app que suena. Voz: Ok Google, pausa / " +
                "siguiente / anterior / sube el volumen. Encadenado: " +
                "prepara la lista parado y deja el autoplay de la app; " +
                "en marcha solo volante o voz, sin tocar la pantalla. " +
                "Si el volante dejara de responder a la app, apaga el " +
                "interruptor de arriba."
            setPadding(0, 8, 0, 8)
        })
        root.addView(title("Comportamiento"))
        root.addView(switch("Inicio automatico al conectar parado",
            { prefs.autoStart }, { prefs.autoStart = it }))
        root.addView(switch("Mantener pantalla despierta (wake lock)",
            { prefs.wakeLock }, { prefs.wakeLock = it }))
        root.addView(switch("Forzar horizontal en el movil",
            { prefs.forceHorizontal }, { prefs.forceHorizontal = it }))
        root.addView(switch("Parar captura al desconectar del coche",
            { prefs.stopOnDisconnect }, { prefs.stopOnDisconnect = it }))
        root.addView(title("Launcher en el coche"))
        root.addView(Button(this).apply {
            text = "Elegir apps del launcher"
            setOnClickListener {
                val apps = queryLauncherApps()
                val labels = apps.map { it.label }.toTypedArray()
                val checked = apps.map { it.packageName in prefs.launcherApps }
                    .toBooleanArray()
                AlertDialog.Builder(this@MirrorSettingsActivity)
                    .setTitle("Apps en pantalla del coche")
                    .setMultiChoiceItems(labels, checked) { _, i, v ->
                        checked[i] = v
                    }
                    .setPositiveButton("Guardar") { _, _ ->
                        prefs.launcherApps = apps.filterIndexed { i, _ -> checked[i] }
                            .map { it.packageName }.toSet()
                    }
                    .setNegativeButton("Cancelar", null)
                    .show()
            }
        })
        root.addView(title("Diagnostico"))
        root.addView(TextView(this).apply {
            text = "Ultima superficie del coche: " +
                prefs.lastSurfaceInfo.ifEmpty { "sin datos" }
        })
        setContentView(ScrollView(this).apply { addView(root) })
    }

}
