/*
 * SPDX-FileCopyrightText: 2024-2026 Andrew Gunnerson
 * SPDX-License-Identifier: GPL-3.0-only
 */

package com.chiller3.mirrormobile.mirror

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.SharedPreferences
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import androidx.car.app.AppManager
import androidx.car.app.CarContext
import androidx.car.app.HostException
import androidx.car.app.Screen
import androidx.car.app.SurfaceCallback
import androidx.car.app.SurfaceContainer
import androidx.car.app.annotations.ExperimentalCarApi
import androidx.car.app.hardware.CarHardwareManager
import androidx.car.app.hardware.common.CarValue
import androidx.car.app.hardware.common.OnCarDataAvailableListener
import androidx.car.app.hardware.info.Speed
import androidx.car.app.model.Action
import androidx.car.app.model.ActionStrip
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Template
import androidx.car.app.navigation.model.MapWithContentTemplate
import androidx.car.app.navigation.model.NavigationTemplate
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import com.chiller3.mirrormobile.Permissions
import com.chiller3.mirrormobile.Preferences
import com.chiller3.mirrormobile.SessionLog
import com.chiller3.mirrormobile.extension.canWriteSystemSettings
import com.chiller3.mirrormobile.extension.forceLandscapeRotation
import com.txurtxil.lpb10.BuildConfig
import com.txurtxil.lpb10.R
import android.view.WindowManager
import kotlin.math.abs

class DisplayScreen(carContext: CarContext) : Screen(carContext), DefaultLifecycleObserver,
    SharedPreferences.OnSharedPreferenceChangeListener, ServiceConnection, CaptureService.Listener,
    SurfaceCallback, OnCarDataAvailableListener<Speed> {
    companion object {
        private val TAG = DisplayScreen::class.java.simpleName
    }

    private val prefs = Preferences(carContext)
    // beta.81: Open Headunit/DHU no entregan velocidad del coche. Sin esto
    // el estado inicial DrivingInitial asumia conduciendo para siempre:
    // plantilla de navegacion negra, sin mensaje ni boton. Si en 4 s no
    // llega una velocidad valida, se asume parado y se pide captura; si
    // luego llega velocidad real >= umbral, StartDriving para el espejo.
    private var haveValidSpeed = false
    private val speedTimeoutHandler = Handler(Looper.getMainLooper())
    private val speedTimeout = Runnable {
        if (!haveValidSpeed) {
            Log.w(TAG, "No valid car speed in 4s; assuming parked (Open Headunit/DHU)")
            SessionLog.record("speed timeout -> parked")
            state.getTransitionOrNull(DisplayState.StopDriving::class.java)
                ?.stopDriving(carContext, prefs.autoStart)
                ?.let { state = it }
        }
    }
    private val appManager = carContext.getCarService(AppManager::class.java)
    private val carInfo = carContext.getCarService(CarHardwareManager::class.java).carInfo
    private var state: DisplayState = DisplayState.DrivingInitial
        set(s) {
            Log.d(TAG, "Updating state: $field -> $s")
            SessionLog.record("$field -> $s")
            (s as? DisplayState.HaveSurfaceState)?.surfaceContainer?.let {
                prefs.lastSurfaceInfo = "${it.width}x${it.height} @ ${it.dpi}dpi"
            }
            field = s
            invalidate()
        }

    init {
        lifecycle.addObserver(this)
        prefs.registerListener(this)
    }

    @ExperimentalCarApi
    override fun onGetTemplate(): Template {
        val (titleResId, listener, enabled) = when (state) {
            // Navigation template must have an action button.
            DisplayState.ParkedInitial,
            DisplayState.DrivingInitial,
            is DisplayState.ParkedHaveService,
            is DisplayState.DrivingHaveService,
            is DisplayState.ParkedHaveSurface,
            is DisplayState.DrivingHaveSurface,
            is DisplayState.CancelledHaveService,
            is DisplayState.Driving,
            is DisplayState.Requesting ->
                Triple(R.string.mirror_bottom_unavailable, {}, false)
            is DisplayState.Cancelled,
            is DisplayState.Inactive ->
                Triple(R.string.mirror_button_start, ::onStartPressed, true)
            is DisplayState.Mirroring ->
                Triple(R.string.mirror_button_stop, ::onStopPressed, true)
        }

        val action = Action.Builder()
            .setTitle(carContext.getString(titleResId))
            .setOnClickListener(listener)
            .setEnabled(enabled)
            .build()

        val actionStrip = ActionStrip.Builder()
            .addAction(action)
            .apply {
                // beta.86: max 4 acciones en ActionStrip (Stop+Atras+Inicio+Ajustes);
                // beta.84 metia 5 (con Apps) y el host rechazaba la plantilla.
                if (state is DisplayState.Mirroring) {
                    addAction(Action.Builder().setTitle("Atras")
                        .setOnClickListener { MirrorTouchService.instance?.back() }
                        .build())
                    addAction(Action.Builder().setTitle("Inicio")
                        .setOnClickListener { MirrorTouchService.instance?.home() }
                        .build())
                    addAction(Action.Builder().setTitle("Ajustes")
                        .setOnClickListener {
                            screenManager.push(MirrorCarSettingsScreen(carContext))
                        }.build())
                }
            }
            .apply {
                // With Android Auto, exiting is really restarting the app, so only show the button
                // when debug mode is enabled to avoid confusion.
                if (Preferences(carContext).isDebugMode && state !is DisplayState.Mirroring) {
                    addAction(
                        Action.Builder()
                            .setTitle(carContext.getString(R.string.mirror_button_exit))
                            .setOnClickListener(carContext::finishCarApp)
                            .build()
                    )
                }
            }
            .build()

        val message = when (state) {
            // Don't show any message while loading or while mirroring.
            is DisplayState.Mirroring ->
                null
            DisplayState.ParkedInitial,
            DisplayState.DrivingInitial,
            is DisplayState.ParkedHaveService,
            is DisplayState.DrivingHaveService,
            is DisplayState.ParkedHaveSurface,
            is DisplayState.DrivingHaveSurface ->
                carContext.getString(R.string.mirror_state_waiting) +
                "\nDiag beta.87: estado=" + state.javaClass.simpleName +
                " api=" + carContext.carAppApiLevel +
                " surface=" + ((state as? DisplayState.HaveSurfaceState)
                    ?.surfaceContainer?.let { "${it.width}x${it.height}@${it.dpi}" }
                    ?: "sin-surface") +
                " velocidadValida=" + haveValidSpeed
            is DisplayState.CancelledHaveService,
            is DisplayState.Cancelled ->
                carContext.getString(R.string.mirror_state_cancelled)
            is DisplayState.Driving ->
                carContext.getString(R.string.mirror_state_driving)
            is DisplayState.Inactive ->
                carContext.getString(R.string.mirror_state_inactive) +
                "\nPrecaucion: activa el espejo solo parado. En marcha no " +
                "se puede iniciar y la pantalla no debe distraerte." +
                "\nTactil: " + if (MirrorTouchService.isEnabled(carContext))
                    "activado, toca y desliza en el coche"
                    else "falta permiso en el movil (Ajustes > Accesibilidad " +
                        "> LMB10 Espejo tactil)"
            is DisplayState.Requesting ->
                carContext.getString(R.string.mirror_state_requesting)
        }

        return if (message != null && carContext.carAppApiLevel < 7) {
            // Host antiguo (Open Headunit/DHU): MapWithContent exige API 7.
            MessageTemplate.Builder(message)
                .setTitle("LMB10 Espejo")
                .addAction(action)
                .build()
        } else if (message != null) {
            MapWithContentTemplate.Builder()
                .setActionStrip(actionStrip)
                .setContentTemplate(
                    MessageTemplate.Builder(message)
                        .build()
                )
                .build()
        } else {
            NavigationTemplate.Builder()
                .setActionStrip(actionStrip)
                .apply {
                    // beta.86: PAN solo con tactil activado a mano; por
                    // defecto la plantilla es la de beta.83 que funcionaba.
                    if (prefs.touchEnabled) {
                        setMapActionStrip(
                            ActionStrip.Builder()
                                .addAction(Action.Builder(Action.PAN).build())
                                .build()
                        )
                    }
                }
                .build()
        }
    }

    override fun onCreate(owner: LifecycleOwner) {
        Log.d(TAG, "onCreate()")

        if (prefs.forceHorizontal && carContext.canWriteSystemSettings()) {
            carContext.forceLandscapeRotation()
        }

        appManager.setSurfaceCallback(this)

        val intent = Intent(carContext, CaptureService::class.java)
        carContext.bindService(intent, this, Context.BIND_AUTO_CREATE)

        if (Permissions.have(carContext, Permissions.ALL)) {
            registerSpeedListener()
        } else {
            screenManager.pushForResult(PermissionScreen(carContext)) {
                registerSpeedListener()
            }
        }
    }

    override fun onDestroy(owner: LifecycleOwner) {
        Log.d(TAG, "onDestroy()")

        speedTimeoutHandler.removeCallbacks(speedTimeout)
        unregisterSpeedListener()

        if (prefs.stopOnDisconnect) {
            state.getTransitionOrNull(DisplayState.StopMirroring::class.java)
                ?.stopMirroring()
                ?.let { state = it }
        } else {
            // Mantiene la sesion de captura viva (solo se separa la Surface) para
            // poder reanudar sin volver a pedir permiso cuando Android Auto reconecte.
            state.getTransitionOrNull(DisplayState.DetachSurface::class.java)
                ?.detachSurface()
                ?.let { state = it }
        }

        onBinderGone()
        carContext.unbindService(this)

        appManager.setSurfaceCallback(null)

        prefs.unregisterListener(this)

        lifecycle.removeObserver(this)
    }

    private fun registerSpeedListener() {
        try {
            carInfo.addSpeedListener(carContext.mainExecutor, this)
            speedTimeoutHandler.postDelayed(speedTimeout, 4000)
        } catch (e: HostException) {
            // When Android Auto is disconnected from the host, this can fail even though the screen
            // hasn't been destroyed yet.
            Log.w(TAG, "Failed to register speed listener", e)
        }
    }

    private fun unregisterSpeedListener() {
        try {
            carInfo.removeSpeedListener(this)
        } catch (e: HostException) {
            // This can also fail if Android Auto already disconnected from the host.
            Log.w(TAG, "Failed to unregister speed listener", e)
        }
    }

    override fun onSharedPreferenceChanged(sharedPreferences: SharedPreferences?, key: String?) {
        if (key == Preferences.PREF_DEBUG_MODE) {
            invalidate()
        }
    }

    override fun onServiceConnected(name: ComponentName, service: IBinder) {
        Log.d(TAG, "Connected to service: $name")

        val captureBinder = service as CaptureService.CaptureBinder

        state = state.getTransition(DisplayState.AttachService::class.java)
            .attachService(captureBinder, this, carContext, prefs.autoStart)
    }

    override fun onServiceDisconnected(name: ComponentName) {
        Log.d(TAG, "Disconnected from service (crash?): $name")
        onBinderGone()
    }

    private fun onBinderGone() {
        state = state.getTransition(DisplayState.DetachService::class.java).detachService(this)
    }

    override fun onCaptureReady() {
        Log.d(TAG, "Capture is ready")

        state.getTransitionOrNull(DisplayState.StartMirroring::class.java)
            ?.tryStartMirroring(carContext, prefs.autoStart)
            ?.let { state = it }
    }

    override fun onCaptureStopped() {
        Log.d(TAG, "Capture was stopped")

        // This is fallible because we could potentially receive this in any state where the service
        // is connected, but only some states require a transition.
        state.getTransitionOrNull(DisplayState.CaptureStopped::class.java)
            ?.captureStopped()
            ?.let { state = it }
    }

    override fun onCaptureCancelled() {
        Log.d(TAG, "Capture was cancelled")

        state = state.getTransition(DisplayState.RequestCancelled::class.java).requestCancelled()
    }

    override fun onSurfaceAvailable(surfaceContainer: SurfaceContainer) {
        Log.d(TAG, "Surface is available")

        // This is fallible because Android Auto sometimes calls this twice without first calling
        // onSurfaceDestroyed(). We don't allow no-op attachSurface() state transitions.
        state.getTransitionOrNull(DisplayState.AttachSurface::class.java)
            ?.attachSurface(surfaceContainer, carContext, prefs.autoStart)
            ?.let { state = it }
    }

    override fun onSurfaceDestroyed(surfaceContainer: SurfaceContainer) {
        Log.d(TAG, "Surface is being destroyed")

        state = state.getTransition(DisplayState.DetachSurface::class.java).detachSurface()
    }

    override fun onCarDataAvailable(data: Speed) {
        Log.d(TAG, "Speed: $data")

        if (data.displaySpeedMetersPerSecond.status != CarValue.STATUS_SUCCESS) {
            // beta.81: sin velocidad valida no asumir conduciendo (negro
            // eterno en Open Headunit); el timeout de 4 s decide parado.
            Log.w(TAG, "Speed not available: $data")
            return
        }
        haveValidSpeed = true
        speedTimeoutHandler.removeCallbacks(speedTimeout)
        val isDriving =
            data.displaySpeedMetersPerSecond.value!! >= prefs.speedThreshold

        val newState = if (isDriving) {
            state.getTransitionOrNull(DisplayState.StartDriving::class.java)?.startDriving()
        } else {
            // We intentionally don't respect the autostart preference here. If the user stopped the
            // mirroring, it would be very annoying to have the prompt appear every time the vehicle
            // comes to a stop.
            state.getTransitionOrNull(DisplayState.StopDriving::class.java)
                ?.stopDriving(carContext, false)
        }

        // We only transition on state changes.
        if (newState != null) {
            state = newState
        }
    }

    // beta.84: tactil superficie coche -> movil via accesibilidad.
    private var scrollAccX = 0f
    private var scrollAccY = 0f
    private var lastClickAt = 0L

    private fun phoneSize(): Pair<Int, Int> {
        val wm = carContext.getSystemService(WindowManager::class.java)
        val bounds = wm?.currentWindowMetrics?.bounds
        return if (bounds != null && bounds.width() > 0)
            bounds.width() to bounds.height() else 1080 to 2400
    }

    private fun mapToPhone(x: Float, y: Float): Pair<Float, Float>? {
        val surface = (state as? DisplayState.HaveSurfaceState)?.surfaceContainer
            ?: return null
        if (surface.width <= 0 || surface.height <= 0) return null
        val (pw, ph) = phoneSize()
        return (x / surface.width * pw) to (y / surface.height * ph)
    }

    override fun onClick(x: Float, y: Float) {
        if (!prefs.touchEnabled || state !is DisplayState.Mirroring) return
        val now = System.currentTimeMillis()
        if (now - lastClickAt < 80) return
        lastClickAt = now
        val (px, py) = mapToPhone(x, y) ?: return
        SessionLog.record("touch click")
        MirrorTouchService.instance?.tap(px, py)
    }

    override fun onScroll(distanceX: Float, distanceY: Float) {
        if (!prefs.touchEnabled || state !is DisplayState.Mirroring) return
        scrollAccX += distanceX; scrollAccY += distanceY
        if (abs(scrollAccX) < 24 && abs(scrollAccY) < 24) return
        val (pw, ph) = phoneSize()
        val cx = pw / 2f; val cy = ph / 2f
        MirrorTouchService.instance?.swipe(
            cx, cy, cx - scrollAccX * 2f, cy - scrollAccY * 2f, 180)
        scrollAccX = 0f; scrollAccY = 0f
    }

    override fun onFling(velocityX: Float, velocityY: Float) {
        if (!prefs.touchEnabled || state !is DisplayState.Mirroring) return
        val (pw, ph) = phoneSize()
        val cx = pw / 2f; val cy = ph / 2f
        MirrorTouchService.instance?.swipe(
            cx, cy,
            cx + (velocityX / 4f).coerceIn(-pw / 2f, pw / 2f),
            cy + (velocityY / 4f).coerceIn(-ph / 2f, ph / 2f), 220)
    }

    override fun onScale(focusX: Float, focusY: Float, scaleFactor: Float) {
        if (!prefs.touchEnabled || state !is DisplayState.Mirroring) return
        val (px, py) = mapToPhone(focusX, focusY) ?: return
        MirrorTouchService.instance?.pinch(px, py, scaleFactor)
    }

    private fun onStartPressed() {
        Log.d(TAG, "Start button pressed")

        state = state.getTransition(DisplayState.StartMirroring::class.java)
            .tryStartMirroring(carContext, true)
    }

    private fun onStopPressed() {
        Log.d(TAG, "Stop button pressed")

        state = state.getTransition(DisplayState.StopMirroring::class.java).stopMirroring()
    }
}

/**
 * beta.82: pantalla de diagnostico VISIBLE (MessageTemplate, API 1) antes
 * del espejo. Si esto se ve en Open Headunit y el espejo no, la plantilla
 * principal esta bien y el fallo queda aislado a la superficie de
 * navegacion o a la captura recursiva en el mismo dispositivo.
 */
class MirrorDiagScreen(carContext: CarContext) : Screen(carContext) {
    override fun onGetTemplate(): Template {
        val msg = "LMB10 Espejo beta.83\n" +
            "Version " + BuildConfig.VERSION_NAME +
            " · Car API host " + carContext.carAppApiLevel + "\n" +
            "Al pulsar Iniciar: espera unos segundos y acepta el permiso " +
            "de captura en el movil, parado.\n" +
            "Si tras aceptar queda negro en Open Headunit (mismo movil), " +
            "es la captura recursiva de su propia pantalla: en el coche, " +
            "con la pantalla separada, es donde debe lucir."
        return MessageTemplate.Builder(msg)
            .setTitle("LMB10 Espejo · diagnostico")
            .addAction(
                Action.Builder()
                    .setTitle("Iniciar espejo")
                    .setOnClickListener {
                        screenManager.push(DisplayScreen(carContext))
                    }
                    .build()
            )
            .build()
    }
}
