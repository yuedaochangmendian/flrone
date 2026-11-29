// The native heap purge's JVM fallback: on a bare JVM the core library is
// never loaded, so the JNI symbol behind CoreHost.purgeNativeMemory is absent.
// The contract is that this answers false instead of throwing — the Go
// forceGc action treats the purge as best effort, and so must every caller.
package io.flrone.core

import org.junit.Assert.assertFalse
import org.junit.Test

class CoreHostPurgeFallbackTest {

    @Test
    fun `purgeNativeMemory no-ops on a JVM without the core library`() {
        assertFalse(CoreHost.purgeNativeMemory())
    }
}
