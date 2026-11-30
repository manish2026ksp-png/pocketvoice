package com.melyqon.pocketvoice

import android.content.ContentValues
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import android.provider.MediaStore
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.File
import java.security.MessageDigest
import java.util.zip.ZipInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val io = Executors.newSingleThreadExecutor()
    private val audioExec = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var track: AudioTrack? = null
    @Volatile private var framesWritten = 0L
    private val sampleRate = 24000

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pocketvoice/native")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "copyModels" -> {
                        val dest = call.argument<String>("dest")!!
                        io.execute {
                            try {
                                val n = copyModels(dest)
                                main.post { result.success(n) }
                            } catch (e: Exception) {
                                main.post { result.error("copy", e.message, null) }
                            }
                        }
                    }
                    "sha256" -> {
                        val path = call.argument<String>("path")!!
                        io.execute {
                            try {
                                val r = sha256(path)
                                main.post { result.success(r) }
                            } catch (e: Exception) {
                                main.post { result.error("sha", e.message, null) }
                            }
                        }
                    }
                    "unzip" -> {
                        val src = call.argument<String>("src")!!
                        val dest = call.argument<String>("dest")!!
                        io.execute {
                            try {
                                unzip(src, dest)
                                main.post { result.success(null) }
                            } catch (e: Exception) {
                                main.post { result.error("unzip", e.message, null) }
                            }
                        }
                    }
                    "saveToDownloads" -> {
                        val path = call.argument<String>("path")!!
                        val name = call.argument<String>("name")!!
                        io.execute {
                            try {
                                val where = saveToDownloads(path, name)
                                main.post { result.success(where) }
                            } catch (e: Exception) {
                                main.post { result.error("save", e.message, null) }
                            }
                        }
                    }
                    "audioStart" -> audioExec.execute {
                        try {
                            startTrack()
                            main.post { result.success(null) }
                        } catch (e: Exception) {
                            main.post { result.error("audio", e.message, null) }
                        }
                    }
                    "audioWrite" -> {
                        val bytes = call.argument<ByteArray>("data")!!
                        audioExec.execute {
                            try {
                                val fb = ByteBuffer.wrap(bytes).order(ByteOrder.nativeOrder()).asFloatBuffer()
                                val arr = FloatArray(fb.remaining())
                                fb.get(arr)
                                track?.write(arr, 0, arr.size, AudioTrack.WRITE_BLOCKING)
                                framesWritten += arr.size
                                main.post { result.success(null) }
                            } catch (e: Exception) {
                                main.post { result.error("audio", e.message, null) }
                            }
                        }
                    }
                    "audioStop" -> {
                        val drain = call.argument<Boolean>("drain") ?: true
                        audioExec.execute {
                            try { stopTrack(drain) } catch (_: Exception) {}
                            main.post { result.success(null) }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    // Copies the bundled ONNX models out of the APK into app storage (once; skips files that already match).
    private fun copyModels(dest: String): Int {
        val dir = File(dest)
        dir.mkdirs()
        val names = assets.list("models") ?: emptyArray()
        var copied = 0
        for (name in names) {
            val out = File(dir, name)
            // Assets are compressed inside the APK, so openFd() cannot be used.
            // A file only gets its final name after a complete copy (rename below),
            // so "exists" means "finished".
            if (out.exists() && out.length() > 0) continue
            val tmp = File(dir, "$name.part")
            assets.open("models/$name").use { input ->
                tmp.outputStream().use { output -> input.copyTo(output, 1 shl 20) }
            }
            if (!tmp.renameTo(out)) throw RuntimeException("rename failed for $name")
            copied++
        }
        return copied
    }

    private fun sha256(path: String): String {
        val md = MessageDigest.getInstance("SHA-256")
        File(path).inputStream().use { input ->
            val buf = ByteArray(1 shl 20)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                md.update(buf, 0, n)
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    // Streaming unzip (works for ~100 MB archives without loading them into memory).
    private fun unzip(src: String, dest: String) {
        val root = File(dest).canonicalFile
        root.mkdirs()
        ZipInputStream(BufferedInputStream(File(src).inputStream(), 1 shl 20)).use { zin ->
            var entry = zin.nextEntry
            while (entry != null) {
                val out = File(root, entry.name).canonicalFile
                if (out.path != root.path && !out.path.startsWith(root.path + File.separator)) {
                    throw SecurityException("bad zip entry: ${entry.name}")
                }
                if (entry.isDirectory) {
                    out.mkdirs()
                } else {
                    out.parentFile?.mkdirs()
                    out.outputStream().use { zin.copyTo(it, 1 shl 20) }
                }
                zin.closeEntry()
                entry = zin.nextEntry
            }
        }
    }

    // Saves a file to Downloads/PocketVoice (Android 10+), or the app's Music folder on older phones.
    private fun saveToDownloads(src: String, name: String): String {
        val file = File(src)
        if (Build.VERSION.SDK_INT >= 29) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, name)
                put(MediaStore.Downloads.MIME_TYPE, "audio/wav")
                put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/PocketVoice")
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw RuntimeException("could not create file in Downloads")
            contentResolver.openOutputStream(uri)!!.use { out ->
                file.inputStream().use { it.copyTo(out) }
            }
            return "Downloads/PocketVoice"
        }
        val dir = File(getExternalFilesDir(Environment.DIRECTORY_MUSIC), "PocketVoice")
        dir.mkdirs()
        file.copyTo(File(dir, name), overwrite = true)
        return dir.absolutePath
    }

    private fun startTrack() {
        stopTrack(false)
        val minBuf = AudioTrack.getMinBufferSize(
            sampleRate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_FLOAT)
        val t = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build())
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
                    .setSampleRate(sampleRate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build())
            .setBufferSizeInBytes(minBuf * 4)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        framesWritten = 0L
        t.play()
        track = t
    }

    private fun stopTrack(drain: Boolean) {
        val t = track ?: return
        track = null
        try {
            if (drain) {
                // wait until everything written has actually been played (max 8 s)
                val start = System.currentTimeMillis()
                while (t.playbackHeadPosition < framesWritten &&
                    System.currentTimeMillis() - start < 8000) {
                    Thread.sleep(20)
                }
                t.stop()
            } else {
                t.pause(); t.flush(); t.stop()
            }
        } catch (_: Exception) {}
        t.release()
    }
}
