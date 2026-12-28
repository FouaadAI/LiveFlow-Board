package com.fouaadai.liveflow

import android.content.Context
import android.system.Os
import java.io.BufferedInputStream
import java.io.File
import java.util.zip.ZipInputStream

/**
 * Makes the espeak-ng data of the Piper engine available as real files.
 *
 * The data ships inside the APK as ONE zip asset of the `:native_piper`
 * module (`assets/espeak-ng-data.zip`, compiled from the pinned
 * espeak-ng sources, see docs/flutter_native_ai.md). It is bundled as a
 * single archive because the 365 individual data files cannot pass the
 * binary-file limits of the project's upload path, while one archive
 * can. espeak-ng needs a real directory at runtime, so the first TTS
 * load extracts the archive once into `filesDir/espeak-ng-data` and
 * publishes its path through the `ESPEAK_DATA_PATH` environment
 * variable, which `lf_piper_load` reads.
 *
 * Extraction is atomic (temp directory + rename) and self-checking: a
 * stamp file written last records the entry count and the total
 * uncompressed size of the extracted tree; a later start re-extracts
 * when the stamp is missing or the tree no longer matches it. When
 * the bundled data is regenerated, bump [STAMP_NAME] so devices
 * re-extract the new tree.
 *
 * Best effort by design: when extraction fails, the native load fails
 * with ESPEAK_DATA_UNAVAILABLE and the app falls back to the device
 * voice — Piper is never claimed without its data.
 */
object PiperData {

    private const val ASSET_ZIP = "espeak-ng-data.zip"
    private const val DATA_DIR = "espeak-ng-data"
    private const val TEMP_DIR = "espeak-ng-data.tmp"

    // Stamp file inside the extracted tree. Bump the version suffix
    // when the bundled data is regenerated from newer espeak-ng
    // sources; a missing stamp re-extracts the tree once.
    private const val STAMP_NAME = ".liveflow-extracted-espeak-zip-212928b3-v1"

    // Files espeak-ng cannot work without; their presence anchors the
    // stamp check (a half-extracted tree never passes).
    private val ANCHOR_FILES = listOf("phontab", "phondata")

    @Volatile
    private var prepared = false

    fun ensureReady(context: Context) {
        if (prepared) return
        synchronized(this) {
            if (prepared) return
            try {
                val dir = File(context.filesDir, DATA_DIR)
                if (!isExtractionCurrent(dir)) {
                    extractArchive(context, dir)
                }
                Os.setenv("ESPEAK_DATA_PATH", dir.absolutePath, true)
                prepared = true
            } catch (error: Throwable) {
                // Deliberately swallowed: the native side reports the
                // missing data as ESPEAK_DATA_UNAVAILABLE on load.
            }
        }
    }

    /**
     * True when [dir] holds a complete extraction of the bundled
     * archive: the stamp exists, its recorded fingerprint matches the
     * files actually on disk, and the anchor files are present.
     */
    private fun isExtractionCurrent(dir: File): Boolean {
        val stamp = File(dir, STAMP_NAME)
        if (!stamp.isFile) return false
        val expected = parseStamp(stamp.readText()) ?: return false
        for (anchor in ANCHOR_FILES) {
            if (!File(dir, anchor).isFile) return false
        }
        var entries = 0
        var bytes = 0L
        dir.walkTopDown().forEach { file ->
            if (file.isFile && file.name != STAMP_NAME) {
                entries++
                bytes += file.length()
            }
        }
        return entries == expected.first && bytes == expected.second
    }

    private fun parseStamp(text: String): Pair<Int, Long>? {
        // Format: "entries=<n>;bytes=<n>" (see extractArchive).
        var entries: Int? = null
        var bytes: Long? = null
        for (part in text.trim().split(";")) {
            val kv = part.split("=", limit = 2)
            if (kv.size != 2) continue
            when (kv[0]) {
                "entries" -> entries = kv[1].toIntOrNull()
                "bytes" -> bytes = kv[1].toLongOrNull()
            }
        }
        val e = entries ?: return null
        val b = bytes ?: return null
        return Pair(e, b)
    }

    /**
     * Extracts the zip asset into [dir] atomically: the tree is built
     * in a sibling temp directory, the stamp is written last, then the
     * temp directory replaces [dir] in one rename. Any failure leaves
     * no half-written tree behind at [dir].
     */
    private fun extractArchive(context: Context, dir: File) {
        val temp = File(context.filesDir, TEMP_DIR)
        temp.deleteRecursively()
        check(temp.mkdirs()) { "cannot create $temp" }
        var entries = 0
        var bytes = 0L
        try {
            val tempRoot = temp.canonicalFile
            context.assets.open(ASSET_ZIP).use { raw ->
                ZipInputStream(BufferedInputStream(raw)).use { zip ->
                    while (true) {
                        val entry = zip.nextEntry ?: break
                        if (entry.isDirectory) continue
                        val out = File(temp, entry.name).canonicalFile
                        // Zip-slip guard: entries of the bundled
                        // archive are relative paths inside the tree.
                        require(out.path.startsWith(tempRoot.path + File.separator)) {
                            "zip entry escapes target dir: ${entry.name}"
                        }
                        out.parentFile?.mkdirs()
                        // Count the bytes actually written: a zip
                        // entry's declared size can be unknown (-1)
                        // until its data has been read.
                        out.outputStream().use { output ->
                            bytes += zip.copyTo(output)
                        }
                        entries++
                    }
                }
            }
        } catch (error: Throwable) {
            temp.deleteRecursively()
            throw error
        }
        check(entries > 0) { "empty espeak data archive" }
        for (anchor in ANCHOR_FILES) {
            check(File(temp, anchor).isFile) { "anchor file missing: $anchor" }
        }
        // The stamp goes in last: its presence certifies a complete,
        // verified extraction.
        File(temp, STAMP_NAME).writeText("entries=$entries;bytes=$bytes")
        dir.deleteRecursively()
        check(temp.renameTo(dir)) { "cannot move $temp to $dir" }
    }
}
