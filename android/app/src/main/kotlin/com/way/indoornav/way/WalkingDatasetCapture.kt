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
import android.os.Handler
import android.os.HandlerThread
import android.os.PowerManager
import android.os.SystemClock
import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.asin
import kotlin.math.sqrt

/** Foreground research recorder. Sensor data stays off the Flutter and positioning streams. */
internal class WalkingDatasetCapture(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "com.way.indoornav.way/walking_capture")
    private val directory = walkingDatasetDirectory(activity)
    private val manager = activity.getSystemService(SensorManager::class.java)
    private val power = activity.getSystemService(PowerManager::class.java)
    private var thread: HandlerThread? = null
    private var handler: Handler? = null
    @Volatile private var active = false
    private var current: Capture? = null // Owned by the worker.
    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            interrupt()
        }
    }

    init {
        val filter = IntentFilter(Intent.ACTION_SCREEN_OFF)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            activity.registerReceiver(screenReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            activity.registerReceiver(screenReceiver, filter)
        }
        channel.setMethodCallHandler { call, result ->
            if (call.method !in setOf("start", "status", "stop")) {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val rate = call.argument<Int>("rateHz")
            if (call.method == "start" && rate !in listOf(50, 100)) {
                result.error("invalidRate", "Choose 50 or 100 Hz.", null)
                return@setMethodCallHandler
            }
            if (handler == null) {
                if (call.method != "start") {
                    result.success(null)
                    return@setMethodCallHandler
                }
                val worker = HandlerThread("WAY walking capture").apply { start() }
                thread = worker
                handler = Handler(worker.looper)
            }
            val worker = checkNotNull(handler)
            worker.post {
                try {
                    when (call.method) {
                        "start" -> begin(checkNotNull(rate), worker)
                        "stop" -> current?.finish("stopped")
                    }
                    val state = current?.snapshot()
                    activity.runOnUiThread { result.success(state) }
                } catch (error: Exception) {
                    activity.runOnUiThread {
                        result.error("walkingCapture", error.message ?: "Capture failed.", null)
                    }
                }
            }
        }
    }

    fun setActive(value: Boolean) {
        active = value
        if (!value) interrupt()
    }

    private fun interrupt() {
        handler?.post { current?.finish("interrupted") }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        activity.unregisterReceiver(screenReceiver)
        setActive(false)
        thread?.quitSafely()
    }

    private fun begin(rate: Int, worker: Handler) {
        if (!active || power?.isInteractive != true) throw IOException("Keep WAY visible to start a trial.")
        if (current?.running == true) throw IOException("A trial is already recording.")
        if (!directory.isDirectory && !directory.mkdirs()) throw IOException("Local storage is unavailable.")
        val files = directory.listFiles() ?: throw IOException("Local storage is unavailable.")
        val saved = files.filter { WALKING_FILE_NAME.matches(it.name) }
        if (saved.size >= 500 || saved.sumOf { it.length() } > STORAGE_LIMIT - CAPTURE_LIMIT - 65536) {
            throw IOException("Dataset storage is full. Export and delete a saved trial to free space.")
        }
        // Drafts from a previous abandoned capture have no saved ground truth.
        files.filter {
            WALKING_DRAFT_NAME.matches(it.name) ||
                (it.name.endsWith(".pending") && WALKING_FILE_NAME.matches(it.name.removeSuffix(".pending")))
        }.forEach { it.delete() }
        current = null
        val capture = Capture(rate, worker, installId())
        current = capture
        if (!capture.register()) {
            capture.finish("unavailable")
            capture.file.delete()
            current = null
            throw IOException("The Android accelerometer could not be started.")
        }
        worker.postDelayed(capture.limit, DURATION_MS)
    }

    private fun installId(): String {
        val file = AtomicFile(File(activity.noBackupFilesDir, "walking_device_id"))
        if (file.baseFile.exists()) return file.readFully().decodeToString()
        val id = UUID.randomUUID().toString()
        val stream = file.startWrite()
        try {
            stream.write(id.encodeToByteArray())
            file.finishWrite(stream)
        } catch (error: IOException) {
            file.failWrite(stream)
            throw error
        }
        return id
    }

    private inner class Capture(val rate: Int, val worker: Handler, val deviceId: String) :
        SensorEventListener {
        val id = "walking-${UUID.randomUUID()}"
        val file = File(directory, "$id.draft")
        private val writer = file.outputStream().writer().buffered(32 * 1024)
        private val sensors = specs.associate { it.type to Observed(it, manager?.getDefaultSensor(it.type)) }
        private val start = SystemClock.elapsedRealtimeNanos()
        private val utcMillis = System.currentTimeMillis()
        private var end: Long? = null
        private var reason: String? = null
        private var lines = 0
        private var size = 0
        private val pose = mutableMapOf<Int, Pair<Long, Map<String, Any?>>>()
        val running get() = end == null
        val limit = Runnable { finish("limitReached") }

        fun register(): Boolean {
            val granted = Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
                activity.checkSelfPermission(Manifest.permission.ACTIVITY_RECOGNITION) ==
                PackageManager.PERMISSION_GRANTED
            for (sensor in sensors.values) {
                val hardware = sensor.hardware ?: continue
                if (sensor.spec.steps && !granted) {
                    sensor.status = "permissionRequired"
                    continue
                }
                val delay = if (sensor.spec.steps) SensorManager.SENSOR_DELAY_NORMAL else 1_000_000 / rate
                sensor.status = try {
                    if (manager?.registerListener(this, hardware, delay, 0, worker) == true) {
                        "streaming"
                    } else "registrationFailed"
                } catch (_: SecurityException) {
                    if (sensor.spec.steps) "permissionRequired" else "registrationFailed"
                }
            }
            return sensors[Sensor.TYPE_ACCELEROMETER]?.status == "streaming"
        }

        override fun onSensorChanged(event: SensorEvent) {
            val arrival = SystemClock.elapsedRealtimeNanos()
            if (!running) return
            if (!active) {
                finish("interrupted")
                return
            }
            val item = sensors[event.sensor.type] ?: return
            val time = event.timestamp
            val values = JSONArray()
            for (value in event.values) values.put(if (value.isFinite()) value.toDouble() else JSONObject.NULL)
            val row = JSONObject()
                .put("type", "sample")
                .put("sensor", item.spec.key)
                .put("timestampNanos", time)
                .put("arrivalNanos", arrival)
                .put("accuracy", event.accuracy)
                .put("values", values)
            val orientation = orientation(event.sensor.type, event.values)
            if (orientation != null) {
                row.put("orientation", JSONObject(orientation))
                if (time >= start && time <= arrival && time >= (pose[event.sensor.type]?.first ?: 0)) {
                    pose[event.sensor.type] = time to orientation
                }
            }
            val line = row.toString()
            if (size + line.length + 1 > CAPTURE_LIMIT || arrival - start >= DURATION_MS * 1_000_000L) {
                finish("limitReached")
                return
            }
            try {
                writer.write(line)
                writer.write("\n")
                size += line.length + 1
                lines++
                item.observe(time)
            } catch (_: IOException) {
                finish("storageError")
            }
        }

        override fun onAccuracyChanged(sensor: Sensor, accuracy: Int) = Unit

        fun finish(why: String) {
            if (!running) return
            end = SystemClock.elapsedRealtimeNanos()
            reason = why
            worker.removeCallbacks(limit)
            manager?.unregisterListener(this)
            try {
                writer.close()
            } catch (_: IOException) {
                reason = "storageError"
            }
            if (reason == "storageError") file.delete()
        }

        fun snapshot(): Map<String, Any?> {
            val now = end ?: SystemClock.elapsedRealtimeNanos()
            val display = orientationSources.firstNotNullOfOrNull { type ->
                pose[type]?.takeIf { now - it.first in 0..250_000_000L }
            }
            return mapOf(
                "id" to id, "running" to running, "sampleCount" to lines,
                "startNanos" to start, "endNanos" to end, "startedAtUtcMillis" to utcMillis,
                "durationNanos" to now - start, "endReason" to reason, "requestedRateHz" to rate,
                "orientation" to display?.second, "orientationTimestampNanos" to display?.first,
                "device" to mapOf(
                    "id" to deviceId, "manufacturer" to Build.MANUFACTURER, "brand" to Build.BRAND,
                    "model" to Build.MODEL, "device" to Build.DEVICE,
                    "androidRelease" to Build.VERSION.RELEASE, "androidSdk" to Build.VERSION.SDK_INT,
                ),
                "sensors" to sensors.values.associate { it.spec.key to it.snapshot() },
            )
        }
    }

    private class Observed(val spec: SensorSpec, val hardware: Sensor?) {
        var status = if (hardware == null) "missing" else "registrationFailed"
        private var count = 0
        private var first = Long.MAX_VALUE
        private var last = Long.MIN_VALUE

        fun observe(timestamp: Long) {
            count++
            first = minOf(first, timestamp)
            last = maxOf(last, timestamp)
        }

        fun snapshot(): Map<String, Any?> = mapOf(
            "status" to status, "androidType" to spec.type, "unit" to spec.unit,
            "valueLayout" to spec.layout, "sampleCount" to count,
            "firstTimestampNanos" to first.takeIf { count > 0 },
            "lastTimestampNanos" to last.takeIf { count > 0 },
            "observedHz" to if (!spec.steps && count > 1 && last > first) {
                (count - 1) * 1e9 / (last - first)
            } else null,
            "name" to hardware?.name, "vendor" to hardware?.vendor,
            "minDelayUs" to hardware?.minDelay, "maxDelayUs" to hardware?.maxDelay,
            "resolution" to hardware?.resolution, "reportingMode" to hardware?.reportingMode,
        )
    }

    private data class SensorSpec(
        val type: Int, val key: String, val unit: String, val layout: List<String>,
        val steps: Boolean = false,
    )

    private companion object {
        const val DURATION_MS = 120_000L
        const val CAPTURE_LIMIT = 32 * 1024 * 1024
        const val STORAGE_LIMIT = 256L * 1024 * 1024
        val axes = listOf("x", "y", "z")
        val vector = listOf("xSinHalfAngle", "ySinHalfAngle", "zSinHalfAngle", "cosHalfAngle?")
        val orientationSources = listOf(
            Sensor.TYPE_ROTATION_VECTOR, Sensor.TYPE_GAME_ROTATION_VECTOR, Sensor.TYPE_GRAVITY,
        )
        val specs = listOf(
            SensorSpec(Sensor.TYPE_ACCELEROMETER, "accelerometer", "m/s^2", axes),
            SensorSpec(Sensor.TYPE_GYROSCOPE, "gyroscope", "rad/s", axes),
            SensorSpec(Sensor.TYPE_LINEAR_ACCELERATION, "linearAcceleration", "m/s^2", axes),
            SensorSpec(Sensor.TYPE_GRAVITY, "gravity", "m/s^2", axes),
            SensorSpec(Sensor.TYPE_ROTATION_VECTOR, "rotationVector", "unitless",
                vector + "headingAccuracyRadians?"),
            SensorSpec(Sensor.TYPE_GAME_ROTATION_VECTOR, "gameRotationVector", "unitless", vector),
            SensorSpec(Sensor.TYPE_MAGNETIC_FIELD, "magnetometer", "uT", axes),
            SensorSpec(Sensor.TYPE_STEP_DETECTOR, "stepDetector", "event", listOf("value"), true),
            SensorSpec(Sensor.TYPE_STEP_COUNTER, "stepCounter", "stepsSinceBootWhileActive",
                listOf("cumulativeCount"), true),
        )

        fun orientation(type: Int, values: FloatArray): Map<String, Any?>? {
            if (type !in orientationSources || values.size < 3 ||
                !values[0].isFinite() || !values[1].isFinite() || !values[2].isFinite()) return null
            val x = values[0].toDouble()
            val y = values[1].toDouble()
            val z = values[2].toDouble()
            val xyz2 = x*x + y*y + z*z
            val upX: Double
            val upZ: Double
            val quaternion: List<Double>?
            val source: String
            if (type == Sensor.TYPE_GRAVITY) {
                val norm = sqrt(xyz2)
                if (norm < 1e-6) return null
                upX = x / norm
                upZ = z / norm
                quaternion = null
                source = "gravity"
            } else {
                val w = if (values.size >= 4) values[3].toDouble() else sqrt((1 - xyz2).coerceAtLeast(0.0))
                val norm2 = xyz2 + w*w
                if (!w.isFinite() || norm2 < 1e-12) return null
                val norm = sqrt(norm2)
                quaternion = listOf(x / norm, y / norm, z / norm, w / norm)
                upX = 2 * (x*z - y*w) / norm2
                upZ = 1 - 2 * (x*x + y*y) / norm2
                source = if (type == Sensor.TYPE_ROTATION_VECTOR) "rotationVector" else "gameRotationVector"
            }
            val incline = Math.toDegrees(acos(abs(upZ).coerceIn(0.0, 1.0)))
            // The direction of tilt has no stable interpretation with a flat screen.
            val roll = if (incline < 5.0) null else Math.toDegrees(asin(upX.coerceIn(-1.0, 1.0)))
            return mapOf(
                "source" to source, "quaternionXyzw" to quaternion, "inclinationDegrees" to incline,
                "rollDegrees" to roll, "rollState" to if (roll == null) "nearHorizontal" else "measured",
                "outsideRoll" to roll?.let { abs(it) > 35.0 },
            )
        }
    }
}

internal fun walkingDatasetDirectory(context: Context) = File(context.noBackupFilesDir, "walking_dataset")
internal val WALKING_FILE_NAME = Regex("walking-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\\.jsonl")
private val WALKING_DRAFT_NAME = Regex("walking-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\\.draft")
