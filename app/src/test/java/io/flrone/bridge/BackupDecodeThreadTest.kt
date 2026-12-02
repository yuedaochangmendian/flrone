package io.flrone.bridge

import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * KB-06: `backup.open` decodes up to 64 MiB of backup bytes. The SAF picker
 * stays on the platform thread, but the magic check and the JSON fallback's
 * bytes→String conversion must run on IO.
 */
class BackupDecodeThreadTest {

    @After
    fun tearDown() {
        FlroneBackup.decodeThreadObserver = null
    }

    @Test
    fun `openAny decodes picked bytes off the calling thread`() = runBlocking {
        val caller = Thread.currentThread().name
        var decodeThread: String? = null
        FlroneBackup.decodeThreadObserver = { decodeThread = it }

        // Neither shape matches, so no temp file is staged; only the decode
        // thread matters here.
        assertNull(FlroneBackup.openAny("not a backup".toByteArray()))

        assertFalse("the decode observer was never called", decodeThread.isNullOrBlank())
        assertNotEquals(caller, decodeThread)
        assertTrue(
            "decode ran on an unexpected thread: $decodeThread",
            decodeThread?.contains("DefaultDispatcher-worker") == true,
        )
    }
}
