package io.nekohasekai.sagernet.database

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * The outbound-mode key moved from the B-box-era `bbox_outbound_mode` to
 * `flrone_outbound_mode`. Existing settings documents must keep their chosen
 * mode, and the old key must disappear in the same write.
 */
class SettingsJsonStoreMigrationTest {

    @get:Rule
    val temp = TemporaryFolder()

    @Before
    fun mount() {
        SettingsJsonStore.directory = temp.newFolder("documents")
        SettingsJsonStore.reset()
        SettingsJsonStore.resetMarkers()
    }

    @After
    fun unmount() {
        SettingsJsonStore.directory = null
    }

    @Test
    fun legacyOutboundModeMovesToTheNewKey() {
        SettingsJsonStore.put("bbox_outbound_mode", "global")

        assertEquals("global", SettingsJsonStore.get(SettingsJsonStore.OUTBOUND_MODE_KEY))
        assertNull(SettingsJsonStore.get("bbox_outbound_mode"))
    }

    @Test
    fun anAlreadyMigratedValueWinsOverTheLegacyKey() {
        SettingsJsonStore.put("bbox_outbound_mode", "global")
        SettingsJsonStore.put(SettingsJsonStore.OUTBOUND_MODE_KEY, "direct")

        assertEquals("direct", SettingsJsonStore.get(SettingsJsonStore.OUTBOUND_MODE_KEY))
        assertNull(SettingsJsonStore.get("bbox_outbound_mode"))
    }
}
