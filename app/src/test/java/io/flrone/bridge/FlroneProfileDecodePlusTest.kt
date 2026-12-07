package io.flrone.bridge

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test

/** The url parameter of a remote-profile deep link is a URI query value, not form data. */
class FlroneProfileDecodePlusTest {

    @Test
    fun `a literal plus in the linked subscription url is preserved`() = runBlocking {
        val wrapped = "sing-box://import-remote-profile?url=https%3A%2F%2Fexample.com%2Fsub%3Ftoken%3Da+b"

        val draft = FlroneProfiles.decodeIntent(wrapped)

        assertEquals("https://example.com/sub?token=a+b", draft["url"])
    }
}