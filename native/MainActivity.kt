// Native channels for SP Docs Pro:
//  - pdf_tools_shubh/gallery : save JPG to Gallery (MediaStore) + open image
//  - pdftools/share          : direct share to WhatsApp / Telegram
//  - pdftools/openwith       : PDF opened with SP Docs Pro (VIEW intent) -> bytes
// NOTE: No package line in this file — the workflow splices the generated
// MainActivity.kt package line above this content.
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.Manifest
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.view.WindowManager
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.OutputStream
import java.security.MessageDigest

class MainActivity : FlutterFragmentActivity() {
    private var openWithChannel: MethodChannel? = null
    private var pendingPdfUri: Uri? = null
    private var pendingPdfName: String? = null
    private val pendingPermissions = mutableMapOf<Int, (Boolean) -> Unit>()
    private var pendingCreateResult: MethodChannel.Result? = null
    private var pendingCreateBytes: ByteArray? = null
    private var pendingPickResult: MethodChannel.Result? = null

    /// Runtime permissions are requested once, just before the feature
    /// that needs them (or from Settings > Permissions). Documents use
    /// Android's selected-file picker, so no all-files access is asked.
    private fun permissionNames(kind: String): Array<String> = when (kind) {
        "camera" -> arrayOf(Manifest.permission.CAMERA)
        "photos" -> if (Build.VERSION.SDK_INT >= 33) {
            arrayOf(Manifest.permission.READ_MEDIA_IMAGES)
        } else {
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
        "storage" -> if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.P) {
            arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE)
        } else {
            emptyArray()
        }
        else -> emptyArray()
    }

    private fun permissionStatus(kind: String): String {
        val names = permissionNames(kind)
        if (names.isEmpty()) return "not_required"
        if (kind == "photos" && Build.VERSION.SDK_INT >= 34 &&
            ContextCompat.checkSelfPermission(
                this, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED
            ) == PackageManager.PERMISSION_GRANTED
        ) return "limited"
        return if (names.all {
                ContextCompat.checkSelfPermission(this, it) ==
                    PackageManager.PERMISSION_GRANTED
            }) "granted" else "denied"
    }

    private fun requestRuntimePermission(
        kind: String, callback: (Boolean) -> Unit
    ) {
        val status = permissionStatus(kind)
        if (status == "granted" || status == "limited" ||
            status == "not_required"
        ) {
            callback(true); return
        }
        val requestCode = when (kind) {
            "camera" -> 7104
            "photos" -> 7105
            else -> 7101
        }
        pendingPermissions[requestCode] = callback
        ActivityCompat.requestPermissions(
            this, permissionNames(kind), requestCode
        )
    }

    /// Android 9 and below need the storage permission (direct Allow
    /// popup). Android 10+ saves through MediaStore, no popup needed.
    private fun ensureStoragePermission(callback: (Boolean) -> Unit) {
        requestRuntimePermission("storage", callback)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val callback = pendingPermissions.remove(requestCode) ?: return
        val granted = grantResults.isNotEmpty() && grantResults.all {
            it == PackageManager.PERMISSION_GRANTED
        }
        callback(granted)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == 7103) {
            val result = pendingPickResult ?: return
            pendingPickResult = null
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null) {
                result.success(null); return
            }
            takePersistable(uri, data.flags)
            readPdfAsync(uri, displayName(uri)) { payload ->
                if (payload == null) {
                    result.error("OPEN_FAILED", "Picked file could not be read", null)
                } else result.success(payload)
            }
            return
        }
        if (requestCode != 7102) return
        val result = pendingCreateResult ?: return
        val bytes = pendingCreateBytes
        pendingCreateResult = null
        pendingCreateBytes = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null || bytes == null) {
            result.success(null) // user cancelled the picker
            return
        }
        Thread {
            try {
                writeBytesVerified(uri, bytes, "wt")
                runOnUiThread { result.success(uri.toString()) }
            } catch (e: Exception) {
                runOnUiThread { result.error("SAVE_FAILED", e.message, null) }
            }
        }.start()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // ---- Gallery ----
        MethodChannel(messenger, "pdf_tools_shubh/gallery")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveImage" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        val name = call.argument<String>("name") ?: "image.jpg"
                        val folder = call.argument<String>("folder") ?: "SP Docs Pro"
                        if (bytes == null || bytes.isEmpty()) {
                            result.error("SAVE_FAILED", "Nothing to save (0 bytes)", null)
                        } else ensureStoragePermission { granted ->
                            if (!granted) {
                                result.error("PERMISSION_DENIED",
                                    "Storage permission denied. Tap Allow to save to Gallery.", null)
                            } else try {
                                result.success(saveImage(bytes, name, folder))
                            } catch (e: Exception) {
                                result.error("SAVE_FAILED", e.message, null)
                            }
                        }
                    }
                    "saveFile" -> {
                        // PDF/JPG/etc -> Downloads/SP Docs Pro (MediaStore).
                        val bytes = call.argument<ByteArray>("bytes")
                        val name = call.argument<String>("name") ?: "document.pdf"
                        val mime = call.argument<String>("mime")
                            ?: "application/octet-stream"
                        if (bytes == null || bytes.isEmpty()) {
                            result.error("SAVE_FAILED", "Nothing to save (0 bytes)", null)
                        } else ensureStoragePermission { granted ->
                            if (!granted) {
                                result.error("PERMISSION_DENIED",
                                    "Storage permission denied. Tap Allow to save to Downloads.", null)
                            } else try {
                                result.success(saveFileToDownloads(bytes, name, mime))
                            } catch (e: Exception) {
                                result.error("SAVE_FAILED", e.message, null)
                            }
                        }
                    }
                    "createDocument" -> {
                        // Native SAF save picker. file_selector's
                        // getSaveLocation/getSavePath is NOT implemented
                        // on Android (UnimplementedError), so we launch
                        // ACTION_CREATE_DOCUMENT ourselves and write the
                        // bytes to the picked content:// URI.
                        val bytes = call.argument<ByteArray>("bytes")
                        val name = call.argument<String>("name") ?: "document.pdf"
                        val mime = call.argument<String>("mime")
                            ?: "application/octet-stream"
                        if (bytes == null || bytes.isEmpty()) {
                            result.error("SAVE_FAILED", "Nothing to save (0 bytes)", null)
                        } else if (pendingCreateResult != null) {
                            result.error("SAVE_FAILED", "Save picker already open", null)
                        } else {
                            pendingCreateResult = result
                            pendingCreateBytes = bytes
                            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = mime
                                putExtra(Intent.EXTRA_TITLE, name)
                            }
                            try {
                                @Suppress("DEPRECATION")
                                startActivityForResult(intent, 7102)
                            } catch (e: Exception) {
                                pendingCreateResult = null
                                pendingCreateBytes = null
                                result.error("SAVE_FAILED", e.message, null)
                            }
                        }
                    }
                    "writeToUri" -> {
                        // SAF picker gives a content:// URI, not a file path.
                        try {
                            val uri = call.argument<String>("uri")
                                ?: throw IllegalArgumentException("uri missing")
                            val bytes = call.argument<ByteArray>("bytes")
                                ?: throw IllegalArgumentException("bytes missing")
                            Thread {
                                try {
                                    writeBytesVerified(Uri.parse(uri), bytes, "wt")
                                    runOnUiThread { result.success(true) }
                                } catch (e: Exception) {
                                    runOnUiThread {
                                        result.error("SAVE_FAILED", e.message, null)
                                    }
                                }
                            }.start()
                        } catch (e: Exception) {
                            result.error("SAVE_FAILED", e.message, null)
                        }
                    }
                    "setSecure" -> {
                        // FLAG_SECURE: screenshot / screen recording band.
                        // Sirf Private Folder khula ho tab ON hota hai.
                        val on = call.argument<Boolean>("on") ?: false
                        if (on) {
                            window.addFlags(
                                WindowManager.LayoutParams.FLAG_SECURE)
                        } else {
                            window.clearFlags(
                                WindowManager.LayoutParams.FLAG_SECURE)
                        }
                        result.success(true)
                    }
                    "setKeepScreenOn" -> {
                        // FLAG_KEEP_SCREEN_ON: reader me "Keep screen on"
                        // ON ho to phone sleep nahi hoga. Reader band
                        // hote hi Dart side se OFF bhej diya jata hai.
                        val on = call.argument<Boolean>("on") ?: false
                        if (on) {
                            window.addFlags(
                                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(
                                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                        result.success(true)
                    }
                    "appSize" -> {
                        try {
                            val apk = java.io.File(applicationInfo.sourceDir)
                            result.success(if (apk.exists()) apk.length() else 0L)
                        } catch (e: Exception) {
                            result.success(0L)
                        }
                    }
                    "requestStoragePermission" -> {
                        ensureStoragePermission { granted ->
                            result.success(granted)
                        }
                    }
                    "permissionStatus" -> {
                        val kind = call.argument<String>("kind") ?: ""
                        result.success(mapOf(
                            "status" to permissionStatus(kind),
                            "sdk" to Build.VERSION.SDK_INT
                        ))
                    }
                    "requestPermission" -> {
                        val kind = call.argument<String>("kind") ?: ""
                        requestRuntimePermission(kind) { granted ->
                            result.success(granted)
                        }
                    }
                    "openAppSettings" -> {
                        try {
                            val intent = Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.fromParts("package", packageName, null)
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("OPEN_FAILED", e.message, null)
                        }
                    }
                    "open" -> {
                        try {
                            val uri = call.argument<String>("uri")
                                ?: throw IllegalArgumentException("uri missing")
                            openImage(uri)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("OPEN_FAILED", e.message, null)
                        }
                    }
                    "pickDocument" -> {
                        if (pendingPickResult != null) {
                            result.error("OPEN_FAILED", "Picker already open", null)
                        } else {
                            pendingPickResult = result
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "*/*"
                                putExtra(Intent.EXTRA_MIME_TYPES, arrayOf(
                                    "application/pdf",
                                    "application/vnd.ms-powerpoint",
                                    "application/vnd.openxmlformats-officedocument.presentationml.presentation",
                                    "application/msword",
                                    "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                                    "application/vnd.ms-excel",
                                    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                                    "application/vnd.oasis.opendocument.text",
                                    "application/vnd.oasis.opendocument.spreadsheet",
                                    "application/vnd.oasis.opendocument.presentation",
                                    "text/plain", "text/csv", "image/*"))
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
                            }
                            try {
                                @Suppress("DEPRECATION")
                                startActivityForResult(intent, 7103)
                            } catch (e: Exception) {
                                pendingPickResult = null
                                result.error("OPEN_FAILED", e.message, null)
                            }
                        }
                    }
                    "readUri" -> {
                        val uriText = call.argument<String>("uri")
                        if (uriText.isNullOrBlank()) {
                            result.error("OPEN_FAILED", "uri missing", null)
                        } else {
                            val uri = Uri.parse(uriText)
                            readPdfAsync(uri, displayName(uri)) { payload ->
                                if (payload == null) result.error(
                                    "OPEN_FAILED",
                                    "Phone file could not be opened. It may have been moved or deleted.",
                                    null)
                                else result.success(payload)
                            }
                        }
                    }
                    "releaseUriPermission" -> {
                        try {
                            val uriText = call.argument<String>("uri")
                            if (!uriText.isNullOrBlank()) {
                                contentResolver.releasePersistableUriPermission(
                                    Uri.parse(uriText),
                                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                            }
                        } catch (_: Exception) {}
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        // ---- Direct share (WhatsApp / Telegram) ----
        MethodChannel(messenger, "pdftools/share")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "shareTo" -> {
                        try {
                            val app = call.argument<String>("app") ?: ""
                            val paths = call.argument<List<String>>("paths")
                                ?: emptyList()
                            val mime = call.argument<String>("mime")
                                ?: "application/pdf"
                            val text = call.argument<String>("text")
                            result.success(shareTo(app, paths, mime, text))
                        } catch (e: Exception) {
                            result.error("SHARE_FAILED", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // ---- Open with SP Docs Pro (VIEW pdf intent) ----
        openWithChannel = MethodChannel(messenger, "pdftools/openwith")
        openWithChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialPdf" -> {
                    val uri = pendingPdfUri
                    val name = pendingPdfName
                    pendingPdfUri = null
                    pendingPdfName = null
                    if (uri == null) {
                        result.success(null)
                    } else {
                        readPdfAsync(uri, name) { payload ->
                            result.success(payload)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        // Cold start from a VIEW intent: stash it for getInitialPdf.
        captureViewIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val uri = viewPdfUri(intent) ?: return
        takePersistable(uri, intent.flags)
        val name = displayName(uri)
        val channel = openWithChannel
        if (channel == null) {
            pendingPdfUri = uri
            pendingPdfName = name
        } else {
            readPdfAsync(uri, name) { payload ->
                if (payload != null) {
                    channel.invokeMethod("onPdfOpened", payload)
                }
            }
        }
    }

    private fun takePersistable(uri: Uri, flags: Int) {
        try {
            val take = flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            if (take != 0) contentResolver.takePersistableUriPermission(uri, take)
        } catch (_: Exception) {
            // Some providers grant temporary access only; opening still works.
        }
    }

    private fun captureViewIntent(intent: Intent?) {
        val uri = viewPdfUri(intent) ?: return
        takePersistable(uri, intent?.flags ?: 0)
        pendingPdfUri = uri
        pendingPdfName = displayName(uri)
    }

    private fun viewPdfUri(intent: Intent?): Uri? {
        if (intent == null || intent.action != Intent.ACTION_VIEW) return null
        return intent.data
    }

    private fun displayName(uri: Uri): String {
        try {
            contentResolver.query(
                uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) {
                        val n = cursor.getString(idx)
                        if (!n.isNullOrBlank()) return n
                    }
                }
            }
        } catch (_: Exception) {
            // Fall through to the URI segment.
        }
        return uri.lastPathSegment?.substringAfterLast('/') ?: "document.pdf"
    }

    private fun queryDocumentSize(uri: Uri): Long {
        try {
            contentResolver.query(
                uri, arrayOf(OpenableColumns.SIZE), null, null, null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (idx >= 0 && !cursor.isNull(idx)) {
                        val size = cursor.getLong(idx)
                        if (size > 0) return size
                    }
                }
            }
        } catch (_: Exception) {
            // Some providers do not expose SIZE; streaming below is
            // still safe because unknown-size files use a cache file.
        }
        try {
            contentResolver.openAssetFileDescriptor(uri, "r")?.use { afd ->
                if (afd.length > 0) return afd.length
            }
        } catch (_: Exception) {
            // Fall through to unknown size.
        }
        return -1L
    }

    private fun largeCacheFile(uri: Uri, name: String, size: Long): File {
        val dir = File(cacheDir, "large_docs")
        if (!dir.exists()) dir.mkdirs()
        // Opportunistic cleanup: streamed copies are a cache, not a
        // second library. Recent/Resume keep the original URI, so an
        // old cache file can always be recreated by streaming again.
        try {
            val cutoff = System.currentTimeMillis() - 7L * 24L * 60L * 60L * 1000L
            dir.listFiles()?.forEach { old ->
                if (old.isFile && old.lastModified() < cutoff) old.delete()
            }
        } catch (_: Exception) {
        }
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(uri.toString().toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
            .take(20)
        val safeName = name.replace(Regex("[^A-Za-z0-9._-]"), "_")
            .take(80)
            .ifBlank { "document.pdf" }
        return File(dir, "$digest-$size-$safeName")
    }

    /// Stream-copy a content URI to an app-private cache file in
    /// 64 KiB chunks. The whole file is never held in RAM and never
    /// crosses the MethodChannel as bytes.
    private fun streamUriToCache(
        uri: Uri,
        name: String,
        expectedSize: Long,
        prefix: ByteArray = ByteArray(0)
    ): File? {
        val dest = largeCacheFile(uri, name, expectedSize)
        if (prefix.isEmpty() && expectedSize > 0 && dest.exists() &&
            dest.length() == expectedSize
        ) {
            return dest
        }
        val tmp = File(dest.parentFile, dest.name + ".tmp")
        try {
            if (tmp.exists()) tmp.delete()
            FileOutputStream(tmp).use { out ->
                if (prefix.isNotEmpty()) out.write(prefix)
                val input = contentResolver.openInputStream(uri)
                    ?: return null
                input.use { stream ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = stream.read(buffer)
                        if (read < 0) break
                        if (read > 0) out.write(buffer, 0, read)
                    }
                }
                out.flush()
                try {
                    out.fd.sync()
                } catch (_: Exception) {
                }
            }
            if (tmp.length() <= 0L) {
                tmp.delete()
                return null
            }
            if (dest.exists()) dest.delete()
            if (!tmp.renameTo(dest)) {
                tmp.copyTo(dest, overwrite = true)
                tmp.delete()
            }
            return dest
        } catch (_: Exception) {
            try {
                tmp.delete()
            } catch (_: Exception) {
            }
            return null
        }
    }

    /// Opens a document off the main thread.
    ///
    /// Small known-size files keep the old {name, bytes} payload.
    /// Large files (>= 64 MiB) and unknown-size files are streamed
    /// to a cache file and return {name, path, uri, size, mime}
    /// with no bytes. If a provider lies about SIZE and a supposedly
    /// small file grows past the threshold while reading, the read
    /// switches to the same streamed-file route.
    private fun readPdfAsync(
        uri: Uri,
        name: String?,
        callback: (Map<String, Any>?) -> Unit
    ) {
        Thread {
            val payload: Map<String, Any>? = try {
                val display = if (name.isNullOrBlank()) {
                    displayName(uri)
                } else {
                    name
                }
                val mime = try {
                    contentResolver.getType(uri)
                } catch (_: Exception) {
                    null
                }
                // Some senders use file:// instead of content://.
                // A large local file can be opened directly by path;
                // never read it into memory first.
                var earlyPayload: Map<String, Any>? = null
                if (uri.scheme == "file" && !uri.path.isNullOrBlank()) {
                    val local = File(uri.path!!)
                    if (local.exists() && local.length() > 0) {
                        val threshold = 64L * 1024L * 1024L
                        if (local.length() >= threshold) {
                            earlyPayload = mapOf(
                                "name" to display,
                                "path" to local.absolutePath,
                                "uri" to uri.toString(),
                                "size" to local.length(),
                                "mime" to (mime ?: "")
                            )
                        }
                    }
                }
                val knownSize = queryDocumentSize(uri)
                val threshold = 64L * 1024L * 1024L
                if (earlyPayload != null) {
                    earlyPayload
                } else if (knownSize < 0 || knownSize >= threshold) {
                    val file = streamUriToCache(uri, display, knownSize)
                    if (file == null) null else mapOf(
                        "name" to display,
                        "path" to file.absolutePath,
                        "uri" to uri.toString(),
                        "size" to file.length(),
                        "mime" to (mime ?: "")
                    )
                } else {
                    val input = contentResolver.openInputStream(uri)
                    if (input == null) {
                        null
                    } else {
                        var overflowPrefix: ByteArray? = null
                        val bytes = input.use { stream ->
                            val out = ByteArrayOutputStream()
                            val buffer = ByteArray(64 * 1024)
                            var total = 0L
                            while (true) {
                                val read = stream.read(buffer)
                                if (read < 0) break
                                if (read == 0) continue
                                total += read
                                if (total >= threshold) {
                                    // Provider size was wrong. Keep
                                    // only the already-read prefix in
                                    // RAM (< threshold + one chunk),
                                    // then stream the rest to disk by
                                    // reopening below.
                                    out.write(buffer, 0, read)
                                    overflowPrefix = out.toByteArray()
                                    break
                                }
                                out.write(buffer, 0, read)
                            }
                            out.toByteArray()
                        }
                        val prefix = overflowPrefix
                        if (prefix != null) {
                            // Reopen and skip the prefix bytes while
                            // streaming, so no byte is duplicated.
                            val dest = largeCacheFile(uri, display, -1L)
                            val tmp = File(dest.parentFile, dest.name + ".tmp")
                            var copied: File? = null
                            try {
                                if (tmp.exists()) tmp.delete()
                                FileOutputStream(tmp).use { out ->
                                    out.write(prefix)
                                    val again = contentResolver
                                        .openInputStream(uri)
                                        ?: throw IllegalStateException(
                                            "Could not reopen file")
                                    again.use { stream ->
                                        var skipped = 0L
                                        val skipBuffer = ByteArray(64 * 1024)
                                        while (skipped < prefix.size) {
                                            val want = minOf(
                                                skipBuffer.size.toLong(),
                                                prefix.size - skipped
                                            ).toInt()
                                            val read = stream.read(
                                                skipBuffer, 0, want)
                                            if (read < 0) break
                                            skipped += read
                                        }
                                        val buffer = ByteArray(64 * 1024)
                                        while (true) {
                                            val read = stream.read(buffer)
                                            if (read < 0) break
                                            if (read > 0) {
                                                out.write(buffer, 0, read)
                                            }
                                        }
                                    }
                                    out.flush()
                                    try {
                                        out.fd.sync()
                                    } catch (_: Exception) {
                                    }
                                }
                                if (tmp.length() > 0L) {
                                    if (dest.exists()) dest.delete()
                                    if (!tmp.renameTo(dest)) {
                                        tmp.copyTo(dest, overwrite = true)
                                        tmp.delete()
                                    }
                                    copied = dest
                                }
                            } catch (_: Exception) {
                                try {
                                    tmp.delete()
                                } catch (_: Exception) {
                                }
                            }
                            if (copied == null) null else mapOf(
                                "name" to display,
                                "path" to copied.absolutePath,
                                "uri" to uri.toString(),
                                "size" to copied.length(),
                                "mime" to (mime ?: "")
                            )
                        } else if (bytes.isEmpty()) {
                            null
                        } else {
                            mapOf(
                                "name" to display,
                                "bytes" to bytes,
                                "uri" to uri.toString(),
                                "size" to bytes.size,
                                "mime" to (mime ?: "")
                            )
                        }
                    }
                }
            } catch (_: Exception) {
                null
            }
            runOnUiThread { callback(payload) }
        }.start()
    }

    /// Shares files straight into WhatsApp / Telegram via FileProvider.
    /// Returns false when the app is not installed, so Dart can fall back
    /// to the system share sheet.
    private fun shareTo(
        app: String,
        paths: List<String>,
        mime: String,
        text: String?
    ): Boolean {
        if (paths.isEmpty()) return false
        val packages = when (app.lowercase()) {
            "whatsapp" -> listOf("com.whatsapp", "com.whatsapp.w4b")
            "telegram" -> listOf(
                "org.telegram.messenger",
                "org.telegram.messenger.web",
                "org.thunderdog.challegram"
            )
            else -> return false
        }
        val authority = "$packageName.fileprovider"
        val uris = ArrayList<Uri>()
        for (path in paths) {
            val file = File(path)
            if (file.exists()) {
                uris.add(FileProvider.getUriForFile(this, authority, file))
            }
        }
        if (uris.isEmpty()) return false

        for (pkg in packages) {
            // No getLaunchIntentForPackage gate: package-visibility can
            // hide it on some OEMs even when WhatsApp/Telegram is
            // installed, which forced the generic share sheet. Trying
            // the package-targeted SEND intent directly opens that
            // app's own chat picker; ActivityNotFound = not installed.
            val intent = if (uris.size == 1) {
                Intent(Intent.ACTION_SEND).apply {
                    putExtra(Intent.EXTRA_STREAM, uris[0])
                }
            } else {
                Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                    putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                }
            }
            intent.apply {
                type = mime
                setPackage(pkg)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                if (!text.isNullOrBlank()) {
                    putExtra(Intent.EXTRA_SUBJECT, text)
                    putExtra(Intent.EXTRA_TEXT, text)
                }
                // ClipData carries the URI grant to the target app.
                val clip = ClipData.newUri(contentResolver, text ?: "SP Docs Pro", uris[0])
                for (i in 1 until uris.size) {
                    clip.addItem(ClipData.Item(uris[i]))
                }
                clipData = clip
            }
            try {
                startActivity(intent)
                return true
            } catch (_: ActivityNotFoundException) {
                // Try the next package variant.
            } catch (_: SecurityException) {
                // Try the next package variant.
            }
        }
        return false
    }


    /// Writes ALL bytes, flushes + fsyncs, closes, then verifies the
    /// stored size. Bug fixed: saved PDFs showed 0 B in Downloads —
    /// the stream was written in one call with no flush/sync and the
    /// MediaStore SIZE column was never updated, so Files showed 0 B
    /// (and on some OEMs the data never landed). Now success is only
    /// reported after the provider confirms the full size.
    private fun writeBytesVerified(uri: Uri, bytes: ByteArray, mode: String? = null) {
        if (bytes.isEmpty()) throw IllegalStateException("Nothing to save (0 bytes)")
        val stream: OutputStream = (if (mode == null)
            contentResolver.openOutputStream(uri)
        else contentResolver.openOutputStream(uri, mode))
            ?: throw IllegalStateException("Could not open location for writing")
        stream.use { out ->
            var off = 0
            while (off < bytes.size) {
                val n = minOf(64 * 1024, bytes.size - off)
                out.write(bytes, off, n); off += n
            }
            out.flush()
            if (out is FileOutputStream) {
                try { out.fd.sync() } catch (_: Exception) {}
            }
        } // close() here, before any size check / IS_PENDING clear
        val stored = storedSize(uri)
        if (stored in 0 until bytes.size.toLong()) {
            // Provider truncated / did not land: rewrite once, then recheck.
            val retry: OutputStream = contentResolver.openOutputStream(uri, "wt")
                ?: throw IllegalStateException("Save verify failed: $stored/${bytes.size} bytes")
            retry.use { out -> out.write(bytes); out.flush()
                if (out is FileOutputStream) try { out.fd.sync() } catch (_: Exception) {} }
            val stored2 = storedSize(uri)
            if (stored2 in 0 until bytes.size.toLong()) {
                throw IllegalStateException(
                    "Save incomplete: only $stored2 of ${bytes.size} bytes written")
            }
        }
        try { contentResolver.notifyChange(uri, null) } catch (_: Exception) {}
    }

    /// Actual stored size via fd stat, falling back to SIZE column.
    /// -1 = provider does not report a size (do not fail the save).
    private fun storedSize(uri: Uri): Long {
        try {
            contentResolver.openFileDescriptor(uri, "r")?.use { pfd ->
                val s = pfd.statSize
                if (s >= 0) return s
            }
        } catch (_: Exception) {}
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)
                ?.use { c ->
                    if (c.moveToFirst()) {
                        val i = c.getColumnIndex(OpenableColumns.SIZE)
                        if (i >= 0 && !c.isNull(i)) return c.getLong(i)
                    }
                }
        } catch (_: Exception) {}
        return -1L
    }

    private fun writeFileVerified(file: File, bytes: ByteArray) {
        if (bytes.isEmpty()) throw IllegalStateException("Nothing to save (0 bytes)")
        FileOutputStream(file).use { out ->
            out.write(bytes); out.flush()
            try { out.fd.sync() } catch (_: Exception) {}
        }
        if (file.length() != bytes.size.toLong()) {
            throw IllegalStateException(
                "Save incomplete: only ${file.length()} of ${bytes.size} bytes written")
        }
    }

    /// Saves a JPG to Pictures/SP Docs Pro/<folder>/ so it shows in Gallery.
    /// Android 10+: MediaStore (no permission needed).
    /// Older Android: Pictures folder file + MediaScanner.
    /// Returns a content:// uri (or a file path on old Android).
    private fun saveImage(bytes: ByteArray, name: String, folder: String): String {
        val safeName = if (name.lowercase().endsWith(".jpg") || name.lowercase().endsWith(".jpeg")) name else "$name.jpg"
        val relPath = "Pictures/SP Docs Pro/$folder"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, safeName)
                put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
                put(MediaStore.Images.Media.RELATIVE_PATH, relPath)
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
            val collection = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val uri = contentResolver.insert(collection, values)
                ?: throw IllegalStateException("Could not create Gallery entry")
            try { writeBytesVerified(uri, bytes) } catch (e: Exception) {
                try { contentResolver.delete(uri, null, null) } catch (_: Exception) {}
                throw e
            }
            values.clear()
            values.put(MediaStore.Images.Media.SIZE, bytes.size.toLong())
            values.put(MediaStore.Images.Media.DATE_MODIFIED,
                System.currentTimeMillis() / 1000)
            values.put(MediaStore.Images.Media.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)
            return uri.toString()
        } else {
            @Suppress("DEPRECATION")
            val base = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
            val dir = File(base, "SP Docs Pro/$folder")
            if (!dir.exists()) dir.mkdirs()
            val file = File(dir, safeName)
            writeFileVerified(file, bytes)
            MediaScannerConnection.scanFile(this, arrayOf(file.absolutePath), arrayOf("image/jpeg"), null)
            return file.absolutePath
        }
    }

    /// Saves any file to Downloads/SP Docs Pro so it is visible in the
    /// phone's Downloads / Files app. Android 10+: MediaStore.Downloads
    /// (no permission). Older: public Downloads folder (permission
    /// already granted by ensureStoragePermission).
    private fun saveFileToDownloads(
        bytes: ByteArray, name: String, mime: String
    ): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, name)
                put(MediaStore.Downloads.MIME_TYPE, mime)
                put(MediaStore.Downloads.RELATIVE_PATH, "Download/SP Docs Pro")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val collection = MediaStore.Downloads.getContentUri(
                MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val uri = contentResolver.insert(collection, values)
                ?: throw IllegalStateException(
                    "Could not create file in Downloads/SP Docs Pro")
            try {
                writeBytesVerified(uri, bytes)
            } catch (e: Exception) {
                try { contentResolver.delete(uri, null, null) } catch (_: Exception) {}
                throw e
            }
            values.clear()
            // SIZE + DATE_MODIFIED: bina inke Files/Downloads 0 B dikhata tha
            values.put(MediaStore.Downloads.SIZE, bytes.size.toLong())
            values.put(MediaStore.Downloads.DATE_MODIFIED,
                System.currentTimeMillis() / 1000)
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)
            return uri.toString()
        } else {
            @Suppress("DEPRECATION")
            val base = Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_DOWNLOADS)
            val dir = File(base, "SP Docs Pro")
            if (!dir.exists() && !dir.mkdirs()) {
                throw IllegalStateException(
                    "Could not create Downloads/SP Docs Pro folder")
            }
            var file = File(dir, name)
            var n = 1
            val dot = name.lastIndexOf('.')
            while (file.exists()) {
                val stem = if (dot > 0) name.substring(0, dot) else name
                val ext = if (dot > 0) name.substring(dot) else ""
                file = File(dir, "$stem ($n)$ext"); n++
            }
            writeFileVerified(file, bytes)
            MediaScannerConnection.scanFile(
                this, arrayOf(file.absolutePath), arrayOf(mime), null)
            return file.absolutePath
        }
    }

    private fun openImage(uriString: String) {
        val uri: Uri = if (uriString.startsWith("content://")) {
            Uri.parse(uriString)
        } else {
            // Old Android / file path: just open the Gallery app.
            val gallery = Intent(Intent.ACTION_VIEW).apply {
                type = "image/*"
                flags = Intent.FLAG_ACTIVITY_NEW_TASK
            }
            startActivity(gallery)
            return
        }
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "image/jpeg")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            flags = flags or Intent.FLAG_ACTIVITY_NEW_TASK
        }
        startActivity(Intent.createChooser(intent, "Open image"))
    }
}
