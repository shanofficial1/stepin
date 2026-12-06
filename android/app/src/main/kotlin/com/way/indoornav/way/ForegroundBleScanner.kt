package com.way.indoornav.way

import android.Manifest
import android.app.Activity
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

internal class ForegroundBleScanner(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : EventChannel.StreamHandler {
    private val events = EventChannel(messenger, "com.way.indoornav.way/ble/events")
    private val actions = MethodChannel(messenger, "com.way.indoornav.way/ble/actions")
    private val power = activity.getSystemService(PowerManager::class.java)
    private val location = activity.getSystemService(LocationManager::class.java)
    private val bluetooth = activity.getSystemService(BluetoothManager::class.java)
    private val settings = ScanSettings.Builder()
        .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
        .build()

    private var active = false
    private var permissionRequestPending = false
    private var sink: EventChannel.EventSink? = null
    private var addresses = emptyMap<String, String>()
    private var names = emptyMap<String, String>()
    private var receiverRegistered = false
    private var lastState: Status? = null
    private var generation = 0L
    private var scan: Scan? = null
    private val recentStarts = ArrayDeque<Long>()
    private val handler = Handler(Looper.getMainLooper())
    private val resumeAfterQuota = Runnable { refresh() }

    private val environmentReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_SCREEN_OFF && power?.isInteractive != true) {
                stopWith(Status("inactive"))
            } else {
                refresh()
            }
        }
    }

    init {
        events.setStreamHandler(this)
        actions.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "requestPermissions" -> requestPermissions()
                    "appSettings" -> activity.startActivity(
                        Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.fromParts("package", activity.packageName, null),
                        ),
                    )
                    "bluetoothSettings" -> activity.startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                    "locationSettings" -> activity.startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS))
                    "retry" -> {
                        if (lastState?.name == "failed") lastState = null
                        refresh()
                    }
                    else -> {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                }
                result.success(null)
            } catch (error: ActivityNotFoundException) {
                result.error("settingsUnavailable", "Android settings could not be opened", null)
            } catch (error: SecurityException) {
                result.error("accessDenied", "Android denied the requested action", null)
            }
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        val filters = arguments as? Map<*, *>
        addresses = readFilter(filters?.get("addresses"))
        names = readFilter(filters?.get("advertisedNames"))
        sink = events
        if (addresses.isEmpty() && names.isEmpty()) {
            publish(Status("noBeacons"))
            return
        }
        registerEnvironmentReceiver()
        refresh()
    }

    override fun onCancel(arguments: Any?) {
        sink = null
        handler.removeCallbacks(resumeAfterQuota)
        stopScan()
        if (receiverRegistered) {
            activity.unregisterReceiver(environmentReceiver)
            receiverRegistered = false
        }
        addresses = emptyMap<String, String>()
        names = emptyMap<String, String>()
        lastState = null
    }

    private fun readFilter(value: Any?): Map<String, String> = buildMap {
        if (value is Map<*, *>) {
            for ((key, id) in value) {
                if (key is String && id is String) put(key, id)
            }
        }
    }

    fun dispose() {
        onCancel(null)
        actions.setMethodCallHandler(null)
        events.setStreamHandler(null)
    }

    fun setActive(value: Boolean) {
        if (active == value) return
        active = value
        refresh()
    }

    fun onRequestPermissionsResult(requestCode: Int) {
        if (requestCode != PERMISSION_REQUEST) return
        permissionRequestPending = false
        refresh()
    }

    private fun registerEnvironmentReceiver() {
        if (receiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(BluetoothAdapter.ACTION_STATE_CHANGED)
            addAction(LocationManager.MODE_CHANGED_ACTION)
        }
        // Bluetooth state broadcasts can originate from the privileged Bluetooth app.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            activity.registerReceiver(environmentReceiver, filter, Context.RECEIVER_EXPORTED)
        } else {
            activity.registerReceiver(environmentReceiver, filter)
        }
        receiverRegistered = true
    }

    private fun hasPermission(permission: String) =
        activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    private fun mayScan() =
        hasPermission(Manifest.permission.ACCESS_FINE_LOCATION) &&
            (Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                hasPermission(Manifest.permission.BLUETOOTH_SCAN))

    private fun requestPermissions() {
        if (!active || permissionRequestPending || mayScan()) return
        val missing = buildList {
            if (!hasPermission(Manifest.permission.ACCESS_FINE_LOCATION)) {
                add(Manifest.permission.ACCESS_COARSE_LOCATION)
                add(Manifest.permission.ACCESS_FINE_LOCATION)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                !hasPermission(Manifest.permission.BLUETOOTH_SCAN)
            ) {
                add(Manifest.permission.BLUETOOTH_SCAN)
            }
        }
        permissionRequestPending = true
        activity.requestPermissions(missing.toTypedArray(), PERMISSION_REQUEST)
    }

    private fun locationEnabled(): Boolean {
        val manager = location ?: return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) return manager.isLocationEnabled
        return manager.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
            manager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
    }

    private fun refresh() {
        handler.removeCallbacks(resumeAfterQuota)
        if (sink == null || (addresses.isEmpty() && names.isEmpty())) return
        val adapter = bluetooth?.adapter
        val unavailable = when {
            !active || power?.isInteractive != true -> "inactive"
            adapter == null || !activity.packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE) -> "unsupported"
            !mayScan() -> "permissionRequired"
            !adapter.isEnabled -> "bluetoothOff"
            !locationEnabled() -> "locationOff"
            else -> null
        }
        if (unavailable != null) {
            stopWith(Status(unavailable))
            return
        }
        if (scan != null || lastState?.name == "failed") return
        val scanner = adapter?.bluetoothLeScanner
        if (scanner == null) {
            stopWith(Status("bluetoothOff"))
            return
        }
        val now = SystemClock.elapsedRealtime()
        while (recentStarts.isNotEmpty() && now - recentStarts.first() > QUOTA_WINDOW_MS) {
            recentStarts.removeFirst()
        }
        // Android can silently ignore scans that exceed the default registration quota.
        if (recentStarts.size >= QUOTA_COUNT) {
            publish(Status("cooldown"))
            handler.postDelayed(resumeAfterQuota, recentStarts.first() + QUOTA_WINDOW_MS + 1 - now)
            return
        }
        recentStarts.addLast(now)
        startScan(scanner)
    }

    private fun startScan(scanner: BluetoothLeScanner) {
        val session = ++generation
        val startMicros = nowMicros()
        val callback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                if (scan?.callback !== this) return
                val address = result.device.address.uppercase(Locale.ROOT)
                val id = addresses[address] ?: result.scanRecord?.deviceName?.let(names::get)
                    ?: return
                val timestamp = result.timestampNanos / 1000
                if (timestamp < startMicros || timestamp > nowMicros()) return
                if (result.rssi !in -127..126) return
                sink?.success(
                    mapOf(
                        "kind" to "advertisement",
                        "beaconId" to id,
                        "rssiDbm" to result.rssi,
                        "timestampMicros" to timestamp,
                        "session" to session,
                    ),
                )
            }

            override fun onScanFailed(errorCode: Int) {
                if (scan?.callback === this) stopWith(Status("failed", errorCode = errorCode))
            }
        }
        // Keep the callback with its scanner so every stop targets its own registration.
        scan = Scan(scanner, callback)
        try {
            scanner.startScan(null, settings, callback)
            publish(Status("scanning", session, startMicros))
        } catch (error: SecurityException) {
            stopWith(Status("permissionRequired"))
        } catch (error: IllegalStateException) {
            stopWith(Status("failed"))
        }
    }

    private fun stopWith(status: Status) {
        handler.removeCallbacks(resumeAfterQuota)
        stopScan()
        publish(status)
    }

    private fun stopScan() {
        val previous = scan ?: return
        scan = null
        try {
            previous.scanner.stopScan(previous.callback)
        } catch (_: SecurityException) {
            // A permission can be revoked while the scanner is running.
        } catch (_: IllegalStateException) {
            // Android may already have shut down the adapter.
        }
    }

    private fun publish(status: Status) {
        if (status == lastState) return
        lastState = status
        sink?.success(
            mapOf(
                "kind" to "state",
                "status" to status.name,
                "clockMicros" to nowMicros(),
                "session" to status.session,
                "startMicros" to status.startMicros,
                "errorCode" to status.errorCode,
            ),
        )
    }

    private fun nowMicros() = SystemClock.elapsedRealtimeNanos() / 1000

    private data class Scan(val scanner: BluetoothLeScanner, val callback: ScanCallback)

    private data class Status(
        val name: String,
        val session: Long? = null,
        val startMicros: Long? = null,
        val errorCode: Int? = null,
    )

    private companion object {
        const val PERMISSION_REQUEST = 4101
        const val QUOTA_COUNT = 5
        const val QUOTA_WINDOW_MS = 30_000L
    }
}
