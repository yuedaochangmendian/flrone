// The cross-language label fixture, shared verbatim with
// flutter/test/profile_display_labels_test.dart.
//
// StoredProfile is the one authority for a stored row's rendered type label and
// address. The node editor's FlroneProfileActions.displayType used to be a
// second table; it now delegates here, so only the Dart document mirror keeps
// its own copy. The fixture pins both sides row by row: `kotlinLabel` is what
// StoredProfile renders, `dartLabel` is what the Dart mirror renders (the same
// string except on the rows that record a deliberate divergence). Changing a
// label on either side without updating the fixture fails one of the two suites.

package io.flrone.bridge

import io.nekohasekai.sagernet.database.StoredProfile
import java.io.File
import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ProfileDisplayLabelsFixtureTest {

    private data class Row(val type: String, val json: String, val label: String, val address: String)

    @Test
    fun `the fixture covers every known stored type plus the fallbacks`() {
        val rows = rows()
        val canonical = rows.map { StoredProfile.canonicalType(it.type) }.toSet()
        for (type in listOf(
            "socks", "http", "shadowsocks", "chain", "autoselector", "vmess", "trojan", "vless",
            "hysteria", "tuic", "juicity", "trusttunnel", "anytls", "mieru", "snell", "shadowtls",
            "wireguard", "masque", "openvpn", "openconnect", "ssh", "custom", "naive", "direct",
        )) {
            assertTrue("the fixture must cover $type", type in canonical)
        }
        // Both factory aliases, an unknown type and a document the reader cannot parse.
        assertTrue(rows.any { it.type == "hysteria2" })
        assertTrue(rows.any { it.type == "openvpn-client" })
        assertTrue(rows.any { !StoredProfile.isKnownType(it.type) })
        assertTrue(rows.any { StoredProfile.isKnownType(it.type) && StoredProfile.label(it.type, it.json).isEmpty() })
    }

    @Test
    fun `every fixture row renders its pinned label and address`() {
        for (row in rows()) {
            assertEquals("${row.type} label", row.label, StoredProfile.displayType(row.type, row.json))
            assertEquals("${row.type} address", row.address, StoredProfile.displayAddress(row.type, row.json))
        }
    }

    @Test
    fun `the node editor's type table is the stored label table`() {
        for (row in rows()) {
            // The type-only editor call answers the blank-document label; its call sites wrap it
            // in `ifBlank { type }` (or displayTypeOrStored), so `custom`/unknown end at the raw
            // stored type exactly as ProxyEntity.displayType does for an empty document.
            assertEquals(row.type, StoredProfile.label(row.type, ""), FlroneProfileActions.displayType(row.type))
            assertEquals(
                row.type,
                StoredProfile.displayType(row.type, ""),
                FlroneProfileActions.displayTypeOrStored(row.type),
            )
        }
    }

    private fun rows(): List<Row> {
        val array = JSONArray(fixtureText())
        return (0 until array.length()).map { index ->
            val row = array.getJSONObject(index)
            Row(
                type = row.getString("type"),
                json = row.getString("outboundJson"),
                label = row.getString("kotlinLabel"),
                address = row.getString("address"),
            )
        }
    }

    /** The fixture, from the test classpath or (unit tests) the app module directory. */
    private fun fixtureText(): String {
        javaClass.getResourceAsStream("/profile-display-labels.json")?.use { stream ->
            return stream.bufferedReader().readText()
        }
        for (path in listOf(
            "src/test/resources/profile-display-labels.json",
            "app/src/test/resources/profile-display-labels.json",
        )) {
            val file = File(path)
            if (file.isFile) return file.readText()
        }
        error("profile-display-labels.json is not on the test classpath or under src/test/resources")
    }
}
