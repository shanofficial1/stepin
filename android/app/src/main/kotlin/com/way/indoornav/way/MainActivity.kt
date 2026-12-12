package com.way.indoornav.way

import android.content.Intent
import android.util.AtomicFile
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.io.IOException

class MainActivity : FlutterActivity() {
    private var ble: ForegroundBleScanner? = null
    private var motion: ForegroundMotionSensors? = null
    private var nativeSteps: NativeStepReferences? = null
    private var motionFiles: MotionTrialFiles? = null
    private var mapReferences: MethodChannel? = null
    private var resumed = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ble = ForegroundBleScanner(this, flutterEngine.dartExecutor.binaryMessenger)
        motion = ForegroundMotionSensors(this, flutterEngine.dartExecutor.binaryMessenger)
        nativeSteps = NativeStepReferences(this, flutterEngine.dartExecutor.binaryMessenger)
        motionFiles = MotionTrialFiles(this, flutterEngine.dartExecutor.binaryMessenger)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val references = AtomicFile(File(noBackupFilesDir, "map_references.json"))
        mapReferences = MethodChannel(messenger, "com.way.indoornav.way/map_references",
            StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
        mapReferences?.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "read" -> result.success(if (references.baseFile.exists()) {
                        references.readFully().decodeToString()
                    } else null)
                    "write" -> {
                        val text = call.arguments as? String
                        if (text == null) {
                            result.error("invalid_reference_data", "Expected reference JSON", null)
                        } else {
                            val stream = references.startWrite()
                            try {
                                stream.write(text.encodeToByteArray())
                                references.finishWrite(stream)
                            } catch (error: IOException) {
                                references.failWrite(stream)
                                throw error
                            }
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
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
