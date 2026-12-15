package com.way.indoornav.way

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

internal class MotionTrialFiles(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "com.way.indoornav.way/motion/files")
    private val directory = File(activity.noBackupFilesDir, "motion_trials")
    private val pdrDirectory = File(activity.noBackupFilesDir, "pdr_trials")
    private val fusionDirectory = File(activity.noBackupFilesDir, "fusion_trials")
    private val stepDirectory = File(activity.noBackupFilesDir, "step_trials")
    private val fingerprintDirectory = File(activity.noBackupFilesDir, "fingerprint_trials")
    private val monitorDirectory = File(activity.noBackupFilesDir, "positioning_monitor_trials")
    private val walkingDirectory = walkingDatasetDirectory(activity)
    private val worker = Executors.newSingleThreadExecutor()
    private var export: Export? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "directory" -> result.success(directory.absolutePath)
                "pdrDirectory" -> result.success(pdrDirectory.absolutePath)
                "fusionDirectory" -> result.success(fusionDirectory.absolutePath)
                "stepDirectory" -> result.success(stepDirectory.absolutePath)
                "fingerprintDirectory" -> result.success(fingerprintDirectory.absolutePath)
                "positioningMonitorDirectory" -> result.success(monitorDirectory.absolutePath)
                "walkingDirectory" -> result.success(walkingDirectory.absolutePath)
                "export", "exportPdr", "exportFusion", "exportStep", "exportWalking", "exportFingerprint", "exportPositioningMonitor" -> {
                    val (source, pattern) = when (call.method) {
                        "exportPdr" -> pdrDirectory to PDR_FILE_NAME
                        "exportFusion" -> fusionDirectory to FUSION_FILE_NAME
                        "exportStep" -> stepDirectory to STEP_FILE_NAME
                        "exportFingerprint" -> fingerprintDirectory to FINGERPRINT_FILE_NAME
                        "exportPositioningMonitor" -> monitorDirectory to MONITOR_FILE_NAME
                        "exportWalking" -> walkingDirectory to WALKING_FILE_NAME
                        else -> directory to FILE_NAME
                    }
                    val csv = call.method in setOf("exportPdr", "exportFusion", "exportStep", "exportFingerprint", "exportPositioningMonitor")
                    val name = call.arguments as? String
                    if (name == null || !pattern.matches(name)) {
                        result.error("invalidTrial", "Invalid motion trial name", null)
                    } else {
                        openExport(listOf(File(source, name)), name,
                            if (csv) "text/csv" else "application/x-ndjson", result)
                    }
                }
                "exportWalkingZip" -> {
                    val names = call.arguments as? List<*>
                    if (names.isNullOrEmpty() || names.any { it !is String || !WALKING_FILE_NAME.matches(it) }) {
                        result.error("invalidTrial", "Select valid walking recordings.", null)
                    } else {
                        openExport(names.distinct().map { File(walkingDirectory, it as String) },
                            "way-walking-dataset.zip", "application/zip", result)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun openExport(files: List<File>, name: String, mime: String, result: MethodChannel.Result) {
        if (export != null) {
            result.error("exportPending", "A motion trial export is already in progress", null)
            return
        }
        export = Export(files, mime == "application/zip", result)
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mime
            putExtra(Intent.EXTRA_TITLE, name)
        }
        try {
            activity.startActivityForResult(intent, REQUEST_EXPORT)
        } catch (_: ActivityNotFoundException) {
            export = null
            result.error("pickerUnavailable", "Android's file picker is unavailable", null)
        }
    }

    fun onActivityResult(request: Int, code: Int, uri: Uri?) {
        val current = export ?: return
        if (request != REQUEST_EXPORT || current.copying) return
        if (code != Activity.RESULT_OK || uri == null) {
            export = null
            current.result.success(false)
            return
        }
        current.copying = true
        val resolver = activity.applicationContext.contentResolver
        worker.execute {
            val saved = try {
                val output = resolver.openOutputStream(uri, "wt") ?: throw IOException("Missing output")
                if (current.zip) {
                    ZipOutputStream(output.buffered()).use { zip ->
                        for (file in current.files) {
                            zip.putNextEntry(ZipEntry(file.name))
                            file.inputStream().use { it.copyTo(zip) }
                            zip.closeEntry()
                        }
                    }
                } else {
                    output.use { destination -> current.files.single().inputStream().use { it.copyTo(destination) } }
                }
                true
            } catch (error: IOException) {
                false
            } catch (error: SecurityException) {
                false
            }
            activity.runOnUiThread {
                if (export === current) {
                    export = null
                    if (saved) current.result.success(true)
                    else current.result.error("exportFailed", "Motion trial could not be exported", null)
                }
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        export?.result?.success(false)
        export = null
        worker.shutdown()
    }

    private class Export(
        val files: List<File>, val zip: Boolean, val result: MethodChannel.Result,
        var copying: Boolean = false,
    )

    private companion object {
        const val REQUEST_EXPORT = 5705
        val FILE_NAME = Regex("motion-\\d{16,20}-[0-9a-f]{8}\\.jsonl")
        val PDR_FILE_NAME = Regex("pdr-\\d{16,20}-[0-9a-f]{8}\\.csv")
        val FUSION_FILE_NAME = Regex("fusion-\\d{16,20}-[0-9a-f]{8}\\.csv")
        val STEP_FILE_NAME = Regex("step-\\d{16,20}-[0-9a-f]{8}\\.csv")
        val FINGERPRINT_FILE_NAME = Regex("fingerprint-\\d{16,20}-[0-9a-f]{8}\\.csv")
        val MONITOR_FILE_NAME = Regex("monitor-\\d{16,20}-[0-9a-f]{8}\\.csv")
    }
}
