package com.carriez.flutter_hbb

import android.app.Application
import android.os.Build
import android.util.Log
import ffi.FFI
import java.io.File

class MainApplication : Application() {
    internal val documentStorage by lazy { DocumentStorage(this) }
    @Volatile
    private var meshProcess: Process? = null

    @androidx.annotation.Keep
    fun rustDocumentStorage(request: String): String = documentStorage.request(request)

    companion object {
        private const val TAG = "MainApplication"
    }

    override fun onCreate() {
        super.onCreate()
        Log.d(TAG, "App start")
        FFI.onAppStart(applicationContext)
        startCastboxMesh()
    }

    private fun startCastboxMesh() {
        Thread {
            try {
                val bin = File(applicationInfo.nativeLibraryDir, "libcastboxmesh.so")
                if (!bin.exists()) {
                    Log.w(TAG, "libcastboxmesh.so not found in ${applicationInfo.nativeLibraryDir}")
                    return@Thread
                }
                val stateDir = File(filesDir, "castbox-mesh")
                stateDir.mkdirs()
                val safeModel = (Build.MODEL ?: "phone")
                    .lowercase()
                    .replace(Regex("[^a-z0-9-]"), "-")
                    .replace(Regex("-+"), "-")
                    .trim('-')
                    .take(24)
                    .ifEmpty { "phone" }
                val pb = ProcessBuilder(
                    bin.absolutePath,
                    "--hostname", "cbx-$safeModel",
                    "--state-dir", stateDir.absolutePath
                )
                pb.environment()["HOME"] = filesDir.absolutePath
                pb.environment()["XDG_CONFIG_HOME"] = filesDir.absolutePath
                pb.environment()["TMPDIR"] = cacheDir.absolutePath
                pb.redirectErrorStream(true)
                val proc = pb.start()
                meshProcess = proc
                Log.i(TAG, "castbox-mesh started (cbx-$safeModel)")
                proc.inputStream.bufferedReader().forEachLine { line ->
                    Log.i("CastboxMesh", line)
                }
                val code = proc.waitFor()
                Log.w("CastboxMesh", "castbox-mesh exited with code $code")
            } catch (e: Throwable) {
                Log.w(TAG, "castbox-mesh launch skipped: ${e.message}")
            }
        }.apply {
            isDaemon = true
            start()
        }
    }
}
