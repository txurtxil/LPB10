/*
 * SPDX-FileCopyrightText: 2024 Andrew Gunnerson
 * SPDX-License-Identifier: GPL-3.0-only
 */

package com.chiller3.mirrormobile.mirror

import android.content.Intent
import androidx.car.app.CarAppService
import androidx.car.app.Screen
import androidx.car.app.Session
import androidx.car.app.validation.HostValidator
import com.chiller3.mirrormobile.Notifications
import com.chiller3.mirrormobile.SessionLog

class DisplayService : CarAppService() {
    /**
     * beta.80: ALLOW_ALL como el servicio principal full. El validador
     * original de LMonitor solo aceptaba gearhead de Google y rechazaba
     * hosts alternativos (Open Headunit, DHU) con error no esperado.
     * Este flavor es sideload, nunca Play.
     */
    override fun createHostValidator(): HostValidator =
        HostValidator.ALLOW_ALL_HOSTS_VALIDATOR

    override fun onCreate() {
        super.onCreate()
        // Fix integracion LMB10: canales de notificacion (ver CaptureService).
        Notifications(this).updateChannels()
        // beta.83: sin esto, SessionLog.record() al llegar la superficie
        // tumbaba el proceso (lateinit logFile, logcat Fold6 29/12).
        SessionLog.init(this)
    }

    override fun onCreateSession(): Session = object : Session() {
        override fun onCreateScreen(intent: Intent): Screen = MirrorDiagScreen(carContext)
    }
}
