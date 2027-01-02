// Native channels for SP Docs Pro:
//  - pdf_tools_shubh/gallery : save JPG to Gallery (MediaStore) + open image
//  - pdftools/share          : direct share to WhatsApp / Telegram
//  - sp_docs/native          : fd open, metadata, cache copy, PDF picker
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
import android.os.Handler
import android.os.Looper
import android.system.Os
import android.system.OsConstants
import android.view.WindowManager
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.OutputStream
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterFragmentActivity() {
    private var pendingPdfUri: Uri? = null
    private var pendingPdfName: String? = null
    private val pendingPermissions = mutableMapOf<Int, (Boolean) -> Unit>()
    private var pendingCreateResult: MethodChannel.Result? = null
    private var pendingCreateBytes: ByteArray? = null
    private var pendingPickResult: MethodChannel.Result? = null
    private var fastChannel: MethodChannel? = null
    private var pendingExternalUri: Uri? = null
    private var pendingExternalMime: String? = null
    private var pendingPickPdfResult: MethodChannel.Result? = null
    private var pendingCreatePathResult: MethodChannel.Result? = null
    private var pendingCreatePath: String? = null
    private val ioExecutor = Executors.newCachedThreadPool()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val copyJobs = ConcurrentHashMap<String, AtomicBoolean>()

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
        if (requestCode == 7106) {
            val result = pendingPickPdfResult ?: return
            pendingPickPdfResult = null
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null) {
                result.success(null); return
            }
            takePersistable(uri, data.flags)
            replyFast(result) { describeDocument(uri) }
            return
        }
        if (requestCode == 7107) {
            val result = pendingCreatePathResult ?: return
            val path = pendingCreatePath
            pendingCreatePathResult = null
            pendingCreatePath = null
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null || path == null) {
                result.success(null); return
            }
            ioExecutor.execute {
                try {
                    writeFileVerified(uri, File(path), "wt")
                    mainHandler.post { result.success(uri.toString()) }
                } catch (e: Exception) {
                    mainHandler.post { result.error("SAVE_FAILED", e.message, null) }
                }
            }
            return
        }
        if (requestCode == 7103) {
            val result = pendingPickResult ?: return
            pendingPickResult = null
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null) {
                result.success(null); return
            }
            takePersistable(uri, data.flags)
            // Metadata only: reader opens by fd, no pre-copy/bytes.
            replyFast(result) { describeDocument(uri) }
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
                            replyFast(result) { describeDocument(uri) }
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
                    "saveFileFromPath" -> {
                        val path = call.argument<String>("path")
                        val name = call.argument<String>("name") ?: "document.pdf"
                        val mime = call.argument<String>("mime")
                            ?: "application/octet-stream"
                        if (path.isNullOrBlank() || !File(path).exists()) {
                            result.error("SAVE_FAILED", "Nothing to save (0 bytes)", null)
                        } else ensureStoragePermission { granted ->
                            if (!granted) {
                                result.error("PERMISSION_DENIED",
                                    "Storage permission denied. Tap Allow to save to Downloads.", null)
                            } else ioExecutor.execute {
                                try {
                                    val uri = saveFilePathToDownloads(File(path), name, mime)
                                    mainHandler.post { result.success(uri) }
                                } catch (e: Exception) {
                                    mainHandler.post { result.error("SAVE_FAILED", e.message, null) }
                                }
                            }
                        }
                    }
                    "saveImageFromPath" -> {
                        val path = call.argument<String>("path")
                        val name = call.argument<String>("name") ?: "image.jpg"
                        val folder = call.argument<String>("folder") ?: "SP Docs Pro"
                        if (path.isNullOrBlank() || !File(path).exists()) {
                            result.error("SAVE_FAILED", "Nothing to save (0 bytes)", null)
                        } else ensureStoragePermission { granted ->
                            if (!granted) {
                                result.error("PERMISSION_DENIED",
                                    "Storage permission denied. Tap Allow to save to Gallery.", null)
                            } else ioExecutor.execute {
                                try {
                                    val uri = saveImagePath(File(path), name, folder)
                                    mainHandler.post { result.success(uri) }
                                } catch (e: Exception) {
                                    mainHandler.post { result.error("SAVE_FAILED", e.message, null) }
                                }
                            }
                        }
                    }
                    "createDocumentFromPath" -> {
                        val path = call.argument<String>("path")
                        val name = call.argument<String>("name") ?: "document.pdf"
                        val mime = call.argument<String>("mime")
                            ?: "application/octet-stream"
                        if (path.isNullOrBlank() || !File(path).exists()) {
                            result.error("SAVE_FAILED", "Nothing to save (0 bytes)", null)
                        } else if (pendingCreatePathResult != null) {
                            result.error("SAVE_FAILED", "Save picker already open", null)
                        } else {
                            pendingCreatePathResult = result
                            pendingCreatePath = path
                            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = mime
                                putExtra(Intent.EXTRA_TITLE, name)
                            }
                            try {
                                @Suppress("DEPRECATION")
                                startActivityForResult(intent, 7107)
                            } catch (e: Exception) {
                                pendingCreatePathResult = null
                                pendingCreatePath = null
                                result.error("SAVE_FAILED", e.message, null)
                            }
                        }
                    }
                    "writeFileToUri" -> {
                        val uriText = call.argument<String>("uri")
                        val path = call.argument<String>("path")
                        if (uriText.isNullOrBlank() || path.isNullOrBlank()) {
                            result.error("SAVE_FAILED", "uri/path missing", null)
                        } else ioExecutor.execute {
                            try {
                                writeFileVerified(Uri.parse(uriText), File(path), "wt")
                                mainHandler.post { result.success(true) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("SAVE_FAILED", e.message, null) }
                            }
                        }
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

        // ---- Fast external open / password-tool picker (Claude v46) ----
        fastChannel = MethodChannel(messenger, "sp_docs/native")
        fastChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitial" -> result.success(initialExternalPayload())
                "describe" -> {
                    val uriText = call.argument<String>("uri")
                    if (uriText.isNullOrBlank()) result.success(null)
                    else replyFast(result) { describeDocument(Uri.parse(uriText)) }
                }
                "openFd" -> {
                    val uriText = call.argument<String>("uri")
                    if (uriText.isNullOrBlank()) result.success(null)
                    else replyFast(result) { openFd(Uri.parse(uriText)) }
                }
                "persist" -> {
                    val uriText = call.argument<String>("uri")
                    result.success(!uriText.isNullOrBlank() && persistUri(Uri.parse(uriText)))
                }
                "cancel" -> {
                    copyJobs[call.argument<String>("job")]?.set(true)
                    result.success(null)
                }
                "copyToCache" -> {
                    val job = call.argument<String>("job") ?: "job"
                    val uriText = call.argument<String>("uri")
                    val name = call.argument<String>("name") ?: "Document.pdf"
                    if (uriText.isNullOrBlank()) {
                        result.error("OPEN_FAILED", "uri missing", null)
                    } else {
                        val cancelled = AtomicBoolean(false)
                        copyJobs[job] = cancelled
                        replyFast(result) {
                            try {
                                copyUriToCache(Uri.parse(uriText), name, job, cancelled)
                            } finally {
                                copyJobs.remove(job)
                            }
                        }
                    }
                }
                "pickPdf" -> {
                    if (pendingPickPdfResult != null) {
                        result.error("OPEN_FAILED", "Picker already open", null)
                    } else {
                        pendingPickPdfResult = result
                        val pick = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "application/pdf"
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                        }
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(pick, 7106)
                        } catch (e: Exception) {
                            pendingPickPdfResult = null
                            result.error("OPEN_FAILED", e.message, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        // Cold start from a VIEW/SEND intent: stash metadata only.
        captureViewIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val uri = viewPdfUri(intent) ?: return
        takePersistable(uri, intent.flags)
        val payload = externalPayload(uri, intent.type)
        if (fastChannel == null) {
            pendingExternalUri = uri
            pendingExternalMime = intent.type
            pendingPdfUri = uri
            pendingPdfName = payload["name"] as String
        } else {
            // Reader route is pushed from this metadata immediately;
            // provider name/size and document bytes are never awaited here.
            fastChannel?.invokeMethod("open", payload)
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
        pendingExternalUri = uri
        pendingExternalMime = intent?.type
        pendingPdfUri = uri
        pendingPdfName = uri.lastPathSegment?.substringAfterLast('/')
            ?.takeIf { it.isNotBlank() } ?: "Document.pdf"
    }

    private fun viewPdfUri(intent: Intent?): Uri? {
        if (intent == null) return null
        val uri = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
            }
            else -> null
        } ?: return null
        if (uri.scheme != "content" && uri.scheme != "file") return null
        // Another app must never make us open our own private files.
        if (uri.scheme == "file") {
            val path = uri.path ?: return null
            try {
                val canonical = File(path).canonicalPath
                if (canonical.startsWith(applicationInfo.dataDir) ||
                    canonical.startsWith("/data/data/")) return null
            } catch (_: Exception) {
                return null
            }
        }
        return uri
    }

    private fun externalPayload(uri: Uri, mime: String?): Map<String, Any> {
        val segment = uri.lastPathSegment?.substringAfterLast('/')
        val name = if (!segment.isNullOrBlank()) segment else "Document.pdf"
        val payload = mutableMapOf<String, Any>(
            "uri" to uri.toString(),
            "name" to name,
            "size" to -1L
        )
        if (!mime.isNullOrBlank()) payload["mime"] = mime
        if (uri.scheme == "file" && !uri.path.isNullOrBlank()) {
            payload["path"] = uri.path!!
            try {
                val f = File(uri.path!!)
                if (f.exists()) payload["size"] = f.length()
            } catch (_: Exception) {}
        }
        return payload
    }

    private fun initialExternalPayload(): Map<String, Any>? {
        val uri = pendingExternalUri ?: pendingPdfUri ?: return null
        val mime = pendingExternalMime
        pendingExternalUri = null
        pendingExternalMime = null
        pendingPdfUri = null
        pendingPdfName = null
        return externalPayload(uri, mime)
    }

    private fun replyFast(result: MethodChannel.Result, work: () -> Any?) {
        ioExecutor.execute {
            try {
                val value = work()
                mainHandler.post { result.success(value) }
            } catch (e: Exception) {
                mainHandler.post { result.error("OPEN_FAILED", e.message, null) }
            }
        }
    }

    /// Name/size/mime only. Never reads document content.
    private fun describeDocument(uri: Uri): Map<String, Any> {
        var name = uri.lastPathSegment?.substringAfterLast('/')
            ?.takeIf { it.isNotBlank() } ?: "Document.pdf"
        var size = -1L
        var mime: String? = null
        if (uri.scheme == "file" && !uri.path.isNullOrBlank()) {
            val f = File(uri.path!!)
            if (f.exists()) {
                name = f.name
                size = f.length()
            }
            return mapOf(
                "uri" to uri.toString(), "path" to (uri.path ?: ""),
                "name" to name, "size" to size
            )
        }
        try { mime = contentResolver.getType(uri) } catch (_: Exception) {}
        try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null, null, null
            )?.use { c ->
                if (c.moveToFirst()) {
                    val n = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val s = c.getColumnIndex(OpenableColumns.SIZE)
                    if (n >= 0 && !c.isNull(n)) {
                        c.getString(n)?.takeIf { it.isNotBlank() }?.let { name = it }
                    }
                    if (s >= 0 && !c.isNull(s)) size = c.getLong(s)
                }
            }
        } catch (_: Exception) {}
        if (size <= 0) size = queryDocumentSize(uri)
        val payload = mutableMapOf<String, Any>(
            "uri" to uri.toString(), "name" to name, "size" to size
        )
        if (!mime.isNullOrBlank()) payload["mime"] = mime!!
        return payload
    }

    /// Detached seekable fd: Dart owns it and closes it.
    /// Null means the provider cannot give random access; Dart then
    /// shows the reader and falls back to a progress copy.
    private fun openFd(uri: Uri): Map<String, Any>? {
        if (uri.scheme == "file" && !uri.path.isNullOrBlank()) {
            val f = File(uri.path!!)
            if (!f.exists() || f.length() <= 0) return null
            val pfd = android.os.ParcelFileDescriptor.open(
                f, android.os.ParcelFileDescriptor.MODE_READ_ONLY)
            return mapOf("fd" to pfd.detachFd(), "size" to f.length())
        }
        val pfd = try {
            contentResolver.openFileDescriptor(uri, "r")
        } catch (_: Exception) {
            null
        } ?: return null
        return try {
            // Pipes fail lseek; regular provider files pass.
            Os.lseek(pfd.fileDescriptor, 0, OsConstants.SEEK_CUR)
            val size = pfd.statSize
            if (size <= 0) {
                pfd.close(); null
            } else {
                mapOf("fd" to pfd.detachFd(), "size" to size)
            }
        } catch (_: Exception) {
            try { pfd.close() } catch (_: Exception) {}
            null
        }
    }

    private fun persistUri(uri: Uri): Boolean = try {
        contentResolver.takePersistableUriPermission(
            uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        true
    } catch (_: Exception) {
        false
    }

    private fun copyUriToCache(
        uri: Uri, name: String, job: String, cancelled: AtomicBoolean
    ): String {
        if (uri.scheme == "file" && !uri.path.isNullOrBlank()) {
            val f = File(uri.path!!)
            if (f.exists() && f.length() > 0) return f.absolutePath
        }
        val dir = File(cacheDir, "sp_open").apply { mkdirs() }
        val safe = name.replace(Regex("[^\\p{L}\\p{N}._ -]"), "_")
            .takeLast(60).ifBlank { "Document.pdf" }
        val size = describeDocument(uri)["size"] as? Long ?: -1L
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(uri.toString().toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }.take(20)
        val target = File(dir, "${digest}_${size}_$safe")
        if (size > 0 && target.exists() && target.length() == size) {
            target.setLastModified(System.currentTimeMillis())
            return target.absolutePath
        }
        if (size > 0 && dir.usableSpace < size + 50L * 1024 * 1024) {
            throw IllegalStateException("Not enough storage")
        }
        trimFastCache(dir, target)
        val part = File.createTempFile("copy", ".part", dir)
        try {
            val input = contentResolver.openInputStream(uri)
                ?: throw IllegalStateException("Could not read this file")
            input.use { stream ->
                FileOutputStream(part).use { output ->
                    val buffer = ByteArray(256 * 1024)
                    var done = 0L
                    var last = -1
                    while (true) {
                        if (cancelled.get()) throw InterruptedException("Cancelled")
                        val n = stream.read(buffer)
                        if (n < 0) break
                        if (n == 0) continue
                        output.write(buffer, 0, n)
                        done += n
                        val percent = if (size > 0) (done * 100 / size).toInt() else -1
                        if (percent != last) {
                            last = percent
                            val value = if (percent < 0) -1.0 else percent / 100.0
                            mainHandler.post {
                                fastChannel?.invokeMethod(
                                    "progress", mapOf("job" to job, "value" to value))
                            }
                        }
                    }
                    output.flush()
                    try { output.fd.sync() } catch (_: Exception) {}
                }
            }
            if (part.length() <= 0) throw IllegalStateException("This file is empty")
            if (target.exists()) target.delete()
            if (!part.renameTo(target)) {
                part.copyTo(target, overwrite = true)
                part.delete()
            }
            return target.absolutePath
        } finally {
            try { part.delete() } catch (_: Exception) {}
        }
    }

    private fun trimFastCache(dir: File, keep: File) {
        var total = 0L
        dir.listFiles()?.sortedByDescending { it.lastModified() }?.forEach {
            if (it.name.endsWith(".part") || it == keep) return@forEach
            total += it.length()
            if (total > 500L * 1024 * 1024) it.delete()
        }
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


    /// Stream a file to a content URI without loading it into RAM.
    private fun writeFileVerified(uri: Uri, file: File, mode: String? = null) {
        if (!file.exists() || file.length() <= 0) {
            throw IllegalStateException("Nothing to save (0 bytes)")
        }
        val stream: OutputStream = (if (mode == null)
            contentResolver.openOutputStream(uri)
        else contentResolver.openOutputStream(uri, mode))
            ?: throw IllegalStateException("Could not open location for writing")
        stream.use { out ->
            file.inputStream().use { input ->
                val buffer = ByteArray(256 * 1024)
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    if (n > 0) out.write(buffer, 0, n)
                }
            }
            out.flush()
            if (out is FileOutputStream) {
                try { out.fd.sync() } catch (_: Exception) {}
            }
        }
        val stored = storedSize(uri)
        if (stored in 0 until file.length()) {
            throw IllegalStateException(
                "Save incomplete: only $stored of ${file.length()} bytes written")
        }
        try { contentResolver.notifyChange(uri, null) } catch (_: Exception) {}
    }

    private fun copyFileVerified(src: File, dest: File) {
        if (!src.exists() || src.length() <= 0) {
            throw IllegalStateException("Nothing to save (0 bytes)")
        }
        dest.parentFile?.mkdirs()
        FileOutputStream(dest).use { out ->
            src.inputStream().use { input ->
                val buffer = ByteArray(256 * 1024)
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    if (n > 0) out.write(buffer, 0, n)
                }
            }
            out.flush()
            try { out.fd.sync() } catch (_: Exception) {}
        }
        if (dest.length() != src.length()) {
            throw IllegalStateException(
                "Save incomplete: only ${dest.length()} of ${src.length()} bytes written")
        }
    }

    private fun saveImagePath(file: File, name: String, folder: String): String {
        val safeName = if (name.lowercase().endsWith(".jpg") ||
            name.lowercase().endsWith(".jpeg")) name else "$name.jpg"
        val relPath = "Pictures/SP Docs Pro/$folder"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, safeName)
                put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
                put(MediaStore.Images.Media.RELATIVE_PATH, relPath)
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
            val collection = MediaStore.Images.Media.getContentUri(
                MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val uri = contentResolver.insert(collection, values)
                ?: throw IllegalStateException("Could not create Gallery entry")
            try { writeFileVerified(uri, file) } catch (e: Exception) {
                try { contentResolver.delete(uri, null, null) } catch (_: Exception) {}
                throw e
            }
            values.clear()
            values.put(MediaStore.Images.Media.SIZE, file.length())
            values.put(MediaStore.Images.Media.DATE_MODIFIED,
                System.currentTimeMillis() / 1000)
            values.put(MediaStore.Images.Media.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)
            return uri.toString()
        }
        @Suppress("DEPRECATION")
        val base = Environment.getExternalStoragePublicDirectory(
            Environment.DIRECTORY_PICTURES)
        val dir = File(base, "SP Docs Pro/$folder")
        if (!dir.exists()) dir.mkdirs()
        val dest = File(dir, safeName)
        copyFileVerified(file, dest)
        MediaScannerConnection.scanFile(
            this, arrayOf(dest.absolutePath), arrayOf("image/jpeg"), null)
        return dest.absolutePath
    }

    private fun saveFilePathToDownloads(file: File, name: String, mime: String): String {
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
            try { writeFileVerified(uri, file) } catch (e: Exception) {
                try { contentResolver.delete(uri, null, null) } catch (_: Exception) {}
                throw e
            }
            values.clear()
            values.put(MediaStore.Downloads.SIZE, file.length())
            values.put(MediaStore.Downloads.DATE_MODIFIED,
                System.currentTimeMillis() / 1000)
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)
            return uri.toString()
        }
        @Suppress("DEPRECATION")
        val base = Environment.getExternalStoragePublicDirectory(
            Environment.DIRECTORY_DOWNLOADS)
        val dir = File(base, "SP Docs Pro")
        if (!dir.exists() && !dir.mkdirs()) {
            throw IllegalStateException("Could not create Downloads/SP Docs Pro folder")
        }
        var dest = File(dir, name)
        var n = 1
        val dot = name.lastIndexOf('.')
        while (dest.exists()) {
            val stem = if (dot > 0) name.substring(0, dot) else name
            val ext = if (dot > 0) name.substring(dot) else ""
            dest = File(dir, "$stem ($n)$ext"); n++
        }
        copyFileVerified(file, dest)
        MediaScannerConnection.scanFile(
            this, arrayOf(dest.absolutePath), arrayOf(mime), null)
        return dest.absolutePath
    }

    override fun onDestroy() {
        copyJobs.values.forEach { it.set(true) }
        ioExecutor.shutdown()
        super.onDestroy()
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
