package com.chiller3.mirrormobile.mirror

import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import com.chiller3.mirrormobile.Preferences

/**
 * beta.88: movil oscuro mientras el espejo captura, para no duplicar
 * coche + movil. Correccion de beta.87 tras prueba real en Fold6/B10:
 * la capa negra FLAG_SECURE SE REPLICABA en el mirror del coche.
 * Precedente Android: una ventana segura no se excluye de MediaProjection
 * revelando lo de debajo; la capa segura se compone EN NEGRO en la captura
 * (screenshots/grabacion/compartir: rectangulo negro). La premisa de
 * beta.87 era falsa.
 *
 * Via principal (defecto): brillo del sistema al minimo. El brillo es del
 * panel, la captura es del framebuffer: el coche sigue viendo la app con
 * su brillo normal y el movil queda casi negro. Guarda brillo y modo y
 * los restaura al parar. Requiere WRITE_SETTINGS concedido
 * (Ajustes > Espejo LMonitor > Permitir brillo minimo). Sin ese permiso
 * el movil queda encendido: NO se cae al overlay, porque eso pondria el
 * coche en negro.
 *
 * Overlay negro: solo experimental y apagado por defecto
 * (blackoutOverlayExperimental). Puede replicarse en el mirror.
 *
 * Nunca debe tumbar el espejo: todo va en try/catch.
 */
object PhoneBlackout {
    private val TAG = PhoneBlackout::class.java.simpleName
    private const val WAKE_MS = 10_000L

    private var view: View? = null
    private var dimmed = false
    private val handler = Handler(Looper.getMainLooper())
    private var wakeRunnable: Runnable? = null

    val isActive: Boolean get() = view != null || dimmed

    fun canOverlay(context: Context): Boolean = Settings.canDrawOverlays(context)

    fun canWriteSettings(context: Context): Boolean =
        Settings.System.canWrite(context)

    fun start(context: Context) {
        if (isActive) return
        val prefs = Preferences(context)
        if (!prefs.phoneBlackout) return
        try {
            if (prefs.blackoutOverlayExperimental && canOverlay(context)) {
                // Experimental apagado por defecto: puede replicarse en
                // el mirror (probado en Fold6 beta.87).
                showOverlay(context, prefs)
            } else {
                dimBrightness(context, prefs)
            }
        } catch (e: Exception) {
            Log.w(TAG, "blackout start failed, mirror continues", e)
            view = null
            dimmed = false
        }
    }

    fun stop(context: Context) {
        wakeRunnable?.let { handler.removeCallbacks(it) }
        wakeRunnable = null
        try {
            view?.let {
                context.getSystemService(WindowManager::class.java)?.removeView(it)
            }
        } catch (e: Exception) {
            Log.w(TAG, "blackout overlay remove failed", e)
        }
        view = null
        if (dimmed) {
            restoreBrightness(context, Preferences(context))
            dimmed = false
        }
    }

    private fun showOverlay(context: Context, prefs: Preferences) {
        val wm = context.getSystemService(WindowManager::class.java) ?: return
        val v = View(context).apply { setBackgroundColor(Color.BLACK) }
        var flags = WindowManager.LayoutParams.FLAG_SECURE or
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
        if (prefs.touchEnabled) {
            // Los gestos del coche (accesibilidad) no deben chocar con la capa.
            flags = flags or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
        }
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            flags,
            PixelFormat.OPAQUE,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            // Brillo minimo solo para esta ventana: OLED en negro + minimo.
            screenBrightness = 0.01f
        }
        v.setOnTouchListener { _, event ->
            if (event.actionMasked == MotionEvent.ACTION_DOWN) {
                wakeTemporarily(v)
            }
            true
        }
        wm.addView(v, params)
        view = v
        Log.i(TAG, "phone blackout EXPERIMENTAL overlay on (may replicate in mirror)")
    }

    private fun wakeTemporarily(v: View) {
        v.visibility = View.GONE
        wakeRunnable?.let { handler.removeCallbacks(it) }
        val r = Runnable {
            if (view === v) v.visibility = View.VISIBLE
        }
        wakeRunnable = r
        handler.postDelayed(r, WAKE_MS)
    }

    private fun dimBrightness(context: Context, prefs: Preferences) {
        if (!Settings.System.canWrite(context)) {
            Log.w(TAG, "blackout: no WRITE_SETTINGS; phone stays lit " +
                "(grant Permitir brillo minimo in Espejo ajustes)")
            return
        }
        val resolver = context.contentResolver
        if (prefs.savedBrightness < 0) {
            prefs.savedBrightness = Settings.System.getInt(
                resolver, Settings.System.SCREEN_BRIGHTNESS, 128)
            prefs.savedBrightnessMode = Settings.System.getInt(
                resolver, Settings.System.SCREEN_BRIGHTNESS_MODE,
                Settings.System.SCREEN_BRIGHTNESS_MODE_MANUAL)
        }
        Settings.System.putInt(resolver, Settings.System.SCREEN_BRIGHTNESS_MODE,
            Settings.System.SCREEN_BRIGHTNESS_MODE_MANUAL)
        Settings.System.putInt(resolver, Settings.System.SCREEN_BRIGHTNESS, 1)
        dimmed = true
        Log.i(TAG, "phone dark: system brightness minimum (capture unaffected)")
    }

    private fun restoreBrightness(context: Context, prefs: Preferences) {
        try {
            if (!Settings.System.canWrite(context)) return
            val resolver = context.contentResolver
            if (prefs.savedBrightness >= 0) {
                Settings.System.putInt(resolver,
                    Settings.System.SCREEN_BRIGHTNESS, prefs.savedBrightness)
            }
            if (prefs.savedBrightnessMode >= 0) {
                Settings.System.putInt(resolver,
                    Settings.System.SCREEN_BRIGHTNESS_MODE, prefs.savedBrightnessMode)
            }
            prefs.savedBrightness = -1
            prefs.savedBrightnessMode = -1
        } catch (e: Exception) {
            Log.w(TAG, "blackout brightness restore failed", e)
        }
    }
}
