package io.nekohasekai.sagernet.database.backup

import io.nekohasekai.sagernet.document.json.JsonInput
import io.nekohasekai.sagernet.document.json.JsonObject
import java.io.BufferedInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

/**
 * The desktop's `.thrbackup` container (dialog_basic_settings.cpp:492-835): a QDataStream (little-endian, Qt_6_0)
 * of the magic "THRN", a quint32 format version, the compact metadata JSON as a QString (UTF-16LE) and a
 * QMap<QString, QByteArray> of files: [DATABASE] (a SQLite file) and [DESKTOP_ICONS]`<name>` (the desktop's tray
 * icons); older Android builds also wrote `android/custom_icon/<name>`. Only the database is decoded; every other
 * entry is skipped. Formats 1..2 are read as strictly as Qt reads them.
 *
 * Read-only now (ADR 0005 phase 4): backup creation and the Room write-back both live in Dart
 * (`flutter/lib/services/backup_write.dart`). What stays here is the decoder the SAF import path needs.
 */
object ThrBackup {

    /** BACKUP_FORMAT_VERSION. Only a reader now: version 2 is the newest this decoder accepts. */
    const val FORMAT_VERSION = 2

    const val PLATFORM_ANDROID = "android"
    const val DATABASE = "database"
    const val DESKTOP_ICONS = "icons/"

    private val MAGIC = byteArrayOf(0x54, 0x48, 0x52, 0x4E)
    private const val NULL_SIZE = 0xFFFFFFFFL

    /** 0xFFFFFFFE only announces a 64-bit size from Qt_6_7 on, so a Qt_6_0 stream holds at most this. */
    private const val MAX_SIZE = 0xFFFFFFFDL
    private const val MAX_TEXT = 16L shl 20

    /**
     * S-06: a 16 MiB container can declare millions of zero-length entries;
     * every key would become a `LinkedHashSet` / `Map` entry on the Kotlin and
     * Dart sides. A real backup holds one database plus an icon per profile.
     */
    const val MAX_ENTRIES = 4096L
    private const val MAX_KEY_BYTES = 512L * 1024

    enum class Kind { NOT_BACKUP, UNSUPPORTED_VERSION, CORRUPT }

    class FormatException(val kind: Kind, message: String, val version: Long = 0L) : IOException(message)

    /** Configs::BackupParts (Database.h:29-39). */
    data class Parts(
        val profiles: Boolean = false,
        val routes: Boolean = false,
        val settings: Boolean = false,
        val otp: Boolean = false,
        val icons: Boolean = false,
    ) {
        fun anyDb(): Boolean = profiles || routes || settings || otp
        fun any(): Boolean = anyDb() || icons
    }

    /** A parsed container; the database entry went to the file given to [read]. */
    class Contents(
        val formatVersion: Int,
        val meta: JsonObject,
        val keys: Set<String>,
    ) {
        val parts: Parts = partsFromMeta(formatVersion, meta, keys)
        val createdAt: String get() = meta.string("created_at")
        val platform: String get() = meta.string("platform")
        val isAndroid: Boolean get() = platform == PLATFORM_ANDROID

        /** The name of the device that made the backup, empty when unknown; untrusted, plain text only. */
        val deviceName: String get() = meta.obj("device").string("name")
    }

    /** Whether [input] starts with the magic; consumes up to 4 bytes. */
    fun hasMagic(input: InputStream): Boolean {
        val head = ByteArray(4)
        var n = 0
        while (n < 4) {
            val r = input.read(head, n, 4 - n)
            if (r < 0) return false
            n += r
        }
        return head.contentEquals(MAGIC)
    }

    /**
     * Reads a container. The [DATABASE] entry is streamed into [database] (skipped when null); all other entries are
     * skipped. Trailing bytes are ignored, like Qt does.
     */
    fun read(input: InputStream, database: File?): Contents {
        val r = Reader(if (input is BufferedInputStream) input else BufferedInputStream(input, 64 * 1024))
        if (!hasMagic(r.input)) throw FormatException(Kind.NOT_BACKUP, "Not a valid Throne backup file.")
        val version = r.u32()
        if (version < 1 || version > FORMAT_VERSION) {
            throw FormatException(Kind.UNSUPPORTED_VERSION, "Unsupported backup format version: $version", version)
        }
        val metaText = r.qstring()
        val meta = metaText?.let { JsonInput.parseObjectOrNull(it) } ?: JsonObject()
        val count = r.u32()
        if (count == NULL_SIZE || count > MAX_ENTRIES) throw corrupt("invalid entry count")
        val keys = LinkedHashSet<String>()
        var keyBytes = 0L
        var i = 0L
        while (i < count) {
            val key = r.qstring() ?: throw corrupt("null entry name")
            keyBytes += key.length * 2L // QString is UTF-16LE on the wire
            if (keyBytes > MAX_KEY_BYTES) throw corrupt("entry names too large")
            val size = r.size() ?: 0L
            keys.add(key)
            if (key == DATABASE && database != null) {
                database.outputStream().use { r.copy(size, it) }
            } else {
                r.copy(size, null)
            }
            i++
        }
        return Contents(version.toInt(), meta, keys)
    }

    /** BackupPartsFromMeta (dialog_basic_settings.cpp:496-515); only JSON `true` counts, as QJsonValue::toBool. */
    fun partsFromMeta(formatVersion: Int, meta: JsonObject, keys: Collection<String>): Parts {
        val hasDatabase = DATABASE in keys
        val hasIcons = keys.any { it.startsWith(DESKTOP_ICONS) }
        if (formatVersion >= 2 && meta.contains("parts")) {
            val po = meta.obj("parts")
            return Parts(
                profiles = po.bool("profiles") && hasDatabase,
                routes = po.bool("routes") && hasDatabase,
                settings = po.bool("settings") && hasDatabase,
                otp = po.bool("otp") && hasDatabase,
                icons = po.bool("icons") && hasIcons,
            )
        }
        return Parts(profiles = hasDatabase, routes = hasDatabase, settings = hasDatabase, icons = hasIcons)
    }

    private fun corrupt(what: String) = FormatException(Kind.CORRUPT, "Damaged backup file: $what")

    private class Reader(val input: InputStream) {
        private val four = ByteArray(4)
        private val buffer = ByteArray(64 * 1024)

        fun readFully(b: ByteArray, len: Int) {
            var n = 0
            while (n < len) {
                val r = input.read(b, n, len - n)
                if (r < 0) throw corrupt("unexpected end of file")
                n += r
            }
        }

        fun u32(): Long {
            readFully(four, 4)
            return (four[0].toLong() and 0xFF) or ((four[1].toLong() and 0xFF) shl 8) or
                ((four[2].toLong() and 0xFF) shl 16) or ((four[3].toLong() and 0xFF) shl 24)
        }

        /** A QByteArray / QString length; null for the null marker. */
        fun size(): Long? {
            val n = u32()
            if (n == NULL_SIZE) return null
            if (n > MAX_SIZE) throw corrupt("invalid length")
            return n
        }

        /** Qt keeps lone surrogates and refuses an odd byte count (ReadCorruptData). */
        fun qstring(): String? {
            val n = size() ?: return null
            if (n % 2 != 0L) throw corrupt("odd string length")
            if (n > MAX_TEXT) throw corrupt("string too long")
            val bytes = ByteArray(n.toInt())
            readFully(bytes, bytes.size)
            val chars = CharArray(bytes.size / 2) { i ->
                ((bytes[2 * i].toInt() and 0xFF) or ((bytes[2 * i + 1].toInt() and 0xFF) shl 8)).toChar()
            }
            return String(chars)
        }

        fun copy(n: Long, out: OutputStream?) {
            var left = n
            while (left > 0) {
                val r = input.read(buffer, 0, minOf(left, buffer.size.toLong()).toInt())
                if (r < 0) throw corrupt("unexpected end of file")
                out?.write(buffer, 0, r)
                left -= r
            }
        }
    }
}
