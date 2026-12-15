package com.way.indoornav.way

import android.content.Intent
import android.util.AtomicFile
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException

class MainActivity : FlutterActivity() {
    private var ble: ForegroundBleScanner? = null
    private var motion: ForegroundMotionSensors? = null
    private var nativeSteps: NativeStepReferences? = null
    private var motionFiles: MotionTrialFiles? = null
    private var walkingCapture: WalkingDatasetCapture? = null
    private var mapReferences: MethodChannel? = null
    private var resumed = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ble = ForegroundBleScanner(this, flutterEngine.dartExecutor.binaryMessenger)
        motion = ForegroundMotionSensors(this, flutterEngine.dartExecutor.binaryMessenger)
        nativeSteps = NativeStepReferences(this, flutterEngine.dartExecutor.binaryMessenger)
        motionFiles = MotionTrialFiles(this, flutterEngine.dartExecutor.binaryMessenger)
        walkingCapture = WalkingDatasetCapture(this, flutterEngine.dartExecutor.binaryMessenger)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val references = AtomicFile(File(noBackupFilesDir, "map_references.json"))
        val position = AtomicFile(File(noBackupFilesDir, "last_position.json"))
        val tuning = AtomicFile(File(noBackupFilesDir, "navigation_settings.json"))
        val mapDisplay = AtomicFile(File(noBackupFilesDir, "map_display.json"))
        val positioning = AtomicFile(File(noBackupFilesDir, "positioning_options.json"))
        val calibrationSelection = AtomicFile(File(noBackupFilesDir, "distance_calibration_selection.json"))
        val inAppCalibration = AtomicFile(File(noBackupFilesDir, "distance_calibration_in_app.json"))
        val manualCalibration = AtomicFile(File(noBackupFilesDir, "distance_calibration_manual.json"))
        mapReferences = MethodChannel(messenger, "com.way.indoornav.way/map_references",
            StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
        mapReferences?.setMethodCallHandler { call, result ->
            val target = when (call.method) {
                "read", "write" -> references
                "readPosition", "writePosition" -> position
                "readSettings", "writeSettings" -> tuning
                "readMapDisplay", "writeMapDisplay" -> mapDisplay
                "readPositioningOptions", "writePositioningOptions" -> positioning
                "readCalibrationSelection", "writeCalibrationSelection" -> calibrationSelection
                "readInAppCalibration", "writeInAppCalibration" -> inAppCalibration
                "readManualCalibration", "writeManualCalibration" -> manualCalibration
                else -> null
            }
            if (target == null) {
                result.notImplemented()
                return@setMethodCallHandler
            }
            try {
                if (call.method.startsWith("read")) {
                    val text = try {
                        target.readFully().decodeToString()
                    } catch (_: FileNotFoundException) {
                        null
                    }
                    result.success(text)
                } else {
                    val text = call.arguments as? String
                    if (text == null || text.length > 262144) {
                        result.error("invalid_reference_data", "Expected bounded JSON", null)
                        return@setMethodCallHandler
                    }
                    val stream = target.startWrite()
                    try {
                        stream.write(text.encodeToByteArray())
                        target.finishWrite(stream)
                    } catch (error: IOException) {
                        target.failWrite(stream)
                        throw error
                    }
                    result.success(null)
                }
            } catch (error: IOException) {
                result.error("reference_storage", error.message, null)
            }
        }
        updateAcquisition()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        ble?.dispose()
        ble = null
        motion?.dispose()
        motion = null
        nativeSteps?.dispose()
        nativeSteps = null
        motionFiles?.dispose()
        motionFiles = null
        walkingCapture?.dispose()
        walkingCapture = null
        mapReferences?.setMethodCallHandler(null)
        mapReferences = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        updateAcquisition()
    }

    override fun onPause() {
        resumed = false
        updateAcquisition()
        super.onPause()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        updateAcquisition(hasFocus)
    }

    private fun updateAcquisition(hasFocus: Boolean = hasWindowFocus()) {
        val active = resumed && hasFocus
        ble?.setActive(active)
        motion?.setActive(active)
        nativeSteps?.setActive(active)
        walkingCapture?.setActive(active)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        motionFiles?.onActivityResult(requestCode, resultCode, data?.data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        ble?.onRequestPermissionsResult(requestCode)
        nativeSteps?.onRequestPermissionsResult(requestCode)
    }
}
