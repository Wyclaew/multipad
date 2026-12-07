package com.multipad.multipad

import org.junit.Assert.*
import org.junit.Test

class TotpGeneratorTest {

    // RFC 6238 Test Secrets (ASCII)
    // 20-byte SHA-1: "12345678901234567890" -> GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ
    private val rfcSha1Base32 = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"

    // 32-byte SHA-256: "12345678901234567890123456789012"
    private val rfcSha256Base32 = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA"

    // 64-byte SHA-512: "1234567890123456789012345678901234567890123456789012345678901234"
    private val rfcSha512Base32 =
        "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNA"

    @Test
    fun testRfc6238Vectors_sha1() {
        assertEquals(
            "94287082",
            TotpGenerator.generateCodeWithAlgorithm(rfcSha1Base32, period = 30, digits = 8, algorithm = "HmacSHA1", nowMs = 59_000L),
        )
        assertEquals(
            "287082",
            TotpGenerator.generateCodeWithAlgorithm(rfcSha1Base32, period = 30, digits = 6, algorithm = "HmacSHA1", nowMs = 59_000L),
        )
        assertEquals(
            "07081804",
            TotpGenerator.generateCodeWithAlgorithm(rfcSha1Base32, period = 30, digits = 8, algorithm = "HmacSHA1", nowMs = 1_111_111_109_000L),
        )
        assertEquals(
            "89005924",
            TotpGenerator.generateCodeWithAlgorithm(rfcSha1Base32, period = 30, digits = 8, algorithm = "HmacSHA1", nowMs = 1_234_567_890_000L),
        )
    }

    @Test
    fun testRfc6238Vectors_sha256AndSha512() {
        val uri256 = "otpauth://totp/BankCorp:user@bank.com?secret=$rfcSha256Base32&algorithm=SHA256&digits=8&period=30"
        assertEquals("46119246", TotpGenerator.generateCode(uri256, nowMs = 59_000L))
        assertEquals("68084774", TotpGenerator.generateCode(uri256, nowMs = 1_111_111_109_000L))

        val uri512 = "otpauth://totp/BankCorp:user@bank.com?secret=$rfcSha512Base32&algorithm=SHA512&digits=8&period=30"
        assertEquals("90693936", TotpGenerator.generateCode(uri512, nowMs = 59_000L))
        assertEquals("25091201", TotpGenerator.generateCode(uri512, nowMs = 1_111_111_109_000L))
    }

    @Test
    fun testCustomPeriodAndDigits4To10() {
        val uriPeriod15 = "otpauth://totp/App:user?secret=$rfcSha1Base32&period=15&digits=6"
        // At t=59s with period=15, counter=3 (same as t=90..119s with period=30 -> counter=3 -> t=90s)
        val expectedAtCounter3 = TotpGenerator.generateCode(rfcSha1Base32, nowMs = 90_000L)
        assertEquals(expectedAtCounter3, TotpGenerator.generateCode(uriPeriod15, nowMs = 59_000L))

        val uriPeriod60 = "otpauth://totp/App:user?secret=$rfcSha1Base32&period=60&digits=6"
        // At t=59s with period=60, counter=0 (same as t=0s with period=30)
        val expectedAtCounter0 = TotpGenerator.generateCode(rfcSha1Base32, nowMs = 0L)
        assertEquals(expectedAtCounter0, TotpGenerator.generateCode(uriPeriod60, nowMs = 59_000L))

        for (digits in listOf(4, 6, 8, 10)) {
            val code = TotpGenerator.generateCodeWithAlgorithm(
                secret = rfcSha1Base32,
                period = 30,
                digits = digits,
                algorithm = "HmacSHA1",
                nowMs = 59_000L,
            )
            assertNotNull(code)
            assertEquals(digits, code!!.length)
            assertTrue(code.all { it.isDigit() })
        }
    }

    @Test
    fun testParseOtpAuthUri_handlesUnencodedSpacesInLabelAndIssuer() {
        val uriWithSpaces =
            "otpauth://totp/My App:john doe@example.com?secret=jbswy3dp ehpk3pxp=&issuer=My App&algorithm=HmacSHA256&digits=8&period=60"
        val parsed = TotpGenerator.parseOtpAuthUri(uriWithSpaces)
        assertNotNull(parsed)
        assertEquals("JBSWY3DPEHPK3PXP", parsed!!.secret)
        assertEquals("HmacSHA256", parsed.algorithm)
        assertEquals(8, parsed.digits)
        assertEquals(60, parsed.period)

        val generated = TotpGenerator.generateCode(uriWithSpaces, nowMs = 59_000L)
        assertNotNull(generated)
        assertEquals(8, generated!!.length)
    }

    @Test
    fun testInvalidBase32AndInvalidUrisRejected() {
        assertNull(TotpGenerator.generateCode(""))
        assertNull(TotpGenerator.generateCode("   "))
        assertNull(TotpGenerator.generateCode("1890INVALID!"))
        assertNull(TotpGenerator.generateCode("===="))
        assertNull(TotpGenerator.parseOtpAuthUri("https://example.com/totp?secret=$rfcSha1Base32"))
        assertNull(TotpGenerator.parseOtpAuthUri("otpauth://hotp/App:user?secret=$rfcSha1Base32&counter=1"))
        assertNull(TotpGenerator.parseOtpAuthUri("otpauth://totp/App:user?secret=NOT_BASE32_189"))
        assertNull(TotpGenerator.generateCodeWithAlgorithm(rfcSha1Base32, period = 0, digits = 6))
        assertNull(TotpGenerator.generateCodeWithAlgorithm(rfcSha1Base32, period = 30, digits = 3))
        assertNull(TotpGenerator.generateCodeWithAlgorithm(rfcSha1Base32, period = 30, digits = 11))
    }
}
