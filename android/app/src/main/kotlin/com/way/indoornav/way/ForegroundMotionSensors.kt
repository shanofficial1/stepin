package com.way.indoornav.way

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

internal class ForegroundMotionSensors(activity: Activity, messenger: BinaryMessenger) :
    EventChannel.StreamHandler {
    private val context = activity
    private val channel = EventChannel(messenger, "com.way.indoornav.way/motion/events")
    private val manager = activity.getSystemService(SensorManager::class.java)
    private val power = activity.getSystemService(PowerManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private val sensors = mapOf(
        Sensor.TYPE_ACCELEROMETER to "accelerometer",
        Sensor.TYPE_LINEAR_ACCELERATION to "linearAcceleration",
        Sensor.TYPE_GYROSCOPE to "gyroscope",
        Sensor.TYPE_ROTATION_VECTOR to "rotationVector",
        Sensor.TYPE_MAGNETIC_FIELD to "magnetometer",
    ).mapValues { (type, name) -> name to manager?.getDefaultSensor(type) }
    private val pending = ArrayList<List<Any>>(MAX_BATCH_SIZE)
    private var batchId = 0L
    private val flush = Runnable { sendBatch() }
    private var sink: EventChannel.EventSink? = null
    private var active = false
    private var screenOff = false
    private var generation = 0L
    private var session: Session? = null
    private var published = false

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            screenOff = intent.action == Intent.ACTION_SCREEN_OFF
            refresh()
        }
    }

    init {
        channel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        onCancel(null)
        sink = events
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(screenReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(screenReceiver, filter)
        }
        screenOff = power?.isInteractive != true
        refresh()
    }

    override fun onCancel(arguments: Any?) {
        if (sink == null) return
        sink = null
        stop()
        context.unregisterReceiver(screenReceiver)
        published = false
    }

    fun dispose() {
        onCancel(null)
        channel.setStreamHandler(null)
    }

    fun setActive(value: Boolean) {
        active = value
        refresh()
    }

    private fun refresh() {
        if (sink == null) return
        if (!active || screenOff || power?.isInteractive != true) {
            if (session != null || !published) {
                stop()
                publish()
            }
        } else if (session == null) {
            val next = Session(++generation, SystemClock.elapsedRealtimeNanos())
            session = next
            for ((type, entry) in sensors) {
                val sensor = entry.second ?: continue
                val period = if (type == Sensor.TYPE_MAGNETIC_FIELD) 100_000 else PERIOD_MICROS
                if (manager?.registerListener(next, sensor, period, handler) == true) {
                    next.registered.add(type)
                }
            }
            publish()
        }
    }

    private fun stop() {
        handler.removeCallbacks(flush)
        // Forward samples taken before the foreground gate closed, then retire the session.
        val previous = session
        sendBatch()
        pending.clear()
        session = null
        if (previous != null) manager?.unregisterListener(previous)
    }

    private fun publish() {
        val current = session
        val availability = sensors.map { (type, entry) ->
            val (name, sensor) = entry
            name to when {
                sensor == null -> "missing"
                current == null -> "available"
                type in current.registered -> "streaming"
                else -> "failed"
            }
        }.toMap()
        published = true
        sink?.success(mapOf(
            "kind" to "state",
            "session" to current?.generation,
            "startNanos" to current?.startNanos,
            "clockNanos" to SystemClock.elapsedRealtimeNanos(),
            "sensors" to availability,
            "device" to mapOf("manufacturer" to Build.MANUFACTURER, "model" to Build.MODEL,
                "androidApi" to Build.VERSION.SDK_INT, "androidVersion" to Build.VERSION.RELEASE),
        ))
    }

    private fun sendBatch() {
        val current = session ?: return
        if (pending.isEmpty()) return
        sink?.success(mapOf(
            "kind" to "samples",
            "session" to current.generation,
            "clockNanos" to SystemClock.elapsedRealtimeNanos(),
            "samples" to pending,
            "includesArrivalNanos" to true,
            "includesAccuracy" to true,
            "batchId" to ++batchId,
        ))
        pending.clear()
    }

    private inner class Session(val generation: Long, val startNanos: Long) : SensorEventListener {
        val registered = mutableSetOf<Int>()

        override fun onSensorChanged(event: SensorEvent) {
            val arrivalNanos = SystemClock.elapsedRealtimeNanos()
            if (session !== this || !active || screenOff || power?.isInteractive != true) return
            val type = event.sensor.type
            if (type !in registered || event.timestamp < startNanos) return
            val name = sensors[type]?.first ?: return
            val count = if (type == Sensor.TYPE_ROTATION_VECTOR) minOf(event.values.size, 5) else 3
            if (event.values.size < count) return
            val sample = ArrayList<Any>(count + 4)
            sample.add(name)
            sample.add(event.timestamp)
            sample.add(arrivalNanos)
            for (i in 0 until count) sample.add(event.values[i].toDouble())
            sample.add(event.accuracy)
            if (pending.isEmpty()) handler.postDelayed(flush, BATCH_MILLIS)
            pending.add(sample)
            if (pending.size >= MAX_BATCH_SIZE) {
                handler.removeCallbacks(flush)
                sendBatch()
            }
        }

        override fun onAccuracyChanged(sensor: Sensor, accuracy: Int) = Unit
    }

    private companion object {
        const val PERIOD_MICROS = 20_000
        const val BATCH_MILLIS = 40L
        const val MAX_BATCH_SIZE = 64
    }
}
