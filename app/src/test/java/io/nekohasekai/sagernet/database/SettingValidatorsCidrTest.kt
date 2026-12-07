package io.nekohasekai.sagernet.database

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Desktop CIDR validators must agree with netip.ParsePrefix on prefix spelling. */
class SettingValidatorsCidrTest {
    @Test
    fun aPrefixIsPlainDecimalWithoutASignOrLeadingZero() {
        assertTrue(SettingValidators.isCidr("10.0.0.1/8", false))
        assertTrue(SettingValidators.isCidr("2001:db8::/32", true))
        assertFalse(SettingValidators.isCidr("10.0.0.1/+8", false))
        assertFalse(SettingValidators.isCidr("10.0.0.1/08", false))
        assertFalse(SettingValidators.isCidr("2001:db8::/+032", true))
        assertFalse(SettingValidators.isCidr("2001:db8::/032", true))
    }
}