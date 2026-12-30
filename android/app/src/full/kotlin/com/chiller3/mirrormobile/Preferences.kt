/*
 * SPDX-FileCopyrightText: 2023-2024 Andrew Gunnerson
 * SPDX-License-Identifier: GPL-3.0-only
 */

package com.chiller3.mirrormobile

import android.content.Context
import android.content.SharedPreferences.OnSharedPreferenceChangeListener
import androidx.core.content.edit
import androidx.preference.PreferenceManager

class Preferences(context: Context) {
    companion object {
        // Keep in the same order as the helper functions below.
        const val PREF_DEBUG_MODE = "debug_mode"
        private const val PREF_AUTO_START = "auto_start"
        private const val PREF_WAKE_LOCK = "wake_lock"
        private const val PREF_SPEED_THRESHOLD = "speed_threshold"
        private const val PREF_LAST_SURFACE_INFO = "last_surface_info"
        private const val PREF_LAUNCHER_APPS = "launcher_apps"
        private const val PREF_STOP_ON_DISCONNECT = "stop_on_disconnect"
        private const val PREF_WIDTH_OFFSET = "width_offset"
        private const val PREF_HEIGHT_OFFSET = "height_offset"
        private const val PREF_FORCE_HORIZONTAL = "force_horizontal"
        const val PREF_TOUCH_ENABLED = "touch_enabled_v86" // beta.86: apagado por defecto
        private const val PREF_PHONE_BLACKOUT = "phone_blackout"
        private const val PREF_BLACKOUT_OVERLAY_EXP = "blackout_overlay_exp_v88"
        private const val PREF_MEDIA_BUTTONS = "media_buttons"
        private const val PREF_SAVED_BRIGHTNESS = "saved_brightness"
        private const val PREF_SAVED_BRIGHTNESS_MODE = "saved_brightness_mode"

        // Presets del umbral de velocidad (m/s), se ciclan al tocar la preferencia.
        // 0.001f es el valor original de upstream; se mantiene como preset[0] para que
        // el comportamiento no cambie salvo que el usuario elija otro explícitamente.
        val SPEED_THRESHOLD_PRESETS = floatArrayOf(0.001f, 0.5f, 1.0f, 1.5f, 2.0f)

        // Presets del offset de pixeles (ancho/alto), se ciclan al tocar la preferencia.
        // Valores de partida sin validar contra la resolucion real del B10 -- ajustar
        // cuando se sepa que tamano de superficie da el coche de verdad.
        val PIXEL_OFFSET_PRESETS = intArrayOf(0, 8, -8, 16, -16, 32, -32, 64, -64)
    }

    private val prefs = PreferenceManager.getDefaultSharedPreferences(context)

    fun registerListener(listener: OnSharedPreferenceChangeListener) {
        prefs.registerOnSharedPreferenceChangeListener(listener)
    }

    fun unregisterListener(listener: OnSharedPreferenceChangeListener) {
        prefs.unregisterOnSharedPreferenceChangeListener(listener)
    }

    var isDebugMode: Boolean
        get() = prefs.getBoolean(PREF_DEBUG_MODE, false)
        set(enabled) = prefs.edit { putBoolean(PREF_DEBUG_MODE, enabled) }

    var autoStart: Boolean
        get() = prefs.getBoolean(PREF_AUTO_START, true)
        set(enabled) = prefs.edit { putBoolean(PREF_AUTO_START, enabled) }

    var wakeLock: Boolean
        get() = prefs.getBoolean(PREF_WAKE_LOCK, true)
        set(enabled) = prefs.edit { putBoolean(PREF_WAKE_LOCK, enabled) }

    var speedThreshold: Float
        get() = prefs.getFloat(PREF_SPEED_THRESHOLD, SPEED_THRESHOLD_PRESETS[0])
        set(value) = prefs.edit { putFloat(PREF_SPEED_THRESHOLD, value) }

    var lastSurfaceInfo: String
        get() = prefs.getString(PREF_LAST_SURFACE_INFO, "") ?: ""
        set(value) = prefs.edit { putString(PREF_LAST_SURFACE_INFO, value) }

    var launcherApps: Set<String>
        get() = prefs.getStringSet(PREF_LAUNCHER_APPS, emptySet()) ?: emptySet()
        set(value) = prefs.edit { putStringSet(PREF_LAUNCHER_APPS, value) }

    // true (default, comportamiento original): al desconectar de Android Auto se
    // libera el permiso de MediaProjection por completo.
    // false: se mantiene la sesion de captura viva en segundo plano para reanudar
    // sin volver a pedir permiso al reconectar -- coste: notificacion persistente
    // y wakelock activos mientras el coche este desconectado.
    var stopOnDisconnect: Boolean
        get() = prefs.getBoolean(PREF_STOP_ON_DISCONNECT, true)
        set(enabled) = prefs.edit { putBoolean(PREF_STOP_ON_DISCONNECT, enabled) }

    // Ajuste manual en pixeles del tamano pedido a createVirtualDisplay().
    // Positivo encoge (recupera un borde cortado), negativo expande (rellena
    // una franja negra). 0 = sin ajuste, comportamiento original.
    var widthOffset: Int
        get() = prefs.getInt(PREF_WIDTH_OFFSET, 0)
        set(value) = prefs.edit { putInt(PREF_WIDTH_OFFSET, value) }

    var heightOffset: Int
        get() = prefs.getInt(PREF_HEIGHT_OFFSET, 0)
        set(value) = prefs.edit { putInt(PREF_HEIGHT_OFFSET, value) }

    // Solo recuerda la ultima eleccion del usuario -- forzar/restaurar de verdad
    // ocurre en SettingsScreen al cambiar este valor.
    var touchEnabled: Boolean
        get() = prefs.getBoolean(PREF_TOUCH_ENABLED, false)
        set(enabled) = prefs.edit { putBoolean(PREF_TOUCH_ENABLED, enabled) }

    // beta.88: movil oscuro mientras captura = brillo minimo del sistema
    // (beta.87 capa FLAG_SECURE se replicaba en negro en el coche: una
    // ventana segura se captura EN NEGRO, no se excluye revelando debajo).
    var phoneBlackout: Boolean
        get() = prefs.getBoolean(PREF_PHONE_BLACKOUT, true)
        set(enabled) = prefs.edit { putBoolean(PREF_PHONE_BLACKOUT, enabled) }

    // beta.87: media session propia para botones del volante en marcha
    // (pausa/siguiente/anterior). Si interfiriera con la app que suena,
    // se apaga aqui y el volante sigue yendo a esa app.
    // beta.88: overlay negro solo experimental, APAGADO por defecto. En el
    // Fold6/Android 17 de Juan Carlos la capa se replica en el mirror.
    var blackoutOverlayExperimental: Boolean
        get() = prefs.getBoolean(PREF_BLACKOUT_OVERLAY_EXP, false)
        set(enabled) = prefs.edit { putBoolean(PREF_BLACKOUT_OVERLAY_EXP, enabled) }

    var mediaButtons: Boolean
        get() = prefs.getBoolean(PREF_MEDIA_BUTTONS, true)
        set(enabled) = prefs.edit { putBoolean(PREF_MEDIA_BUTTONS, enabled) }

    // Brillo guardado antes de atenuar (via principal beta.88);
    // -1 = nada guardado. Se restaura al parar el espejo.
    var savedBrightness: Int
        get() = prefs.getInt(PREF_SAVED_BRIGHTNESS, -1)
        set(value) = prefs.edit { putInt(PREF_SAVED_BRIGHTNESS, value) }

    var savedBrightnessMode: Int
        get() = prefs.getInt(PREF_SAVED_BRIGHTNESS_MODE, -1)
        set(value) = prefs.edit { putInt(PREF_SAVED_BRIGHTNESS_MODE, value) }

    var forceHorizontal: Boolean
        get() = prefs.getBoolean(PREF_FORCE_HORIZONTAL, false)
        set(enabled) = prefs.edit { putBoolean(PREF_FORCE_HORIZONTAL, enabled) }
}
