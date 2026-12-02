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
        assertEquals("Flrone-2.0-arm64-v8a.apk", UpdateManager.safeAssetName("Flrone-2.0-arm64-v8a.apk"))
        for (bad in listOf(
            "../../shared_prefs/x.xml", "..\\shared_prefs\\x.xml", "sub/x.apk",
            "C:\\temp\\x.apk", ".", "..", "", " ", "a..b.apk", "x\u0000.apk",
        )) {
            assertEquals("unsafe name accepted: $bad", null, UpdateManager.safeAssetName(bad))
            assertEquals("unsafe path accepted: $bad", null, UpdateManager.resolvedUpdateFile(dir, bad))
        }
        val safe = UpdateManager.resolvedUpdateFile(dir, "Flrone.apk")
        assertEquals(File(dir, "Flrone.apk"), safe)
        assertEquals(File(dir, "Flrone.apk.part"), UpdateManager.resolvedUpdateFile(dir, "Flrone.apk.part"))
    }
}
