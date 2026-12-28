package com.fouaadai.liveflow

import android.content.Context
import android.system.Os
import java.io.File

/**
 * Makes the espeak-ng data of the Piper engine available as real files.
 *
 * The data ships inside the APK as assets of the `:native_piper` module
 * (`assets/espeak-ng-data`, compiled from the pinned espeak-ng sources,
 * see docs/flutter_native_ai.md). espeak-ng needs a real directory at
 * runtime, so the first TTS load extracts the tree once into
 * `filesDir/espeak-ng-data` and publishes its path through the
 * `ESPEAK_DATA_PATH` environment variable, which `lf_piper_load` reads.
 *
 * Best effort by design: when extraction fails, the native load fails
 * with ESPEAK_DATA_UNAVAILABLE and the app falls back to the device
 * voice — Piper is never claimed without its data.
 */
object PiperData {

    private const val ASSET_ROOT = "espeak-ng-data"

    // Bump when the bundled data is regenerated from newer espeak-ng
    // sources; a missing stamp re-extracts the tree once.
    private const val DATA_STAMP = ".liveflow-extracted-espeak-ng-212928b3"

    @Volatile
    private var prepared = false

    fun ensureReady(context: Context) {
        if (prepared) return
        synchronized(this) {
            if (prepared) return
            try {
                val dir = File(context.filesDir, ASSET_ROOT)
                val stamp = File(dir, DATA_STAMP)
                if (!stamp.exists()) {
                    dir.deleteRecursively()
                    extract(context, ASSET_ROOT, dir)
                    stamp.writeText("ok")
                }
                Os.setenv("ESPEAK_DATA_PATH", dir.absolutePath, true)
                prepared = true
            } catch (error: Throwable) {
                // Deliberately swallowed: the native side reports the
                // missing data as ESPEAK_DATA_UNAVAILABLE on load.
            }
        }
    }

    private fun extract(context: Context, assetPath: String, out: File) {
        val children = context.assets.list(assetPath) ?: emptyArray()
        if (children.isEmpty()) {
            out.parentFile?.mkdirs()
            context.assets.open(assetPath).use { input ->
                out.outputStream().use { output -> input.copyTo(output) }
            }
            return
        }
        out.mkdirs()
        for (child in children) {
            extract(context, "$assetPath/$child", File(out, child))
        }
    }
}
