package dev.xon.xon

import android.Manifest
import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.content.pm.PackageManager
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.os.Build
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID

// System pickers grant access only to the item explicitly selected by the user.
class AttachmentPicker(private val activity: MainActivity) {
    private var pending: MethodChannel.Result? = null
    private var cameraFile: File? = null
    private val limit = 10 * 1024 * 1024
    private val directory get() = File(activity.cacheDir, "attachments")

    fun prune(paths: List<*>?, result: MethodChannel.Result) {
        if (paths == null || paths.any { it !is String } || pending != null) {
            result.error("attachment_cleanup_unavailable", null, null)
            return
        }
        val retained = paths.toSet()
        Thread {
            try {
                val managed = directory.canonicalFile
                for (file in directory.listFiles().orEmpty()) {
                    val name = file.name
                    val attachment = (name.startsWith("photo-") && name.endsWith(".jpg")) ||
                        (name.startsWith("selected-") && name.endsWith(".bin"))
                    if (!attachment || !file.isFile) continue
                    val canonical = file.canonicalFile
                    if (canonical.parentFile != managed || canonical.name != name) continue
                    if (file.absolutePath in retained || canonical.path in retained) continue
                    if (!file.delete() && file.exists()) throw IllegalStateException()
                }
                activity.runOnUiThread { result.success(null) }
            } catch (_: Exception) {
                activity.runOnUiThread { result.error("attachment_cleanup_unavailable", null, null) }
            }
        }.start()
    }
    fun pick(source: String, result: MethodChannel.Result) {
        if (pending != null) { result.error("attachment_picker_busy", "Picker already open", null); return }
        if (source !in listOf("camera", "gallery", "file")) { result.error("invalid_attachment", "Invalid source", null); return }
        pending = result
        if (source == "camera" && activity.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            activity.requestPermissions(arrayOf(Manifest.permission.CAMERA), 4202)
            return
        }
        launch(source)
    }
    private fun launch(source: String) {
        try {
            val intent = if (source == "camera") {
                val directory = directory.apply { mkdirs() }
                val file = File.createTempFile("photo-", ".jpg", directory)
                cameraFile = file
                val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.attachments", file)
                Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                    putExtra(MediaStore.EXTRA_OUTPUT, uri)
                    clipData = ClipData.newRawUri("photo", uri)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                }
            } else if (source == "gallery" && Build.VERSION.SDK_INT >= 33) {
                Intent(MediaStore.ACTION_PICK_IMAGES).apply { type = "image/*" }
            } else {
                Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = if (source == "gallery") "image/*" else "*/*"
                }
            }
            activity.startActivityForResult(intent, 4201)
        } catch (_: Exception) { finishError("attachment_picker_unavailable") }
    }
    fun permissionResult(requestCode: Int, grants: IntArray): Boolean {
        if (requestCode != 4202) return false
        if (grants.firstOrNull() == PackageManager.PERMISSION_GRANTED) launch("camera")
        else finishError("camera_permission_denied")
        return true
    }
    fun activityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != 4201) return false
        val result = pending ?: return true
        if (resultCode != Activity.RESULT_OK) {
            cameraFile?.delete()
            cameraFile = null
            pending = null
            result.success(null)
            return true
        }
        Thread { readSelection(data, result) }.start()
        return true
    }
    private fun readSelection(data: Intent?, result: MethodChannel.Result) {
        var selected: File? = null
        try {
            var name: String
            var mediaType: String
            val camera = cameraFile
            if (camera != null) {
                selected = camera
                name = camera.name
                mediaType = "image/jpeg"
                if (camera.length() > limit) throw IllegalArgumentException("attachment_too_large")
            } else {
                val uri = data?.data ?: throw IllegalArgumentException("attachment_unavailable")
                name = "attachment"
                activity.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val nameColumn = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        val sizeColumn = cursor.getColumnIndex(OpenableColumns.SIZE)
                        if (nameColumn >= 0) name = cursor.getString(nameColumn) ?: name
                        if (sizeColumn >= 0 && !cursor.isNull(sizeColumn) && cursor.getLong(sizeColumn) > limit) throw IllegalArgumentException("attachment_too_large")
                    }
                }
                mediaType = activity.contentResolver.getType(uri) ?: "application/octet-stream"
                val directory = directory.apply { mkdirs() }
                selected = File.createTempFile("selected-", ".bin", directory)
                val output = selected
                activity.contentResolver.openInputStream(uri)?.use { input ->
                    output.outputStream().use { target ->
                        val buffer = ByteArray(8192)
                        var total = 0
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            total += count
                            if (total > limit) throw IllegalArgumentException("attachment_too_large")
                            target.write(buffer, 0, count)
                        }
                    }
                } ?: throw IllegalArgumentException("attachment_unavailable")
            }
            val file = selected ?: throw IllegalArgumentException("attachment_unavailable")
            if (file.length() == 0L) throw IllegalArgumentException("attachment_empty")
            name = name.replace(Regex("[\\x00-\\x1f/\\\\]"), "_").take(160).ifBlank { "attachment" }
            if (name == "." || name == "..") name = "attachment"
            val value = mapOf("id" to UUID.randomUUID().toString(), "name" to name, "mediaType" to mediaType, "path" to file.absolutePath, "size" to file.length())
            finishSelection { result.success(value) }
        } catch (error: Exception) {
            selected?.delete()
            cameraFile?.delete()
            val code = if (error is IllegalArgumentException) error.message ?: "attachment_unavailable" else "attachment_unavailable"
            finishSelection { result.error(code, "Unable to read selected attachment", null) }
        }
    }
    private fun finishSelection(deliver: () -> Unit) {
        activity.runOnUiThread {
            pending = null
            cameraFile = null
            deliver()
        }
    }
    private fun finishError(code: String) {
        cameraFile?.delete()
        cameraFile = null
        pending?.error(code, "Unable to open picker", null)
        pending = null
    }
}
