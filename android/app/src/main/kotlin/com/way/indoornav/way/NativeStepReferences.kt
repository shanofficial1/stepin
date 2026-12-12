package com.way.indoornav.way

import android.Manifest
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/** Live comparison only. The production motion stream never sees these events. */
internal class NativeStepReferences(private val activity: Activity, messenger: BinaryMessenger) :
    EventChannel.StreamHandler {
    private val events = EventChannel(messenger, "com.way.indoornav.way/motion/native_steps")
    private val control = MethodChannel(messenger, "com.way.indoornav.way/motion/native_step_control")
    private val manager = activity.getSystemService(SensorManager::class.java)
    private val power = activity.getSystemService(PowerManager::class.java)
    private val sensors = mapOf(
        Sensor.TYPE_STEP_DETECTOR to ("detector" to manager?.getDefaultSensor(Sensor.TYPE_STEP_DETECTOR)),
        Sensor.TYPE_STEP_COUNTER to ("counter" to manager?.getDefaultSensor(Sensor.TYPE_STEP_COUNTER)),
    )
    private var sink: EventChannel.EventSink? = null
    private var active = false
    private var screenOff = false
    private var listener: Capture? = null
    private var permissionRequest: MethodChannel.Result? = null
    private var lastStatus: Map<String, String>? = null
    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            screenOff = intent.action == Intent.ACTION_SCREEN_OFF
            refresh()
        }
    }

    init {
        events.setStreamHandler(this)
        control.setMethodCallHandler { call, result ->
            when (call.method) {
                "requestPermission" -> requestPermission(result)
                else -> result.notImplemented()
            }
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        onCancel(null)
        sink = events
        screenOff = power?.isInteractive != true
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            activity.registerReceiver(screenReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            activity.registerReceiver(screenReceiver, filter)
        }
        refresh()
    }

    override fun onCancel(arguments: Any?) {
        if (sink == null) return
        sink = null
        stop()
        lastStatus = null
        activity.unregisterReceiver(screenReceiver)
    }

    fun setActive(value: Boolean) {
        active = value
        refresh()
    }

    private fun permitted() = Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
        activity.checkSelfPermission(Manifest.permission.ACTIVITY_RECOGNITION) ==
        PackageManager.PERMISSION_GRANTED

    private fun requestPermission(result: MethodChannel.Result) {
        if (sensors.values.all { it.second == null }) {
            result.success("missing")
        } else if (permitted()) {
            result.success("granted")
        } else if (permissionRequest != null || !active) {
            result.success("unavailable")
        } else {
            permissionRequest = result
            activity.requestPermissions(arrayOf(Manifest.permission.ACTIVITY_RECOGNITION), REQUEST)
        }
    }

    fun onRequestPermissionsResult(request: Int) {
        if (request != REQUEST) return
        permissionRequest?.success(if (permitted()) "granted" else "denied")
        permissionRequest = null
        refresh()
    }

    private fun foreground() = active && !screenOff && power?.isInteractive == true

    private fun refresh() {
        val output = sink ?: return
        val granted = permitted()
        val running = foreground()
        if (!running || !granted) {
            stop()
        } else if (listener == null) {
            val capture = Capture(SystemClock.elapsedRealtimeNanos())
            listener = capture
            for ((type, entry) in sensors) {
                val sensor = entry.second ?: continue
                try {
                    if (manager?.registerListener(capture, sensor, SensorManager.SENSOR_DELAY_NORMAL) == true) {
                        capture.registered.add(type)
                    }
                } catch (_: SecurityException) {
                    // A permission change can race registration.
                }
            }
        }
        val status = sensors.map { (type, entry) ->
            entry.first to when {
                entry.second == null -> "missing"
                !permitted() -> "permissionRequired"
                !running -> "inactive"
                listener?.registered?.contains(type) == true -> "streaming"
                else -> "failed"
            }
        }.toMap()
        if (status == lastStatus) return
        lastStatus = status
        output.success(mapOf("kind" to "state", "clockNanos" to SystemClock.elapsedRealtimeNanos(),
            "sensors" to status))
    }

    private fun stop() {
        val capture = listener ?: return
        listener = null
        manager?.unregisterListener(capture)
    }

    fun dispose() {
        onCancel(null)
        permissionRequest?.success("unavailable")
        permissionRequest = null
        control.setMethodCallHandler(null)
        events.setStreamHandler(null)
    }

    private inner class Capture(private val startNanos: Long) : SensorEventListener {
        val registered = mutableSetOf<Int>()

        override fun onSensorChanged(event: SensorEvent) {
            val arrival = SystemClock.elapsedRealtimeNanos()
            val type = event.sensor.type
            if (listener !== this || !foreground() || type !in registered ||
                event.timestamp > arrival || event.values.isEmpty()) return
            // The initial cumulative on-change event may carry its last update time.
            if (type == Sensor.TYPE_STEP_DETECTOR && event.timestamp < startNanos) return
            val value = event.values[0]
            if (!value.isFinite() || value < 0 || (type == Sensor.TYPE_STEP_DETECTOR && value != 1f)) return
            sink?.success(mapOf("kind" to sensors.getValue(type).first, "timeNanos" to event.timestamp,
                "arrivalNanos" to arrival, "value" to value.toLong()))
        }

        override fun onAccuracyChanged(sensor: Sensor, accuracy: Int) = Unit
    }

    private companion object {
        const val REQUEST = 5706
    }
}
