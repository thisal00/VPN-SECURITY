package billion.group.wireguard_flutter

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.TrafficStats
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import org.amnezia.awg.backend.Backend
import org.amnezia.awg.backend.BackendException
import org.amnezia.awg.backend.GoBackend
import org.amnezia.awg.backend.Tunnel
import org.amnezia.awg.backend.TunnelActionHandler
import org.amnezia.awg.crypto.KeyPair
import java.io.ByteArrayInputStream
import java.util.Locale

const val PERMISSIONS_REQUEST_CODE = 10014
const val METHOD_CHANNEL_NAME = "billion.group.wireguard_flutter/wgcontrol"
const val METHOD_EVENT_NAME = "billion.group.wireguard_flutter/wgstage"

/**
 * AmneziaWG / WireGuard bridge.
 *
 * Fixes over the original plugin:
 *  - The plugin is now registered as an ActivityResultListener, so granting the
 *    system VPN permission is actually detected (previously the first connect
 *    after granting always failed with "Permissions are not given").
 *  - initialize() no longer pops the VPN dialog at app start.
 *  - New methods: requestPermission, generateKeyPair (real Curve25519),
 *    getTunnelStats (real tunnel rx/tx + last handshake time).
 *  - All Result callbacks are delivered on the main thread.
 */
class WireguardFlutterPlugin : FlutterPlugin, MethodCallHandler, ActivityAware,
    PluginRegistry.ActivityResultListener {

    private lateinit var channel: MethodChannel
    private lateinit var events: EventChannel
    private lateinit var context: Context
    private var tunnelName: String = "WARP_Tunnel"
    private val futureBackend = CompletableDeferred<Backend>()
    private var backend: Backend? = null
    private var vpnStageSink: EventChannel.EventSink? = null
    private val scope = CoroutineScope(Job() + Dispatchers.Main.immediate)
    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var config: org.amnezia.awg.config.Config? = null
    private var tunnel: WireGuardTunnel? = null
    private var pendingPermissionResult: Result? = null
    private val TAG = "NVPN"

    companion object {
        private var state: String = "no_connection"
        fun getStatus(): String = state
    }

    // ---------------------------------------------------------------- Activity

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PERMISSIONS_REQUEST_CODE) return false
        val granted = resultCode == Activity.RESULT_OK
        pendingPermissionResult?.success(granted)
        pendingPermissionResult = null
        if (!granted) updateStage("denied")
        return true
    }

    private fun attach(binding: ActivityPluginBinding) {
        activityBinding = binding
        activity = binding.activity
        binding.addActivityResultListener(this)
    }

    private fun detach() {
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
        activity = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) = attach(binding)
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = attach(binding)
    override fun onDetachedFromActivityForConfigChanges() = detach()
    override fun onDetachedFromActivity() = detach()

    // ------------------------------------------------------------------ Engine

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL_NAME)
        events = EventChannel(binding.binaryMessenger, METHOD_EVENT_NAME)
        context = binding.applicationContext

        scope.launch(Dispatchers.IO) {
            try {
                val b = backend ?: GoBackend(context, NoOpTunnelActionHandler())
                backend = b
                futureBackend.complete(b)
            } catch (e: Throwable) {
                Log.e(TAG, Log.getStackTraceString(e))
                futureBackend.completeExceptionally(e)
            }
        }

        channel.setMethodCallHandler(this)
        events.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
                vpnStageSink = sink
                sink?.success(state)
            }

            override fun onCancel(arguments: Any?) {
                vpnStageSink = null
            }
        })
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        events.setStreamHandler(null)
    }

    // ----------------------------------------------------------------- Methods

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "initialize" -> {
                val name = call.argument<String>("localizedDescription") ?: "WARP_Tunnel"
                if (Tunnel.isNameInvalid(name)) {
                    result.error("invalid_name", "Invalid tunnel name", null)
                } else {
                    tunnelName = name
                    result.success(null)
                }
            }
            "requestPermission", "checkPermission" -> requestPermission(result)
            "hasPermission" -> result.success(GoBackend.VpnService.prepare(context) == null)
            "start" -> connect(call.argument<String>("wgQuickConfig") ?: "", result)
            "stop" -> disconnect(result)
            "stage" -> result.success(getStatus())
            "refresh" -> refreshStage(result)
            "generateKeyPair" -> {
                try {
                    val kp = KeyPair()
                    result.success(
                        mapOf(
                            "private_key" to kp.privateKey.toBase64(),
                            "public_key" to kp.publicKey.toBase64()
                        )
                    )
                } catch (e: Throwable) {
                    result.error("keygen_failed", e.message, null)
                }
            }
            "getTunnelStats" -> getTunnelStats(result)
            "getTrafficStats" -> {
                result.success(
                    mapOf(
                        "rx" to TrafficStats.getTotalRxBytes(),
                        "tx" to TrafficStats.getTotalTxBytes()
                    )
                )
            }
            else -> result.notImplemented()
        }
    }

    private fun requestPermission(result: Result) {
        val intent = GoBackend.VpnService.prepare(context)
        if (intent == null) {
            result.success(true)
            return
        }
        val act = activity
        if (act == null) {
            result.error("no_activity", "VPN permission needs a foreground activity", null)
            return
        }
        // Only one outstanding request at a time
        pendingPermissionResult?.success(false)
        pendingPermissionResult = result
        act.startActivityForResult(intent, PERMISSIONS_REQUEST_CODE)
    }

    private fun refreshStage(result: Result) {
        scope.launch(Dispatchers.IO) {
            try {
                val running = futureBackend.await().runningTunnelNames.contains(tunnelName)
                updateStage(if (running) "connected" else "disconnected")
                success(result, null)
            } catch (e: Throwable) {
                success(result, null)
            }
        }
    }

    private fun getTunnelStats(result: Result) {
        scope.launch(Dispatchers.IO) {
            try {
                val b = futureBackend.await()
                val t = tunnel
                if (t == null || !b.runningTunnelNames.contains(tunnelName)) {
                    success(result, mapOf("running" to false, "rx" to 0L, "tx" to 0L, "handshake" to 0L))
                    return@launch
                }
                val stats = b.getStatistics(t)
                var handshake = 0L
                val peerMethod = stats.javaClass.getMethod("peer", org.amnezia.awg.crypto.Key::class.java)
                for (peer in stats.peers()) {
                    val ps = peerMethod.invoke(stats, peer) ?: continue
                    val hs = (ps.javaClass.getMethod("latestHandshakeEpochMillis").invoke(ps) as? Long) ?: 0L
                    if (hs > handshake) handshake = hs
                }
                success(
                    result,
                    mapOf(
                        "running" to true,
                        "rx" to stats.totalRx(),
                        "tx" to stats.totalTx(),
                        "handshake" to handshake
                    )
                )
            } catch (e: Throwable) {
                Log.e(TAG, "getTunnelStats failed: ${e.message}")
                success(result, mapOf("running" to false, "rx" to 0L, "tx" to 0L, "handshake" to 0L))
            }
        }
    }

    private fun updateStage(stage: String?) {
        scope.launch(Dispatchers.Main) {
            val s = (stage ?: "no_connection").lowercase(Locale.ROOT)
            state = s
            vpnStageSink?.success(s)
        }
    }

    private fun updateStageFromState(s: Tunnel.State) {
        when (s) {
            Tunnel.State.UP -> updateStage("connected")
            Tunnel.State.DOWN -> updateStage("disconnected")
            else -> updateStage("wait_connection")
        }
    }

    private fun connect(wgQuickConfig: String, result: Result) {
        scope.launch(Dispatchers.IO) {
            try {
                if (GoBackend.VpnService.prepare(context) != null) {
                    updateStage("denied")
                    throw Exception("VPN permission not granted")
                }
                updateStage("prepare")
                config = org.amnezia.awg.config.Config.parse(ByteArrayInputStream(wgQuickConfig.toByteArray()))
                updateStage("connecting")
                futureBackend.await().setState(tunnel(tunnelName), Tunnel.State.UP, config)
                Log.i(TAG, "Connect - success")
                success(result, "")
            } catch (e: BackendException) {
                Log.e(TAG, "Connect - BackendException ${e.reason}", e)
                updateStage("disconnected")
                error(result, e.reason.toString())
            } catch (e: Throwable) {
                Log.e(TAG, "Connect - failed: $e", e)
                updateStage("disconnected")
                error(result, e.message ?: e.toString())
            }
        }
    }

    private fun disconnect(result: Result) {
        scope.launch(Dispatchers.IO) {
            try {
                val b = futureBackend.await()
                if (!b.runningTunnelNames.contains(tunnelName)) {
                    updateStage("disconnected")
                    success(result, "")
                    return@launch
                }
                updateStage("disconnecting")
                b.setState(tunnel(tunnelName), Tunnel.State.DOWN, config)
                success(result, "")
            } catch (e: BackendException) {
                error(result, e.reason.toString())
            } catch (e: Throwable) {
                error(result, e.message ?: e.toString())
            }
        }
    }

    private fun success(result: Result, value: Any?) {
        scope.launch(Dispatchers.Main) { result.success(value) }
    }

    private fun error(result: Result, msg: String) {
        scope.launch(Dispatchers.Main) { result.error(msg, msg, null) }
    }

    private fun tunnel(name: String): WireGuardTunnel {
        val t = tunnel
        if (t != null && t.name == name) return t
        val created = WireGuardTunnel(name) { s -> updateStageFromState(s) }
        tunnel = created
        return created
    }
}

class WireGuardTunnel(
    private val tunnelName: String,
    private val onStateChanged: ((Tunnel.State) -> Unit)? = null
) : Tunnel {
    override fun getName() = tunnelName
    override fun onStateChange(newState: Tunnel.State) {
        onStateChanged?.invoke(newState)
    }
}

class NoOpTunnelActionHandler : TunnelActionHandler {
    override fun runPreUp(commands: Collection<String>) {}
    override fun runPostUp(commands: Collection<String>) {}
    override fun runPreDown(commands: Collection<String>) {}
    override fun runPostDown(commands: Collection<String>) {}
}
