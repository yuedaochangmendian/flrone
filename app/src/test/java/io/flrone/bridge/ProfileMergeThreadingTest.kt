package io.flrone.bridge

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * KB-02: `profiles.platform/profileMerge` crosses the synchronous Go
 * `Core.runAction` JNI and parses whole sing-box documents. The duty boundary
 * must run it off the platform thread that dispatched the channel call.
 */
class ProfileMergeThreadingTest {

    @Test
    fun `profileMerge runs its JNI transport off the calling thread`() {
        val original = FlroneProfileActions.transport
        val callerThread = arrayOfNulls<String>(1)
        val transportThread = arrayOfNulls<String>(1)
        val done = CountDownLatch(1)
        try {
            FlroneProfileActions.transport = { _: String ->
                transportThread[0] = Thread.currentThread().name
                """{"code":0,"data":{"supported":false,"reason":"merge refused"}}"""
            }
            // A main-like caller: the switch must be observable, not just an
            // implementation detail of a particular test dispatcher.
            val caller = Thread({
                callerThread[0] = Thread.currentThread().name
                val failure = runBlocking {
                    runCatching {
                        FlroneProfileDuty.invoke(
                            "profileMerge",
                            mapOf("ids" to listOf(1L, 2L), "name" to "merged"),
                        )
                    }.exceptionOrNull()
                }
                assertTrue("merge refusal was lost: $failure", failure?.message?.contains("merge refused") == true)
                done.countDown()
            }, "main-like")
            caller.start()
            assertTrue("the duty never answered", done.await(5, TimeUnit.SECONDS))

            assertNotEquals(callerThread[0], transportThread[0])
            assertTrue(
                "transport ran on an unexpected thread: ${transportThread[0]}",
                transportThread[0]?.contains("DefaultDispatcher-worker") == true ||
                    transportThread[0]?.contains("io") == true,
            )
            assertFalse("the caller thread name was not captured", callerThread[0].isNullOrBlank())
        } finally {
            FlroneProfileActions.transport = original
        }
    }
}
