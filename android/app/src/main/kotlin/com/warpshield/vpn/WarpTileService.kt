package com.warpshield.vpn

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import androidx.annotation.RequiresApi
import billion.group.wireguard_flutter.WireguardFlutterPlugin

/**
 * Android Quick Settings tile so users can check tunnel status or toggle
 * Secure+ Cyber Shield directly from the notification shade.
 */
@RequiresApi(Build.VERSION_CODES.N)
class WarpTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        refreshTile()
    }

    private fun refreshTile() {
        val tile = qsTile ?: return
        val status = WireguardFlutterPlugin.getStatus()
        val isActive = status == "connected"
        val isBusy = status == "connecting" || status == "prepare" || status == "wait_connection"

        tile.state = when {
            isActive -> Tile.STATE_ACTIVE
            isBusy -> Tile.STATE_ACTIVE
            else -> Tile.STATE_INACTIVE
        }
        tile.label = "Secure+ VPN"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = when {
                isActive -> "Protected"
                isBusy -> "Connecting…"
                else -> "Tap to Connect"
            }
        }
        tile.updateTile()
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    override fun onClick() {
        super.onClick()
        val intent = Intent(this, MainActivity::class.java).apply {
            action = MainActivity.ACTION_TOGGLE_VPN
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pi = PendingIntent.getActivity(
                this,
                901,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            startActivityAndCollapse(pi)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }
}
