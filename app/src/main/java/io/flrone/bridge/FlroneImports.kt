package io.flrone.bridge

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream

/**
 * The read guards shared by every externally-triggerable import edge: a `.thrbackup` VIEW/SEND
 * (`files.open`), the SAF picker's restore (`backup.open`) and the picker's profile import
 * (`files.pickProfile`). The manifest hands us content URIs from other apps, so the read must
 * not trust the payload's shape or size before it is buffered — a multi-gigabyte stream read
 * with `readBytes()` would OOM the process before any validation could run.
 *
 * Pure JVM: the scheme gate and the cap are pinned by unit tests without an Android device.
 */
object FlroneImports {

    /**
     * A profile document / config handed in from outside is read whole into a string, so a
     * file the size of a video is refused mid-read (the old post-read check refused it only
     * after the full allocation).
     */
    const val MAX_IMPORT_BYTES: Long = 16L * 1024 * 1024

    /**
     * A `.thrbackup` container is a THRN archive of a SQLite database; a large catalog can
     * legitimately exceed the 16 MiB import cap, so the SAF restore edge gets the subscription
     * fetcher's own budget (SubscriptionFetch.MAX_BYTES) instead of no cap at all.
     *
     * S-10: the *external* `.thrbackup` edge (`files.open` from a VIEW/SEND intent,
     * [FlroneProfiles.decodeFile]) reads with this cap too. It used to read with
     * [MAX_IMPORT_BYTES], so a backup the SAF picker restored fine was refused as "too large"
     * when the same file was shared into the app — the two ways in disagreed by 4×.
     */
    const val MAX_BACKUP_BYTES: Long = 64L * 1024 * 1024

    /**
     * S-10: the second half of a container-or-text read. The payload is read with
     * [MAX_BACKUP_BYTES] because it may be a container, and once the THRN magic says it is not,
     * the text importer's smaller cap applies *before* the bytes are decoded into a String —
     * a 60 MiB text file would otherwise become a 120 MiB UTF-16 string.
     */
    fun requireTextCap(size: Int, tooLargeMessage: String) {
        if (size.toLong() > MAX_IMPORT_BYTES) throw TooLarge(tooLargeMessage)
    }

    /**
     * The whole-file half of that guard, for `backup.container`'s readBytes/writeBytes: they move
     * one whole (confined) file across the channel as a single base64 string, so a file past the
     * backup budget would become a multi-MB heap spike in the platform process. Checked before
     * the file is read or written, never after.
     */
    fun requireFileCap(size: Long, tooLargeMessage: String) {
        if (size > MAX_BACKUP_BYTES) throw TooLarge(tooLargeMessage)
    }

    /**
     * The only scheme an outside file may ride. S-05: `file://` is refused —
     * Android 7+ has no cross-app `file` URIs, and accepting them let any app
     * point us at an internal path and have it parsed with our privileges.
     * `content` is what SAF and share sheets grant us. Anything else (http,
     * jar, javascript, …) must be refused before
     * [android.content.ContentResolver.openInputStream] sees it.
     */
    val OPENABLE_SCHEMES = setOf("content")

    /** The payload exceeded its cap; [message] is the text the UI shows. */
    class TooLarge(message: String) : Exception(message)

    /** The URI scheme is not one a file import may be handed. */
    class UnsupportedScheme(val scheme: String) :
        Exception("This file cannot be opened from \"${scheme}\"")

    /**
     * The scheme half of the guard, split from [android.net.Uri] so a JVM test can pin it.
     * The comparison is case-insensitive: Android normalises schemes, but a hand-built
     * intent's `dataString` does not have to have gone through that normalisation.
     */
    fun requireOpenableScheme(scheme: String?) {
        if (scheme == null || scheme.lowercase() !in OPENABLE_SCHEMES) {
            throw UnsupportedScheme(scheme.orEmpty())
        }
    }

    /**
     * Reads [input] whole, refusing anything beyond [maxBytes] before it is buffered. The
     * stream is always consumed through a fixed 64 KiB window, so an oversized payload costs
     * bounded memory and the refusal message the caller chose, never an OutOfMemoryError.
     */
    fun readCapped(input: InputStream, maxBytes: Long, tooLargeMessage: String): ByteArray {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        input.use {
            while (true) {
                val read = it.read(buffer)
                if (read < 0) break
                if (out.size() + read > maxBytes) throw TooLarge(tooLargeMessage)
                out.write(buffer, 0, read)
            }
        }
        return out.toByteArray()
    }

    /**
     * S-07 host side: copies [input] into [target] through a fixed 64 KiB window,
     * refusing anything beyond [maxBytes] *during* the copy. Returns the byte
     * count so the caller can apply a second, smaller cap before decoding the
     * file as text (see [requireTextCap]).
     *
     * Unlike [readCapped] the payload is never buffered whole: the SAF picker
     * and the VIEW/SEND share edge can hand a container of up to
     * [MAX_BACKUP_BYTES] to the staged, streaming decoder without a second
     * 64 MiB heap copy. A refused or broken transfer deletes the partial file,
     * so a half-written container can never reach a decoder.
     */
    fun copyCapped(
        input: InputStream,
        target: File,
        maxBytes: Long,
        tooLargeMessage: String,
    ): Long {
        val buffer = ByteArray(64 * 1024)
        var written = 0L
        var failed = false
        try {
            input.use { source ->
                target.outputStream().use { sink ->
                    while (true) {
                        val read = source.read(buffer)
                        if (read < 0) break
                        written += read
                        if (written > maxBytes) throw TooLarge(tooLargeMessage)
                        sink.write(buffer, 0, read)
                    }
                }
            }
            return written
        } catch (e: Throwable) {
            failed = true
            throw e
        } finally {
            if (failed) runCatching { target.delete() }
        }
    }
}
