package com.warpshield.vpn

import android.Manifest
import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiConfiguration
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSuggestion
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.provider.Settings
import android.telephony.*
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import kotlin.math.sqrt

/**
 * Native bridge for:
 *  - cross-app hardening (FLAG_SECURE screen privacy, tapjacking protection, sensitive clipboard)
 *  - real hardware sensors (magnetometer EMF µT, compass heading degrees, ambient lux)
 *  - real cell tower / radio telemetry from TelephonyManager
 *  - detailed current Wi-Fi radio info (RSSI, link speed, frequency)
 *  - joining a Wi-Fi network from inside the app
 */
class MainActivity : FlutterActivity() {

    private val channelName = "com.warpshield.vpn/native"
    private val sensorEventChannelName = "com.warpshield.vpn/sensors"
    private val prefsName = "warp_shield_native_sec"
    private val keyScreenSecure = "flag_secure_enabled"
    private val reqAddWifi = 7712
    private var pendingWifiResult: MethodChannel.Result? = null
    private val main = Handler(Looper.getMainLooper())
    private var clearClipboardRunnable: Runnable? = null

    private var sensorManager: SensorManager? = null
    private var sensorSink: EventChannel.EventSink? = null
    private var sensorListener: SensorEventListener? = null
    private var lastMagUt: Double? = null
    private var lastHeadingDeg: Double? = null
    private var lastLightLux: Double? = null
    private var lastSensorEmitMs: Long = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        applyScreenSecurity(isScreenSecurityEnabled())
    }

    override fun onResume() {
        super.onResume()
        applyTapjackingProtection()
        applyScreenSecurity(isScreenSecurityEnabled())
    }

    override fun onPause() {
        super.onPause()
        unregisterSensors()
    }

    private fun isScreenSecurityEnabled(): Boolean {
        return getSharedPreferences(prefsName, Context.MODE_PRIVATE)
            .getBoolean(keyScreenSecure, true)
    }

    private fun applyScreenSecurity(enabled: Boolean) {
        if (enabled) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    private fun applyTapjackingProtection() {
        val root = window.decorView
        setFilterTouchesRecursive(root)
    }

    private fun setFilterTouchesRecursive(view: View) {
        view.filterTouchesWhenObscured = true
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                setFilterTouchesRecursive(view.getChildAt(i))
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result -> handle(call, result) }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, sensorEventChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    sensorSink = events
                    registerSensors()
                }

                override fun onCancel(arguments: Any?) {
                    sensorSink = null
                    unregisterSensors()
                }
            })
    }

    private fun registerSensors() {
        if (sensorListener != null) return
        val sm = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        sensorManager = sm
        val mag = sm.getDefaultSensor(Sensor.TYPE_MAGNETIC_FIELD)
        val rot = sm.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
        val light = sm.getDefaultSensor(Sensor.TYPE_LIGHT)

        val listener = object : SensorEventListener {
            private val rotMatrix = FloatArray(9)
            private val orientation = FloatArray(3)

            override fun onSensorChanged(event: SensorEvent) {
                when (event.sensor.type) {
                    Sensor.TYPE_MAGNETIC_FIELD -> {
                        val x = event.values[0].toDouble()
                        val y = event.values[1].toDouble()
                        val z = event.values[2].toDouble()
                        lastMagUt = sqrt(x * x + y * y + z * z)
                    }
                    Sensor.TYPE_ROTATION_VECTOR -> {
                        SensorManager.getRotationMatrixFromVector(rotMatrix, event.values)
                        SensorManager.getOrientation(rotMatrix, orientation)
                        val deg = Math.toDegrees(orientation[0].toDouble())
                        lastHeadingDeg = (deg + 360.0) % 360.0
                    }
                    Sensor.TYPE_LIGHT -> {
                        lastLightLux = event.values[0].toDouble()
                    }
                }
                val now = System.currentTimeMillis()
                if (now - lastSensorEmitMs >= 100L) {
                    lastSensorEmitMs = now
                    sensorSink?.success(
                        mapOf(
                            "magUt" to lastMagUt,
                            "heading" to lastHeadingDeg,
                            "lux" to lastLightLux,
                            "hasMag" to (mag != null),
                            "hasCompass" to (rot != null)
                        )
                    )
                }
            }

            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }

        sensorListener = listener
        mag?.let { sm.registerListener(listener, it, SensorManager.SENSOR_DELAY_UI) }
        rot?.let { sm.registerListener(listener, it, SensorManager.SENSOR_DELAY_UI) }
        light?.let { sm.registerListener(listener, it, SensorManager.SENSOR_DELAY_NORMAL) }
    }

    private fun unregisterSensors() {
        val l = sensorListener ?: return
        sensorManager?.unregisterListener(l)
        sensorListener = null
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "getCellInfo" -> getCellInfo(result)
                "getWifiDetails" -> getWifiDetails(result)
                "connectWifi" -> connectWifi(
                    call.argument<String>("ssid") ?: "",
                    call.argument<String>("password") ?: "",
                    call.argument<String>("security") ?: "open",
                    result
                )
                "setScreenSecurity" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    getSharedPreferences(prefsName, Context.MODE_PRIVATE)
                        .edit()
                        .putBoolean(keyScreenSecure, enabled)
                        .apply()
                    applyScreenSecurity(enabled)
                    result.success(enabled)
                }
                "getScreenSecurity" -> result.success(isScreenSecurityEnabled())
                "copySensitive" -> {
                    val text = call.argument<String>("text") ?: ""
                    val label = call.argument<String>("label") ?: "Secure+ Data"
                    copySensitive(text, label)
                    result.success(true)
                }
                "openVpnSettings" -> { openIntent(Intent(Settings.ACTION_VPN_SETTINGS)); result.success(true) }
                "openWifiSettings" -> {
                    val i = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
                        Intent(Settings.Panel.ACTION_WIFI) else Intent(Settings.ACTION_WIFI_SETTINGS)
                    openIntent(i); result.success(true)
                }
                "openLocationSettings" -> { openIntent(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)); result.success(true) }
                "isWifiEnabled" -> {
                    val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                    result.success(wm.isWifiEnabled)
                }
                else -> result.notImplemented()
            }
        } catch (_: Throwable) {
            result.error("native_error", "Native operation failed", null)
        }
    }

    private fun copySensitive(text: String, label: String) {
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = ClipData.newPlainText(label, text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            clip.description.extras = PersistableBundle().apply {
                putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
            }
        }
        cm.setPrimaryClip(clip)

        clearClipboardRunnable?.let { main.removeCallbacks(it) }
        val r = Runnable {
            try {
                val current = cm.primaryClip?.getItemAt(0)?.text?.toString()
                if (current == text) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        cm.clearPrimaryClip()
                    } else {
                        cm.setPrimaryClip(ClipData.newPlainText("", ""))
                    }
                }
            } catch (_: Throwable) {}
        }
        clearClipboardRunnable = r
        main.postDelayed(r, 60_000L)
    }

    private fun openIntent(i: Intent) {
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try { startActivity(i) } catch (_: Throwable) {
            startActivity(Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }

    private fun granted(p: String) =
        ContextCompat.checkSelfPermission(this, p) == PackageManager.PERMISSION_GRANTED

    // ------------------------------------------------------------------- Wi-Fi details

    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    private fun getWifiDetails(result: MethodChannel.Result) {
        val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val out = HashMap<String, Any?>()
        out["wifiEnabled"] = wm.isWifiEnabled

        var info: WifiInfo? = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val net = cm.activeNetwork
            val caps = cm.getNetworkCapabilities(net)
            if (caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                info = caps.transportInfo as? WifiInfo
            }
        }
        if (info == null) {
            info = try { wm.connectionInfo } catch (_: Throwable) { null }
        }

        if (info != null) {
            val rawSsid = info.ssid?.removePrefix("\"")?.removeSuffix("\"")
            out["ssid"] = if (rawSsid == "<unknown ssid>") null else rawSsid
            out["bssid"] = info.bssid
            out["rssi"] = if (info.rssi == -127) null else info.rssi
            out["linkSpeedMbps"] = if (info.linkSpeed > 0) info.linkSpeed else null
            out["frequencyMhz"] = if (info.frequency > 0) info.frequency else null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                out["wifiStandard"] = when (info.wifiStandard) {
                    6 -> "Wi-Fi 6 (802.11ax)"
                    5 -> "Wi-Fi 5 (802.11ac)"
                    4 -> "Wi-Fi 4 (802.11n)"
                    7 -> "Wi-Fi 6E/7"
                    else -> null
                }
            }
        }
        result.success(out)
    }

    // ------------------------------------------------------------------ Cells

    @SuppressLint("MissingPermission")
    private fun getCellInfo(result: MethodChannel.Result) {
        val tm = getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
        val base = HashMap<String, Any?>()
        base["operatorName"] = tm.networkOperatorName
        base["simOperatorName"] = tm.simOperatorName
        base["networkOperator"] = tm.networkOperator
        base["countryIso"] = tm.networkCountryIso
        base["simState"] = tm.simState
        base["hasLocationPermission"] = granted(Manifest.permission.ACCESS_FINE_LOCATION)
        base["hasPhonePermission"] = granted(Manifest.permission.READ_PHONE_STATE)
        base["networkType"] = try {
            if (granted(Manifest.permission.READ_PHONE_STATE) || Build.VERSION.SDK_INT < Build.VERSION_CODES.R)
                networkTypeName(tm.dataNetworkType) else null
        } catch (_: Throwable) { null }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                val ss = tm.signalStrength
                if (ss != null) {
                    val primary = ss.cellSignalStrengths.firstOrNull()
                    if (primary != null) {
                        base["signalDbm"] = v(primary.dbm)
                        base["signalLevel"] = primary.level
                    }
                }
            } catch (_: Throwable) {}
        }

        if (!granted(Manifest.permission.ACCESS_FINE_LOCATION)) {
            base["cells"] = emptyList<Any>()
            result.success(base)
            return
        }

        var done = false
        fun finish(cells: List<CellInfo>?) {
            main.post {
                if (done) return@post
                done = true
                base["cells"] = (cells ?: emptyList()).mapNotNull { mapCell(it) }
                result.success(base)
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                tm.requestCellInfoUpdate(Executors.newSingleThreadExecutor(),
                    object : TelephonyManager.CellInfoCallback() {
                        override fun onCellInfo(cellInfo: MutableList<CellInfo>) = finish(cellInfo)
                        override fun onError(errorCode: Int, detail: Throwable?) =
                            finish(try { tm.allCellInfo } catch (_: Throwable) { null })
                    })
                main.postDelayed({ finish(try { tm.allCellInfo } catch (_: Throwable) { null }) }, 2500)
            } catch (_: Throwable) {
                finish(try { tm.allCellInfo } catch (_: Throwable) { null })
            }
        } else {
            finish(try { tm.allCellInfo } catch (_: Throwable) { null })
        }
    }

    private fun v(i: Int): Int? = if (i == Int.MAX_VALUE || i == CellInfo.UNAVAILABLE) null else i
    private fun vl(l: Long): Long? = if (l == Long.MAX_VALUE || l == CellInfo.UNAVAILABLE_LONG) null else l

    private fun mapCell(ci: CellInfo): Map<String, Any?>? {
        val m = HashMap<String, Any?>()
        m["registered"] = ci.isRegistered
        when {
            ci is CellInfoLte -> {
                val id = ci.cellIdentity; val s = ci.cellSignalStrength
                m["type"] = "LTE"
                m["cid"] = v(id.ci)?.toLong(); m["tac"] = v(id.tac); m["pci"] = v(id.pci)
                m["arfcn"] = v(id.earfcn)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) { m["mcc"] = id.mccString; m["mnc"] = id.mncString }
                else { m["mcc"] = v(id.mcc)?.toString(); m["mnc"] = v(id.mnc)?.toString() }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) m["bands"] = id.bands.toList()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) m["bandwidth"] = v(id.bandwidth)
                m["dbm"] = v(s.dbm); m["rsrp"] = v(s.rsrp); m["rsrq"] = v(s.rsrq)
                m["sinr"] = v(s.rssnr); m["ta"] = v(s.timingAdvance)
                m["asu"] = v(s.asuLevel); m["level"] = s.level
            }
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && ci is CellInfoNr -> {
                val id = ci.cellIdentity as CellIdentityNr
                val s = ci.cellSignalStrength as CellSignalStrengthNr
                m["type"] = "NR"
                m["cid"] = vl(id.nci); m["tac"] = v(id.tac); m["pci"] = v(id.pci)
                m["arfcn"] = v(id.nrarfcn); m["mcc"] = id.mccString; m["mnc"] = id.mncString
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) m["bands"] = id.bands.toList()
                m["dbm"] = v(s.dbm); m["rsrp"] = v(s.ssRsrp); m["rsrq"] = v(s.ssRsrq)
                m["sinr"] = v(s.ssSinr); m["asu"] = v(s.asuLevel); m["level"] = s.level
            }
            ci is CellInfoWcdma -> {
                val id = ci.cellIdentity; val s = ci.cellSignalStrength
                m["type"] = "WCDMA"
                m["cid"] = v(id.cid)?.toLong(); m["tac"] = v(id.lac); m["pci"] = v(id.psc)
                m["arfcn"] = v(id.uarfcn)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) { m["mcc"] = id.mccString; m["mnc"] = id.mncString }
                else { m["mcc"] = v(id.mcc)?.toString(); m["mnc"] = v(id.mnc)?.toString() }
                m["dbm"] = v(s.dbm); m["asu"] = v(s.asuLevel); m["level"] = s.level
            }
            ci is CellInfoGsm -> {
                val id = ci.cellIdentity; val s = ci.cellSignalStrength
                m["type"] = "GSM"
                m["cid"] = v(id.cid)?.toLong(); m["tac"] = v(id.lac); m["pci"] = v(id.bsic)
                m["arfcn"] = v(id.arfcn)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) { m["mcc"] = id.mccString; m["mnc"] = id.mncString }
                else { m["mcc"] = v(id.mcc)?.toString(); m["mnc"] = v(id.mnc)?.toString() }
                m["dbm"] = v(s.dbm); m["asu"] = v(s.asuLevel); m["level"] = s.level
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) m["ta"] = v(s.timingAdvance)
            }
            else -> return null
        }
        return m
    }

    private fun networkTypeName(t: Int): String = when (t) {
        TelephonyManager.NETWORK_TYPE_NR -> "5G NR"
        TelephonyManager.NETWORK_TYPE_LTE -> "4G LTE"
        TelephonyManager.NETWORK_TYPE_HSPAP -> "3G HSPA+"
        TelephonyManager.NETWORK_TYPE_HSPA, TelephonyManager.NETWORK_TYPE_HSDPA,
        TelephonyManager.NETWORK_TYPE_HSUPA -> "3G HSPA"
        TelephonyManager.NETWORK_TYPE_UMTS -> "3G UMTS"
        TelephonyManager.NETWORK_TYPE_EDGE -> "2G EDGE"
        TelephonyManager.NETWORK_TYPE_GPRS -> "2G GPRS"
        TelephonyManager.NETWORK_TYPE_GSM -> "2G GSM"
        TelephonyManager.NETWORK_TYPE_IWLAN -> "Wi-Fi Calling"
        TelephonyManager.NETWORK_TYPE_UNKNOWN -> "No data"
        else -> "Cellular"
    }

    // ------------------------------------------------------------------- Wi-Fi connect

    @Suppress("DEPRECATION")
    private fun connectWifi(ssid: String, password: String, security: String, result: MethodChannel.Result) {
        val ssidBytes = ssid.toByteArray(Charsets.UTF_8)
        if (ssidBytes.isEmpty() || ssidBytes.size > 32) {
            result.error("bad_ssid", "SSID must be 1..32 bytes", null)
            return
        }
        val allowedSecurity = setOf("wpa3", "wpa2", "wpa", "wep", "owe", "eap", "open")
        if (!allowedSecurity.contains(security)) {
            result.error("bad_security", "Unsupported security type", null)
            return
        }

        val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        if (!wm.isWifiEnabled && Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) wm.isWifiEnabled = true

        if (security == "eap" || (security == "wep" && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)) {
            openIntent(Intent(Settings.ACTION_WIFI_SETTINGS))
            result.success("settings")
            return
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val b = WifiNetworkSuggestion.Builder().setSsid(ssid)
            when (security) {
                "wpa3" -> b.setWpa3Passphrase(password)
                "wpa2", "wpa" -> b.setWpa2Passphrase(password)
                "owe" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) b.setIsEnhancedOpen(true)
                else -> {}
            }
            val suggestion = b.build()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val intent = Intent(Settings.ACTION_WIFI_ADD_NETWORKS)
                intent.putParcelableArrayListExtra(Settings.EXTRA_WIFI_NETWORK_LIST, arrayListOf(suggestion))
                pendingWifiResult?.success("cancelled")
                pendingWifiResult = result
                startActivityForResult(intent, reqAddWifi)
            } else {
                val status = wm.addNetworkSuggestions(listOf(suggestion))
                result.success(if (status == WifiManager.STATUS_NETWORK_SUGGESTIONS_SUCCESS) "suggested" else "failed:$status")
                openIntent(Intent(Settings.Panel.ACTION_WIFI))
            }
            return
        }

        val conf = WifiConfiguration()
        conf.SSID = "\"" + ssid.replace("\"", "") + "\""
        when (security) {
            "wpa3", "wpa2", "wpa" -> conf.preSharedKey = "\"" + password.replace("\"", "") + "\""
            "wep" -> {
                conf.wepKeys[0] = "\"" + password.replace("\"", "") + "\""
                conf.wepTxKeyIndex = 0
                conf.allowedKeyManagement.set(WifiConfiguration.KeyMgmt.NONE)
                conf.allowedGroupCiphers.set(WifiConfiguration.GroupCipher.WEP40)
            }
            else -> conf.allowedKeyManagement.set(WifiConfiguration.KeyMgmt.NONE)
        }
        val netId = wm.addNetwork(conf)
        if (netId == -1) { result.success("failed:add"); return }
        wm.disconnect()
        val ok = wm.enableNetwork(netId, true)
        wm.reconnect()
        result.success(if (ok) "connecting" else "failed:enable")
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == reqAddWifi) {
            pendingWifiResult?.success(if (resultCode == RESULT_OK) "saved" else "cancelled")
            pendingWifiResult = null
        }
    }
}
