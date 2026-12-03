package io.nekohasekai.sagernet.update

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException

/** The path gate the Flutter install call must pass before [UpdateVerifier] sees the file. */
class UpdateManagerInstallPathTest {

    @get:Rule
    val temp = TemporaryFolder()

    private lateinit var dir: File

    @Before
    fun makeDir() {
        dir = temp.newFolder("update")
    }

    @Test
    fun aFileInsideTheDirectoryIsAccepted() {
        val file = File(dir, "Flrone-2.0-arm64-v8a.apk").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        assertEquals(file, UpdateManager.downloadedFile(dir, file.path))
    }

    @Test
    fun aTraversalOutsideTheDirectoryIsRejected() {
        val outside = temp.newFile("evil.apk").apply { writeBytes(byteArrayOf(1)) }
        assertThrows(SecurityException::class.java) {
            UpdateManager.downloadedFile(dir, outside.path)
        }
        assertThrows(SecurityException::class.java) {
            UpdateManager.downloadedFile(dir, File(dir, "..${File.separator}evil.apk").path)
        }
    }

    @Test
    fun aMissingOrEmptyFileIsRejected() {
        assertThrows(IOException::class.java) {
            UpdateManager.downloadedFile(dir, File(dir, "absent.apk").path)
        }
        val empty = File(dir, "empty.apk").apply { writeBytes(ByteArray(0)) }
        assertThrows(IOException::class.java) {
            UpdateManager.downloadedFile(dir, empty.path)
        }
    }

    @Test
    fun aBlankPathIsRejected() {
        assertThrows(IOException::class.java) {
            UpdateManager.downloadedFile(dir, "")
        }
    }

    @Test
    fun remoteAssetNamesAreSingleFileNamesInsideTheUpdateDir() {
        for (good in listOf(
            "Flrone-2.0-arm64-v8a.apk",
            "Flrone.apk.part",
            "a b.apk",
        )) {
            assertEquals(good, UpdateManager.safeAssetName(good))
            assertEquals(File(dir, good), UpdateManager.resolvedUpdateFile(dir, good))
        }
        for (bad in listOf(
            "../../shared_prefs/x.xml", "..\\shared_prefs\\x.xml", "sub/x.apk",
            "C:\\temp\\x.apk", ".", "..", "", " ", "a..b.apk", "x\u0000.apk",
        )) {
            assertEquals("unsafe name accepted: $bad", null, UpdateManager.safeAssetName(bad))
            assertEquals("unsafe path accepted: $bad", null, UpdateManager.resolvedUpdateFile(dir, bad))
        }
    }

    @Test
    fun assetNameRejectionMatchesDartSafeNameItemByItem() {
        // SEC-2: `flutter/lib/services/update_download.dart` `_safeName` now refuses
        // exactly this set, so both halves name the same file on disk.
        val refusedByBoth = listOf(
            "sub/x.apk", // '/'
            "sub\\x.apk", // '\'
            "a..b.apk", // embedded ".."
            "Flrone..apk", // embedded ".."
            " a.apk", // leading whitespace (trim would change it)
            "a.apk ", // trailing whitespace
            "\ta.apk", // tab is whitespace
            "", // trim leaves nothing
            "   ", // trim leaves nothing
            ".", // stays ".", not a file name to write
            "..", // trim leaves nothing
            "x\u0000.apk", // NUL: Dart's File would throw on it
        )
        for (name in refusedByBoth) {
            assertEquals("accepted a name the Dart half refuses: $name", null, UpdateManager.safeAssetName(name))
            assertEquals("accepted a path the Dart half refuses: $name", null, UpdateManager.resolvedUpdateFile(dir, name))
        }
        for (name in listOf("Flrone-2.0-arm64-v8a.apk", "a b.apk", "x.apk.", ".hidden.apk")) {
            assertEquals(name, UpdateManager.safeAssetName(name))
        }
    }
}
