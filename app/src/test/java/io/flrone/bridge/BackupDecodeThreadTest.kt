package io.flrone.bridge

import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * KB-06: `backup.open` decodes up to 64 MiB of backup data. The SAF picker
 * stays on the platform thread, but the container's streaming magic/decode
 * and the JSON fallback must run on IO.
 */
class BackupDecodeThreadTest {

    @After
    fun tearDown() {
        FlroneBackup.decodeThreadObserver = null
    }

    @Test
    fun `stageFile decodes a picked file off the calling thread`() = runBlocking {
        val caller = Thread.currentThread().name
        var decodeThread: String? = null
        FlroneBackup.decodeThreadObserver = { decodeThread = it }

        // Neither shape matches, so no container is staged; only the decode
        // thread matters here.
        val file = File.createTempFile("flrone-decode-test-", ".thrbackup")
        try {
            file.writeBytes("not a backup".toByteArray())
            assertNull(FlroneBackup.stageFile(file))
        } finally {
            file.delete()
        }

        assertFalse("the decode observer was never called", decodeThread.isNullOrBlank())
        assertNotEquals(caller, decodeThread)
        assertTrue(
            "decode ran on an unexpected thread: $decodeThread",
            decodeThread?.contains("DefaultDispatcher-worker") == true,
        )
    }
}
