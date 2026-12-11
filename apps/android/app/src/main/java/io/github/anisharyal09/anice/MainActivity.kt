// SPDX-License-Identifier: GPL-3.0-or-later
// Assembles native presentation and coordinates transport-specific radio and lifecycle ownership.
package io.github.anisharyal09.anice

import android.os.Bundle
import android.view.KeyEvent
import android.view.ViewTreeObserver
import android.content.Intent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import io.github.anisharyal09.anice.app.AppRoot
import io.github.anisharyal09.anice.features.deviceidentity.DeviceIdentityViewModel
import io.github.anisharyal09.anice.features.discovery.DiscoveryViewModel
import io.github.anisharyal09.anice.features.pairing.PairingViewModel
import io.github.anisharyal09.anice.features.screenmirroring.ScreenMirroringService
import io.github.anisharyal09.anice.features.session.SessionViewModel
import io.github.anisharyal09.anice.ui.theme.AniCeTheme

class MainActivity : ComponentActivity() {
    private lateinit var session: SessionViewModel
    private lateinit var pairing: PairingViewModel
    private lateinit var discovery: DiscoveryViewModel
    private lateinit var nearbyDiscovery: io.github.anisharyal09.anice.infrastructure.connections.NearbyDiscoveryViewModel

    override fun onCreate(savedInstanceState: Bundle?) {
        val startupApp = application as AniCeApplication
        startupApp.startupMark("activity_on_create")
        super.onCreate(savedInstanceState)
        startupApp.startupMark("activity_super")
        mediaNavigation(intent)
        transferNavigation(intent)
        updateNavigation(intent)
        listeningNavigation(intent)
        mirroringNavigation(intent)
        startupApp.startupMark("media_navigation")
        enableEdgeToEdge()
        startupApp.startupMark("edge_to_edge")
        val service = startupApp.identityService
        startupApp.startupMark("identity_service")
        // The activity hosts UI; its lifecycle ViewModel retains identity state during recreation.
        val factory = viewModelFactory { initializer { DeviceIdentityViewModel(service) } }
        val identity = ViewModelProvider(this, factory)[DeviceIdentityViewModel::class.java]
        startupApp.startupMark("identity_view_model")
        val discoveryFactory = viewModelFactory { initializer { DiscoveryViewModel(application) } }
        discovery = ViewModelProvider(this, discoveryFactory)[DiscoveryViewModel::class.java]
        startupApp.startupMark("discovery_view_model")
        val pairingFactory = viewModelFactory { initializer { PairingViewModel(application) } }
        pairing = ViewModelProvider(this, pairingFactory)[PairingViewModel::class.java]
        nearbyDiscovery = ViewModelProvider(this)[io.github.anisharyal09.anice.infrastructure.connections.NearbyDiscoveryViewModel::class.java]
        startupApp.startupMark("pairing_view_model")
        pairing.onPeersChanged = { records ->
            (application as AniCeApplication).transfer.autoReceivePreferences.prune(records.map { it.peer })
        }
        val sessionFactory = viewModelFactory { initializer { SessionViewModel(application) } }
        session = ViewModelProvider(this, sessionFactory)[SessionViewModel::class.java]
        startupApp.startupMark("session_view_model")
        session.beforeConnect = {
            nearbyDiscovery.eligible(false)
            pairing.cancel()
            discovery.cancel()
        }
        pairing.beforePairing = {
            nearbyDiscovery.eligible(false)
            io.github.anisharyal09.anice.infrastructure.connections.CompanionProbe.get(this).suspend()
            session.cancel()
            discovery.cancel()
        }
        pairing.trustRemoved = {
            io.github.anisharyal09.anice.infrastructure.connections.CompanionProbe.get(this).stop("Trust changed. Set up automatic connection again.")
            session.cancel()
        }
        discovery.onBusyChanged = { busy ->
            val nearby = io.github.anisharyal09.anice.infrastructure.connections.CompanionProbe.get(this)
            if (busy || pairing.busy) nearby.suspend() else nearby.resumeAfterOperation()
        }
        // Explicit compatibility scanning retires Bluetooth ownership while leaving LAN work alive.
        discovery.beforeStart = {
            nearbyDiscovery.eligible(false)
            io.github.anisharyal09.anice.infrastructure.connections.CompanionProbe.get(this).suspend()
            session.cancelBluetooth()
            pairing.cancel()
        }
        startupApp.startupMark("lifecycle_callbacks")
        identity.onIdentityReset = {
            val app = application as AniCeApplication
            app.transfer.autoReceivePreferences.clear()
            app.transfer.invalidate()
            app.clipboard.preferences.clear()
            app.clipboard.invalidate()
            app.sms.invalidate()
            io.github.anisharyal09.anice.infrastructure.connections.CompanionProbe.get(this).stop("Identity changed. Set up automatic connection again.")
            session.cancel()
            pairing.cancel()
        }
        var firstDrawLogged = false
        val rootView = window.decorView
        val firstDrawListener = object : ViewTreeObserver.OnPreDrawListener {
            override fun onPreDraw(): Boolean {
                if (!firstDrawLogged) {
                    firstDrawLogged = true
                    startupApp.startupMark("first_draw")
                    rootView.viewTreeObserver.removeOnPreDrawListener(this)
                }
                return true
            }
        }
        rootView.viewTreeObserver.addOnPreDrawListener(firstDrawListener)
        setContent { AniCeTheme { AppRoot(identity, discovery, pairing, session, nearbyDiscovery) } }
        startupApp.startupMark("set_content_returned")
    }

    private fun mediaNavigation(intent: Intent?) {
        if(intent?.getBooleanExtra(io.github.anisharyal09.anice.features.nowplaying.MediaNotification.OPEN,false)==true) {
            (application as AniCeApplication).nowPlaying.openWorkspace()
            intent.removeExtra(io.github.anisharyal09.anice.features.nowplaying.MediaNotification.OPEN)
        }
    }
    private val remoteVolumeKeys=mutableSetOf<Int>()
    private fun transferNavigation(intent: Intent?) {
        if (intent?.action != io.github.anisharyal09.anice.features.transfer.TransferNotification.OPEN) return
        intent.getStringExtra(io.github.anisharyal09.anice.features.transfer.TransferActionReceiver.EXTRA_OPERATION_ID)?.let {
            (application as AniCeApplication).transfer.openFromNotification(it)
        }
        intent.removeExtra(io.github.anisharyal09.anice.features.transfer.TransferActionReceiver.EXTRA_OPERATION_ID)
        intent.action = null
    }
    private fun updateNavigation(intent: Intent?) {
        if (intent == null || (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return
        if (intent.getBooleanExtra(io.github.anisharyal09.anice.update.UpdateNotification.OPEN_REVIEW, false)) {
            intent.getStringExtra(io.github.anisharyal09.anice.update.UpdateNotification.EXTRA_VERSION_TAG)?.let { tag ->
                (application as AniCeApplication).updates.review(expectedTag = tag)
            }
            intent.removeExtra(io.github.anisharyal09.anice.update.UpdateNotification.OPEN_REVIEW)
            intent.removeExtra(io.github.anisharyal09.anice.update.UpdateNotification.EXTRA_VERSION_TAG)
            if (intent.data?.scheme == "anice-update") intent.data = null
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        val direction=when(keyCode) { KeyEvent.KEYCODE_VOLUME_UP->1;KeyEvent.KEYCODE_VOLUME_DOWN->-1;else->0 }
        val owner=(application as AniCeApplication).nowPlaying
        if(direction!=0 && !(application as AniCeApplication).listeningOwned && owner.foregroundVisible && owner.canControlOutputVolume) {
            remoteVolumeKeys.add(keyCode);owner.adjustOutputVolume(direction);return true
        }
        return super.onKeyDown(keyCode,event)
    }
    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean {
        // Consume release for a key handled remotely even if output capability disappeared after key-down.
        if(remoteVolumeKeys.remove(keyCode)) return true
        return super.onKeyUp(keyCode,event)
    }
    private fun listeningNavigation(intent: Intent?) {
        if (intent?.getBooleanExtra(io.github.anisharyal09.anice.features.audiosharing.PrivateListeningService.OPEN, false) == true) {
            (application as AniCeApplication).audioSharing.openWorkspace()
            intent.removeExtra(io.github.anisharyal09.anice.features.audiosharing.PrivateListeningService.OPEN)
        }
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent); mediaNavigation(intent); transferNavigation(intent); updateNavigation(intent); listeningNavigation(intent)
        mirroringNavigation(intent)
    }

    private fun mirroringNavigation(intent: Intent?) {
        if (intent?.getBooleanExtra(ScreenMirroringService.OPEN, false) != true) return
        (application as AniCeApplication).screenMirroring.openWorkspace()
        intent.removeExtra(ScreenMirroringService.OPEN)
    }

    override fun onStart() {
        super.onStart()
        if (::discovery.isInitialized) discovery.foreground()
        if (::pairing.isInitialized) pairing.foreground()
        if (::session.isInitialized) session.foreground(this)
        if (::nearbyDiscovery.isInitialized) nearbyDiscovery.foreground(true)
        (application as AniCeApplication).transfer.applicationForegrounded()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        (application as AniCeApplication).clipboard.focus(hasFocus, this)
    }

    override fun onStop() {
        if (::nearbyDiscovery.isInitialized) nearbyDiscovery.foreground(false)
        remoteVolumeKeys.clear()
        super.onStop()
        (application as AniCeApplication).clipboard.focus(false, this)
        if (!isChangingConfigurations && ::discovery.isInitialized) discovery.background()
        if (!isChangingConfigurations && ::pairing.isInitialized) pairing.background()
        if (::session.isInitialized) session.background(this, isChangingConfigurations)
        if (!isChangingConfigurations) (application as AniCeApplication).transfer.applicationBackgrounded()
    }

    override fun onDestroy() {
        (application as AniCeApplication).updates.hostDestroyed(isChangingConfigurations)
        super.onDestroy()
    }
}
