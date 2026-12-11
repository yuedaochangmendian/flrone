package io.flrone.bridge

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The three parsers added when "Lookup provider" was wired up, plus the ordering
 * that makes the setting actually do something. Pure functions: no OkHttp, no
 * Android runtime, no DataStore needed here.
 */
class FlroneEgressParseTest {

    @Test
    fun `ipApi maps its query-as fields`() {
        val info = FlroneEgress.parseIpApi(
            JSONObject(
                """
                {"status":"success","query":"203.0.113.7","countryCode":"DE",
                 "country":"Germany","regionName":"Berlin","city":"Berlin",
                 "isp":"Example ISP","org":"Example Org","as":"AS12345 Example AS"}
                """.trimIndent(),
            ),
        )

        assertEquals("203.0.113.7", info.ip)
        assertEquals("DE", info.country)
        assertEquals("Germany", info.countryName)
        assertEquals("Berlin", info.city)
        assertEquals("Example ISP", info.isp)
        assertEquals("AS12345", info.asn)
        assertFalse(info.isEmpty)
    }

    @Test
    fun `ipApi failure is an empty answer, not a half-filled one`() {
        val info = FlroneEgress.parseIpApi(
            JSONObject("""{"status":"fail","message":"rate limited"}"""),
        )

        assertTrue(info.isEmpty)
        assertNull(info.ip)
        assertNull(info.asn)
    }

    @Test
    fun `ipApiCo splits org into the AS number and the operator`() {
        val info = FlroneEgress.parseIpApiCo(
            JSONObject(
                """
                {"ip":"198.51.100.9","country":"US","country_name":"United States",
                 "region":"California","city":"Mountain View","org":"AS15169 Google LLC"}
                """.trimIndent(),
            ),
        )

        assertEquals("198.51.100.9", info.ip)
        assertEquals("US", info.country)
        assertEquals("United States", info.countryName)
        assertEquals("AS15169", info.asn)
        assertEquals("Google LLC", info.organization)
    }

    @Test
    fun `ipApiCo tolerates an org with no AS prefix`() {
        val info = FlroneEgress.parseIpApiCo(
            JSONObject("""{"ip":"198.51.100.9","org":"Some Operator"}"""),
        )

        assertEquals("Some Operator", info.organization)
        assertNull(info.asn)
    }

    @Test
    fun `freeIpApi reads its own field names and marks IPv6`() {
        val info = FlroneEgress.parseFreeIpApi(
            JSONObject(
                """
                {"ipAddress":"2001:db8::1","countryCode":"JP","countryName":"Japan",
                 "regionName":"Tokyo","cityName":"Tokyo","ipVersion":6}
                """.trimIndent(),
            ),
        )

        assertEquals("2001:db8::1", info.ip)
        assertEquals("JP", info.country)
        assertEquals("Japan", info.countryName)
        assertEquals("Tokyo", info.city)
        assertEquals("IPv6", info.type)
        assertNull(info.isp)
        assertNull(info.asn)
    }

    @Test
    fun `freeIpApi defaults to IPv4 when the version is absent`() {
        val info = FlroneEgress.parseFreeIpApi(
            JSONObject("""{"ipAddress":"203.0.113.1"}"""),
        )

        assertEquals("IPv4", info.type)
        assertFalse(info.isEmpty)
    }

    @Test
    fun `the chosen provider is moved to the front of the race`() {
        val sources = FlroneEgress.endpointsFor("ipinfo")

        assertEquals("https://ipinfo.io/json", sources.first().first)
        // one chosen + the location defaults, without a duplicate of the chosen URL
        assertEquals(4, sources.size)
        assertEquals(1, sources.count { it.first == "https://ipinfo.io/json" })
        assertTrue(sources.drop(1).any { it.first == "https://free.freeipapi.com/api/v1/json" })
    }

    @Test
    fun `a provider that is not in the default list is prepended`() {
        val sources = FlroneEgress.endpointsFor("ipwho")

        assertEquals("https://ipwho.is/", sources.first().first)
        assertEquals(4, sources.size)
    }

    @Test
    fun `unknown providers keep the default order`() {
        val sources = FlroneEgress.endpointsFor("ip2location")

        assertTrue(sources.first().first.startsWith("http://ip-api.com/json"))
        assertEquals(3, sources.size)
    }

    @Test
    fun `organization-heavy parsers are not automatic location fallbacks`() {
        val urls = FlroneEgress.endpointsFor("auto").map { it.first }

        assertFalse(urls.any { it.contains("ipwho.is") })
        assertFalse(urls.any { it.contains("geojs.io") })
        assertTrue("ip.sb is a location fallback, not an organization-heavy provider",
            urls.any { it.contains("api.ip.sb") })
        assertFalse(urls.any { it.contains("ipinfo.io") })
    }

    @Test
    fun `ip-api is the only plaintext source`() {
        val sources = FlroneEgress.endpointsFor("ip-api")

        assertTrue(sources.first().first.startsWith("http://ip-api.com/json"))
        assertTrue(
            "the IP card only needs these fields; keep the response small",
            sources.first().first.contains("fields=status,country,countryCode,regionName,city,isp,org,as,query"),
        )
        assertTrue(
            "the UI labels this provider as cleartext; keep the assertion if it is ever upgraded to HTTPS",
            sources.first().first.startsWith("http://"),
        )
        assertEquals(3, sources.size)
    }

    @Test
    fun `domestic answers on a Taiwan, Hong Kong or Macau address change region`() {
        assertEquals(
            "TW",
            FlroneEgress.normalizeCountryCode(null, "中国", "台湾"),
        )
        assertEquals(
            "HK",
            FlroneEgress.normalizeCountryCode("CN", "中国", "香港"),
        )
        assertEquals(
            "MO",
            FlroneEgress.normalizeCountryCode("CN", "中国", "澳門"),
        )
        assertEquals(
            "TW",
            FlroneEgress.normalizeCountryCode(null, "Taiwan", null),
        )
        assertEquals(
            "CN",
            FlroneEgress.normalizeCountryCode("CN", "中国", "广东"),
        )
    }

    @Test
    fun `the Taiwan country name is normalized with its code`() {
        assertEquals(
            "台湾 (中国)",
            FlroneEgress.normalizeCountry("中国", "TW", "台湾"),
        )
        assertEquals(
            "台湾 (中国)",
            FlroneEgress.normalizeCountry("Taiwan", "TW", null),
        )
        assertEquals(
            "中国",
            FlroneEgress.normalizeCountry("中国", "CN", "广东"),
        )
    }

    @Test
    fun `location overrides the ASN holder country and keeps identity fields`() {
        val identity = FlroneEgress.Info(
            ip = "104.28.0.1",
            country = "US",
            countryName = "United States",
            region = "California",
            city = "San Francisco",
            isp = "Cloudflare, Inc.",
            organization = "Cloudflare, Inc.",
            asn = "AS13335",
            source = "https://ipwho.is/",
        )
        val location = FlroneEgress.Info(
            ip = "104.28.0.1",
            country = "CA",
            countryName = "Canada",
            region = "Ontario",
            city = "Toronto",
            source = "https://free.freeipapi.com/api/v1/json",
        )

        val merged = identity.withLocationFrom(location)

        assertEquals("CA", merged.country)
        assertEquals("Canada", merged.countryName)
        assertEquals("Ontario", merged.region)
        assertEquals("Toronto", merged.city)
        // The identity source still names the operator; only the location moved.
        assertEquals("Cloudflare, Inc.", merged.isp)
        assertEquals("Cloudflare, Inc.", merged.organization)
        assertEquals("AS13335", merged.asn)
        assertEquals("https://ipwho.is/", merged.source)
    }

    @Test
    fun `a country move drops the old city instead of pairing it with the new flag`() {
        val identity = FlroneEgress.Info(
            ip = "203.0.113.9",
            country = "US",
            countryName = "United States",
            region = "California",
            city = "San Francisco",
        )
        val location = FlroneEgress.Info(ip = "203.0.113.9", country = "JP")

        val merged = identity.withLocationFrom(location)

        assertEquals("JP", merged.country)
        assertNull(merged.countryName)
        assertNull(merged.region)
        assertNull(merged.city)
    }

    @Test
    fun `a same-country location keeps identity fields the location source omitted`() {
        val identity = FlroneEgress.Info(
            ip = "198.51.100.7",
            country = "US",
            countryName = "United States",
            region = "Colorado",
            city = "Denver",
            type = "IPv4",
        )
        val location = FlroneEgress.Info(country = "us")

        val merged = identity.withLocationFrom(location)

        assertEquals("United States", merged.countryName)
        assertEquals("Colorado", merged.region)
        assertEquals("Denver", merged.city)
        assertEquals("IPv4", merged.type)
    }

    @Test
    fun `a same-country location only fills location fields the identity omitted`() {
        val identity = FlroneEgress.Info(
            ip = "198.51.100.8",
            country = "US",
            countryName = "United States",
        )
        val location = FlroneEgress.Info(
            country = "US",
            countryName = "United States",
            region = "New York",
            city = "New York",
        )

        val merged = identity.withLocationFrom(location)

        assertEquals("New York", merged.region)
        assertEquals("New York", merged.city)
    }

    @Test
    fun `a missing location leaves the identity answer untouched`() {
        val identity = FlroneEgress.Info(
            ip = "198.51.100.9",
            country = "DE",
            countryName = "Germany",
            city = "Berlin",
        )

        assertEquals(identity, identity.withLocationFrom(null))
        assertEquals(identity, identity.withLocationFrom(FlroneEgress.Info()))
    }

    @Test
    fun `a same-country edge location replaces the identity city`() {
        val identity = FlroneEgress.Info(
            ip = "198.51.100.10",
            country = "US",
            region = "California",
            city = "San Francisco",
        )
        val location = FlroneEgress.Info(
            country = "US",
            region = "New York",
            city = "New York",
        )

        val merged = identity.withLocationFrom(location)

        assertEquals("New York", merged.region)
        assertEquals("New York", merged.city)
    }

    @Test
    fun `a location-only answer fills the address type`() {
        val identity = FlroneEgress.Info(ip = "2001:db8::1", country = "DE")
        val location = FlroneEgress.Info(
            ip = "2001:db8::1",
            country = "DE",
            type = "IPv6",
        )

        assertEquals("IPv6", identity.withLocationFrom(location).type)
    }
}
