package com.chiller3.mirrormobile.mirror

import android.content.Context
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.SystemClock
import android.util.Log
import android.view.KeyEvent
import com.chiller3.mirrormobile.Preferences

/**
 * beta.87: control en marcha sin tocar la pantalla.
 *
 * Los botones del volante (pausa/siguiente/anterior/volumen) los entrega
 * Android a la sesion media activa: normalmente la app que suena (YouTube
 * etc.) ya los recibe sola. Esta media session propia es la red de
 * seguridad para cuando ninguna app declara sesion: recibe el boton y lo
 * reenvia a la otra sesion activa si puede enumerarla, o como tecla media
 * del sistema. Volumen no pasa por aqui: lo hace el coche.
 *
 * Voz: el Assistant ya controla la app que suena ("Ok Google, pausa",
 * "siguiente", "sube el volumen"); no necesita codigo nuestro y no se
 * promete mas de lo que el Assistant haga con esa app.
 *
 * Encadenado: lista preparada parado + autoplay de la app; siguiente/
 * anterior con volante o voz. No hay deteccion de fin de video nuestra.
 *
 * Apagable en ajustes (mediaButtons) por si en algun coche interfiriera
 * con la app que suena. Nunca debe tumbar el espejo: try/catch en todo.
 */
object MediaButtons {
    private val TAG = MediaButtons::class.java.simpleName
    private var session: MediaSession? = null
    private var lastForwardKey = -1
    private var lastForwardAt = 0L

    fun start(context: Context) {
        if (session != null) return
        if (!Preferences(context).mediaButtons) return
        try {
            val s = MediaSession(context, "LMB10Espejo")
            s.setCallback(object : MediaSession.Callback() {
                override fun onPlay() = forward(context, KeyEvent.KEYCODE_MEDIA_PLAY)
                override fun onPause() = forward(context, KeyEvent.KEYCODE_MEDIA_PAUSE)
                override fun onSkipToNext() = forward(context, KeyEvent.KEYCODE_MEDIA_NEXT)
                override fun onSkipToPrevious() =
                    forward(context, KeyEvent.KEYCODE_MEDIA_PREVIOUS)
                override fun onStop() = forward(context, KeyEvent.KEYCODE_MEDIA_PAUSE)
                override fun onMediaButtonEvent(mediaButtonIntent: android.content.Intent): Boolean {
                    val event = mediaButtonIntent.getParcelableExtra<KeyEvent>(
                        android.content.Intent.EXTRA_KEY_EVENT)
                    if (event != null && event.action == KeyEvent.ACTION_DOWN) {
                        forward(context, event.keyCode)
                        return true
                    }
                    return super.onMediaButtonEvent(mediaButtonIntent)
                }
            })
            @Suppress("DEPRECATION")
            s.setFlags(MediaSession.FLAG_HANDLES_MEDIA_BUTTONS or
                MediaSession.FLAG_HANDLES_TRANSPORT_CONTROLS)
            s.setMetadata(MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, "LMB10 Espejo")
                .build())
            s.setPlaybackState(PlaybackState.Builder()
                .setState(PlaybackState.STATE_PLAYING, 0, 1f)
                .setActions(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
                    PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SKIP_TO_NEXT or
                    PlaybackState.ACTION_SKIP_TO_PREVIOUS or PlaybackState.ACTION_STOP)
                .build())
            s.isActive = true
            session = s
            Log.i(TAG, "media session on (steering wheel buttons)")
        } catch (e: Exception) {
            Log.w(TAG, "media session start failed, mirror continues", e)
            session = null
        }
    }

    fun stop() {
        try {
            session?.isActive = false
            session?.release()
        } catch (e: Exception) {
            Log.w(TAG, "media session stop failed", e)
        }
        session = null
    }

    /** Reenvia una tecla media a la app que suena. Tambien lo usan las
     *  filas Pausa/Siguiente/Anterior de ajustes del coche (parado). */
    fun dispatch(context: Context, keyCode: Int) = forward(context, keyCode)

    private fun forward(context: Context, keyCode: Int) {
        // Guardia anti-bucle: si el sistema nos devuelve nuestra propia
        // tecla reenviada, no reenviarla otra vez.
        val now = SystemClock.elapsedRealtime()
        if (keyCode == lastForwardKey && now - lastForwardAt < 300) return
        lastForwardKey = keyCode
        lastForwardAt = now
        try {
            // Via preferida: otra sesion activa (la app que suena). Enumerar
            // sesiones exige acceso a notificaciones; sin el, salta excepcion
            // o lista vacia y se usa la tecla media del sistema.
            val manager = context.getSystemService(MediaSessionManager::class.java)
            val others = try {
                manager?.getActiveSessions(null)
                    ?.filter { it.packageName != context.packageName }
                    .orEmpty()
            } catch (e: SecurityException) {
                emptyList()
            }
            val target = others.firstOrNull()
            if (target != null) {
                val controls = target.transportControls
                when (keyCode) {
                    KeyEvent.KEYCODE_MEDIA_PLAY -> controls.play()
                    KeyEvent.KEYCODE_MEDIA_PAUSE -> controls.pause()
                    KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE ->
                        if (target.playbackState?.state == PlaybackState.STATE_PLAYING)
                            controls.pause() else controls.play()
                    KeyEvent.KEYCODE_MEDIA_NEXT -> controls.skipToNext()
                    KeyEvent.KEYCODE_MEDIA_PREVIOUS -> controls.skipToPrevious()
                    else -> dispatchKey(context, keyCode)
                }
                Log.i(TAG, "media key $keyCode -> ${target.packageName}")
                return
            }
            dispatchKey(context, keyCode)
        } catch (e: Exception) {
            Log.w(TAG, "media forward failed", e)
        }
    }

    private fun dispatchKey(context: Context, keyCode: Int) {
        val am = context.getSystemService(AudioManager::class.java) ?: return
        am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, keyCode))
        am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, keyCode))
    }
}
