package com.warpshield.vpn

import android.Manifest
import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.service.quicksettings.TileService
import android.content.ComponentName
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.net.ConnectivityManager
import android.net.Network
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
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.sqrt

/**
 * Native bridge for:
 *  - cross-app hardening (FLAG_SECURE screen privacy, tapjacking protection, sensitive clipboard)
 *  - real hardware sensors (magnetometer EMF µT, compass heading degrees, ambient lux)
 *  - Wi-Fi-bound LAN & CCTV discovery (ONVIF, SSDP, mDNS, XMeye, Hikvision SADP, Dahua, Tuya + TCP banners)
 *  - real cell tower / radio telemetry from TelephonyManager
 *  - detailed current Wi-Fi radio info & in-app Wi-Fi connection
 */
class MainActivity : FlutterActivity() {

    companion object {
        const val ACTION_TOGGLE_VPN = "com.warpshield.vpn.ACTION_TOGGLE_VPN"
    }

    private val channelName = "com.warpshield.vpn/native"
    private val sensorEventChannelName = "com.warpshield.vpn/sensors"
    private val prefsName = "warp_shield_native_sec"
    private val keyScreenSecure = "flag_secure_enabled"
    private val reqAddWifi = 7712
    private var pendingWifiResult: MethodChannel.Result? = null
    private var pendingTileToggle = false
    private var nativeMethodChannel: MethodChannel? = null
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
        if (intent?.action == ACTION_TOGGLE_VPN) {
            pendingTileToggle = true
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == ACTION_TOGGLE_VPN) {
            if (nativeMethodChannel != null) {
                nativeMethodChannel?.invokeMethod("onTileToggle", null)
            } else {
                pendingTileToggle = true
            }
        }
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
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        ch.setMethodCallHandler { call, result -> handle(call, result) }
        nativeMethodChannel = ch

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
                "scanLanDevices" -> scanLanDevices(result)
                "getLaunchableApps" -> getLaunchableApps(result)
                "consumePendingTileToggle" -> {
                    val v = pendingTileToggle
                    pendingTileToggle = false
                    result.success(v)
                }
                "refreshTile" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                        try {
                            TileService.requestListeningState(
                                applicationContext,
                                ComponentName(applicationContext, WarpTileService::class.java)
                            )
                        } catch (_: Throwable) {}
                    }
                    result.success(true)
                }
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

    private fun getLaunchableApps(result: MethodChannel.Result) {
        Executors.newSingleThreadExecutor().execute {
            try {
                val pm = packageManager
                val launcherIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                val resolved = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    pm.queryIntentActivities(launcherIntent, PackageManager.ResolveInfoFlags.of(0L))
                } else {
                    @Suppress("DEPRECATION")
                    pm.queryIntentActivities(launcherIntent, 0)
                }
                val seen = HashSet<String>()
                val list = ArrayList<Map<String, Any>>()
                for (ri in resolved) {
                    val pkg = ri.activityInfo?.packageName ?: continue
                    if (pkg == packageName || !seen.add(pkg)) continue
                    val label = ri.loadLabel(pm)?.toString()?.trim().takeUnless { it.isNullOrEmpty() } ?: pkg
                    val appFlags = ri.activityInfo?.applicationInfo?.flags ?: 0
                    val isSystem = (appFlags and ApplicationInfo.FLAG_SYSTEM) != 0
                    list.add(mapOf("packageName" to pkg, "label" to label, "isSystem" to isSystem))
                }
                list.sortBy { it["label"].toString().lowercase() }
                main.post { result.success(list) }
            } catch (_: Throwable) {
                main.post { result.success(emptyList<Any>()) }
            }
        }
    }

    // ------------------------------------------------------------------- LAN & CCTV Scanner

    private fun findWifiNetwork(): Pair<Network?, String?> {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        @Suppress("DEPRECATION")
        for (net in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(net) ?: continue
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                val lp = cm.getLinkProperties(net)
                val ip = lp?.linkAddresses
                    ?.map { it.address }
                    ?.firstOrNull { it is Inet4Address && !it.isLoopbackAddress }
                    ?.hostAddress
                return Pair(net, ip)
            }
        }
        return Pair(null, null)
    }

    private fun readArpTable(): Map<String, String> {
        val map = HashMap<String, String>()
        try {
            val f = File("/proc/net/arp")
            if (!f.canRead()) return map
            f.bufferedReader().useLines { lines ->
                lines.drop(1).forEach { line ->
                    val parts = line.trim().split(Regex("\\s+"))
                    if (parts.size >= 4) {
                        val ip = parts[0]
                        val mac = parts[3].lowercase()
                        if (mac != "00:00:00:00:00:00" && mac.length == 17) {
                            map[ip] = mac
                        }
                    }
                }
            }
        } catch (_: Throwable) {}
        return map
    }

    private fun scanLanDevices(result: MethodChannel.Result) {
        Executors.newSingleThreadExecutor().execute {
            try {
                val (wifiNet, localIp) = findWifiNetwork()
                if (wifiNet == null || localIp == null) {
                    main.post {
                        result.success(mapOf(
                            "connected" to false,
                            "localIp" to null,
                            "devices" to emptyList<Any>()
                        ))
                    }
                    return@execute
                }

                val parts = localIp.split(".")
                if (parts.size != 4) {
                    main.post { result.success(mapOf("connected" to false, "devices" to emptyList<Any>())) }
                    return@execute
                }
                val prefix = "${parts[0]}.${parts[1]}.${parts[2]}"
                val myHost = parts[3].toIntOrNull() ?: -1

                val openPortsByIp = ConcurrentHashMap<String, MutableList<Int>>()
                val bannersByIp = ConcurrentHashMap<String, MutableList<String>>()
                val tagsByIp = ConcurrentHashMap<String, MutableSet<String>>()

                fun addTag(ip: String, tag: String) {
                    tagsByIp.computeIfAbsent(ip) { Collections.synchronizedSet(LinkedHashSet()) }.add(tag)
                }
                fun addBanner(ip: String, b: String) {
                    if (b.isBlank()) return
                    bannersByIp.computeIfAbsent(ip) { Collections.synchronizedList(ArrayList()) }.add(b)
                }

                // 1) Multi-protocol CCTV UDP discovery bound to Wi-Fi network (bypasses VPN!)
                val udpThread = Thread {
                    runUdpCameraDiscovery(wifiNet, prefix, ::addTag, ::addBanner)
                }
                udpThread.start()

                // 2) Fast parallel TCP scan of 254 LAN hosts across 15 CCTV/IoT/Web ports
                val cctvPorts = listOf(554, 8554, 8000, 8899, 34567, 37777, 2020, 8800, 5000, 5050, 6668, 8080, 8081, 81, 80, 443)
                val pool = Executors.newFixedThreadPool(48)
                for (h in 1..254) {
                    if (h == myHost) continue
                    val targetIp = "$prefix.$h"
                    pool.submit {
                        for (port in cctvPorts) {
                            try {
                                val sock = wifiNet.socketFactory.createSocket()
                                try {
                                    sock.soTimeout = 450
                                    sock.connect(InetSocketAddress(targetIp, port), 500)
                                    openPortsByIp.computeIfAbsent(targetIp) {
                                        Collections.synchronizedList(ArrayList())
                                    }.add(port)
                                    probeBanner(sock, targetIp, port, ::addBanner)
                                } finally {
                                    try { sock.close() } catch (_: Throwable) {}
                                }
                            } catch (_: Throwable) {}
                        }
                    }
                }
                pool.shutdown()
                pool.awaitTermination(12, TimeUnit.SECONDS)
                try { udpThread.join(2500) } catch (_: Throwable) {}

                val arp = readArpTable()
                val allIps = LinkedHashSet<String>().apply {
                    addAll(openPortsByIp.keys)
                    addAll(tagsByIp.keys)
                    addAll(arp.keys.filter { it.startsWith("$prefix.") && it != localIp })
                }

                val devices = allIps.map { ip ->
                    val ports = (openPortsByIp[ip] ?: emptyList()).distinct().sorted()
                    val banners = (bannersByIp[ip] ?: emptyList()).distinct()
                    val tags = (tagsByIp[ip] ?: emptySet()).toList()
                    val mac = arp[ip]
                    val hostName = try {
                        val addr = InetAddress.getByName(ip)
                        val hn = addr.canonicalHostName
                        if (hn != ip) hn else null
                    } catch (_: Throwable) { null }

                    mapOf(
                        "ip" to ip,
                        "mac" to mac,
                        "hostname" to hostName,
                        "ports" to ports,
                        "banners" to banners,
                        "tags" to tags
                    )
                }.sortedBy { ip ->
                    ip["ip"].toString().split(".").lastOrNull()?.toIntOrNull() ?: 999
                }

                main.post {
                    result.success(mapOf(
                        "connected" to true,
                        "localIp" to localIp,
                        "subnet" to "$prefix.0/24",
                        "devices" to devices
                    ))
                }
            } catch (_: Throwable) {
                main.post {
                    result.success(mapOf("connected" to false, "devices" to emptyList<Any>()))
                }
            }
        }
    }

    private fun probeBanner(
        sock: Socket,
        ip: String,
        port: Int,
        addBanner: (String, String) -> Unit
    ) {
        try {
            if (port == 554 || port == 8554) {
                val out = sock.getOutputStream()
                out.write("OPTIONS rtsp://$ip:$port/ RTSP/1.0\r\nCSeq: 1\r\n\r\n".toByteArray())
                out.flush()
                val reader = BufferedReader(InputStreamReader(sock.getInputStream()))
                val line = reader.readLine()
                if (!line.isNullOrBlank()) addBanner(ip, "RTSP: ${line.take(60)}")
            } else if (port == 80 || port == 81 || port == 8080 || port == 8081 || port == 8800 || port == 8899 || port == 5000) {
                val out = sock.getOutputStream()
                out.write("GET / HTTP/1.0\r\nHost: $ip\r\nConnection: close\r\n\r\n".toByteArray())
                out.flush()
                val buf = ByteArray(1536)
                val read = sock.getInputStream().read(buf)
                if (read > 0) {
                    val txt = String(buf, 0, read, Charsets.UTF_8)
                    Regex("Server:\\s*([^\\r\\n]+)", RegexOption.IGNORE_CASE).find(txt)?.groupValues?.getOrNull(1)?.let {
                        addBanner(ip, "Server: ${it.trim().take(50)}")
                    }
                    Regex("WWW-Authenticate:\\s*([^\\r\\n]+)", RegexOption.IGNORE_CASE).find(txt)?.groupValues?.getOrNull(1)?.let {
                        addBanner(ip, "Auth: ${it.trim().take(50)}")
                    }
                    Regex("<title>\\s*([^<]{1,60})\\s*</title>", RegexOption.IGNORE_CASE).find(txt)?.groupValues?.getOrNull(1)?.let {
                        addBanner(ip, "Title: ${it.trim()}")
                    }
                }
            }
        } catch (_: Throwable) {}
    }

    private fun runUdpCameraDiscovery(
        wifiNet: Network,
        subnetPrefix: String,
        addTag: (String, String) -> Unit,
        addBanner: (String, String) -> Unit
    ) {
        val sockets = mutableListOf<DatagramSocket>()
        try {
            val probeSock = DatagramSocket()
            probeSock.broadcast = true
            probeSock.soTimeout = 350
            wifiNet.bindSocket(probeSock)
            sockets.add(probeSock)

            // 1. ONVIF WS-Discovery (port 3702)
            val onvif = ("<?xml version=\"1.0\" encoding=\"UTF-8\"?>" +
                "<e:Envelope xmlns:e=\"http://www.w3.org/2003/05/soap-envelope\" " +
                "xmlns:w=\"http://schemas.xmlsoap.org/ws/2004/08/addressing\" " +
                "xmlns:d=\"http://schemas.xmlsoap.org/ws/2005/04/discovery\" " +
                "xmlns:dn=\"http://www.onvif.org/ver10/network/wsdl\">" +
                "<e:Header><w:MessageID>uuid:11111111-2222-3333-4444-555555555555</w:MessageID>" +
                "<w:To>urn:schemas-xmlsoap-org:ws:2005:04:discovery</w:To>" +
                "<w:Action>http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</w:Action></e:Header>" +
                "<e:Body><d:Probe><d:Types>dn:NetworkVideoTransmitter</d:Types></d:Probe></e:Body></e:Envelope>").toByteArray()
            probeSock.send(DatagramPacket(onvif, onvif.size, InetAddress.getByName("239.255.255.250"), 3702))

            // 2. SSDP / UPnP (port 1900)
            val ssdp = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: ssdp:all\r\n\r\n".toByteArray()
            probeSock.send(DatagramPacket(ssdp, ssdp.size, InetAddress.getByName("239.255.255.250"), 1900))

            // 3. Hikvision SADP inquiry (239.255.255.250:37020)
            val sadp = "<?xml version=\"1.0\" encoding=\"utf-8\"?><Probe><Uuid>11111111-2222-3333-4444-555555555555</Uuid><Types>inquiry</Types></Probe>".toByteArray()
            probeSock.send(DatagramPacket(sadp, sadp.size, InetAddress.getByName("239.255.255.250"), 37020))

            // 4. XMeye / ICSee / Sofia UDP discovery (34569)
            val xmeye = byteArrayOf(0xff.toByte(), 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xfa.toByte(), 0x05, 0x00, 0x00, 0x00, 0x00)
            val bcastAddr = InetAddress.getByName("$subnetPrefix.255")
            probeSock.send(DatagramPacket(xmeye, xmeye.size, bcastAddr, 34569))
            probeSock.send(DatagramPacket(xmeye, xmeye.size, InetAddress.getByName("255.255.255.255"), 34569))

            // 5. Dahua / Imou discovery (37810)
            val dahua = "{\"method\":\"DHDiscover.search\",\"params\":{\"mac\":\"\",\"uni\":1}}".toByteArray()
            probeSock.send(DatagramPacket(dahua, dahua.size, InetAddress.getByName("239.255.255.250"), 37810))
            probeSock.send(DatagramPacket(dahua, dahua.size, bcastAddr, 37810))

            // 6. Tuya / SmartLife broadcast listener on 6666 (plain JSON heartbeats)
            val tuyaSock = try {
                DatagramSocket(6666).apply {
                    soTimeout = 300
                    reuseAddress = true
                }
            } catch (_: Throwable) { null }
            tuyaSock?.let { sockets.add(it) }

            val buf = ByteArray(2048)
            val deadline = System.currentTimeMillis() + 2200L
            while (System.currentTimeMillis() < deadline) {
                try {
                    val pkt = DatagramPacket(buf, buf.size)
                    probeSock.receive(pkt)
                    val ip = pkt.address.hostAddress ?: continue
                    val body = String(pkt.data, 0, pkt.length, Charsets.UTF_8)
                    val low = body.lowercase()
                    when {
                        low.contains("onvif") || low.contains("networkvideotransmitter") || low.contains("xaddrs") -> {
                            addTag(ip, "ONVIF")
                            Regex("https?://[^\\s<\"]+").find(body)?.value?.let { addBanner(ip, "ONVIF: $it") }
                        }
                        low.contains("sadp") || low.contains("hikvision") || low.contains("devicedescription") -> {
                            addTag(ip, "Hikvision SADP")
                        }
                        low.contains("dhdiscover") || low.contains("dahua") -> {
                            addTag(ip, "Dahua")
                        }
                        pkt.port == 34569 || low.contains("netsurveillance") || low.contains("xmeye") -> {
                            addTag(ip, "XMeye/ICSee")
                        }
                        else -> {
                            addTag(ip, "SSDP/UPnP")
                            Regex("SERVER:\\s*([^\\r\\n]+)", RegexOption.IGNORE_CASE).find(body)?.groupValues?.getOrNull(1)?.let {
                                addBanner(ip, it.trim().take(60))
                            }
                        }
                    }
                } catch (_: Throwable) {}

                if (tuyaSock != null) {
                    try {
                        val tp = DatagramPacket(buf, buf.size)
                        tuyaSock.receive(tp)
                        val ip = tp.address.hostAddress ?: continue
                        addTag(ip, "Tuya IoT")
                    } catch (_: Throwable) {}
                }
            }
        } catch (_: Throwable) {
        } finally {
            sockets.forEach { try { it.close() } catch (_: Throwable) {} }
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
