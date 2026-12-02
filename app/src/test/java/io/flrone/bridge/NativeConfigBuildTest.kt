package io.flrone.bridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The native first-run builder's wire parser; no libcore, no Android prefs. */
class NativeConfigBuildTest {

    @Test
    fun `a successful configBuild reply yields the config and profile ids`() {
        val parsed = NativeConfigBuild.parseConfigBuild(
            """{"id":"native-boot","method":"configBuild","code":0,"data":{"coreConfig":"{\"inbounds\":[]}","involvedProfileIds":[7,9],"deferRuleSets":false}}""",
        )!!
        assertEquals("""{"inbounds":[]}""", parsed.first)
        assertEquals(listOf(7L, 9L), parsed.second)
    }

    @Test
    fun `an error code is rejected`() {
        assertNull(
            NativeConfigBuild.parseConfigBuild(
                """{"id":"native-boot","code":-1,"data":"no profile"}""",
            ),
        )
    }

    @Test
    fun `a missing or empty coreConfig is rejected`() {
        assertNull(NativeConfigBuild.parseConfigBuild("""{"code":0,"data":{}}"""))
        assertNull(
            NativeConfigBuild.parseConfigBuild(
                """{"code":0,"data":{"coreConfig":""}}""",
            ),
        )
        assertNull(NativeConfigBuild.parseConfigBuild("""{"code":0,"data":"not-json"}"""))
    }

    @Test
    fun `profile ids tolerate the codec's number shapes and are optional`() {
        val parsed = NativeConfigBuild.parseConfigBuild(
            """{"code":0,"data":{"coreConfig":"{}","involvedProfileIds":[1,"2",3.5,"bad"]}}""",
        )!!
        assertEquals(listOf(1L, 2L, 3L), parsed.second)
        assertTrue(
            NativeConfigBuild.parseConfigBuild(
                """{"code":0,"data":{"coreConfig":"{}"}}""",
            )!!.second.isEmpty(),
        )
    }
}
