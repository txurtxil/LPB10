package com.chiller3.mirrormobile.mirror

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.ComponentName
import android.content.Context
import android.graphics.Path
import android.provider.Settings
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import com.chiller3.mirrormobile.SessionLog

/** beta.84: inyeccion tactil en el movil desde la pantalla del coche.
 *  LMonitor original NO traia tactil; via estandar sin root: servicio de
 *  accesibilidad con dispatchGesture + acciones globales. El usuario lo
 *  activa una vez en Ajustes > Accesibilidad > LMB10 Espejo tactil. */
class MirrorTouchService : AccessibilityService() {
    companion object {
        private val TAG = MirrorTouchService::class.java.simpleName
        @Volatile var instance: MirrorTouchService? = null
            private set

        fun isEnabled(context: Context): Boolean {
            val expected = ComponentName(context, MirrorTouchService::class.java)
                .flattenToString()
            val enabled = Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
            ) ?: return false
            return enabled.split(':').any { it.equals(expected, ignoreCase = true) }
        }
    }

    override fun onServiceConnected() {
        instance = this
        SessionLog.record("touch service connected")
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    override fun onInterrupt() {}

    fun tap(x: Float, y: Float) {
        val path = Path().apply { moveTo(x, y) }
        dispatch(path, 0, 60)
    }

    fun swipe(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long = 250) {
        val path = Path().apply { moveTo(x1, y1); lineTo(x2, y2) }
        dispatch(path, 0, durationMs.coerceIn(50, 800))
    }

    fun pinch(cx: Float, cy: Float, scale: Float) {
        // Dos dedos simetricos alejandose/acercandose segun scaleFactor.
        val base = 180f
        val end = (base * scale).coerceIn(40f, 600f)
        val p1 = Path().apply { moveTo(cx - base, cy); lineTo(cx - end, cy) }
        val p2 = Path().apply { moveTo(cx + base, cy); lineTo(cx + end, cy) }
        try {
            dispatchGesture(
                GestureDescription.Builder()
                    .addStroke(GestureDescription.StrokeDescription(p1, 0, 250))
                    .addStroke(GestureDescription.StrokeDescription(p2, 0, 250))
                    .build(), null, null
            )
        } catch (e: Exception) { Log.w(TAG, "pinch failed", e) }
    }

    private fun dispatch(path: Path, start: Long, duration: Long) {
        try {
            dispatchGesture(
                GestureDescription.Builder()
                    .addStroke(GestureDescription.StrokeDescription(path, start, duration))
                    .build(), null, null
            )
        } catch (e: Exception) { Log.w(TAG, "gesture failed", e) }
    }

    fun back() = performGlobalAction(GLOBAL_ACTION_BACK)
    fun home() = performGlobalAction(GLOBAL_ACTION_HOME)
    fun recents() = performGlobalAction(GLOBAL_ACTION_RECENTS)
    fun notifications() = performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
}
