package com.multipad.multipad

import org.junit.Assert.*
import org.junit.Test

class AutofillSecurityHardeningTest {

    @Test
    fun lockPolicyDeniesCredentialsWhenVaultLockedAndAllowsWhenUnlocked() {
        assertFalse(AutofillLockPolicy.canServeCredentials(isVaultUnlocked = false))
        assertTrue(AutofillLockPolicy.canServeCredentials(isVaultUnlocked = true))
    }

    @Test
    fun autofillAadDomainsAreDistinctAndVersioned() {
        assertNotEquals(AutofillAadSpec.INDEX_V2, AutofillAadSpec.PENDING_V2)
        assertTrue(AutofillAadSpec.INDEX_V2.contains(":v2"))
        assertTrue(AutofillAadSpec.PENDING_V2.contains(":v2"))
    }

    @Test
    fun setVaultUnlockedFalseTogglesLockedStateCleanly() {
        AutofillCryptoStore.setVaultUnlocked(true)
        assertTrue(AutofillCryptoStore.isVaultUnlocked())

        AutofillCryptoStore.setVaultUnlocked(false)
        assertFalse(AutofillCryptoStore.isVaultUnlocked())
    }

    @Test
    fun s1_internalIntentAuthenticatorRejectsForgedExpiredAndReplayedNonces() {
        InternalIntentAuthenticator.clearAll()

        // Missing / forged tokens must be rejected
        assertFalse(InternalIntentAuthenticator.consumeAndVerify(null))
        assertFalse(InternalIntentAuthenticator.consumeAndVerify(""))
        assertFalse(InternalIntentAuthenticator.consumeAndVerify("0".repeat(64)))

        // Valid nonce works ONCE and replay is rejected
        val nonce = InternalIntentAuthenticator.issueNonce(nowMs = 1_000L)
        assertEquals(64, nonce.length)
        assertTrue(InternalIntentAuthenticator.consumeAndVerify(nonce, nowMs = 2_000L))
        assertFalse(InternalIntentAuthenticator.consumeAndVerify(nonce, nowMs = 2_001L))

        // Expired nonce must be rejected
        val expiredNonce = InternalIntentAuthenticator.issueNonce(nowMs = 1_000L)
        assertFalse(
            InternalIntentAuthenticator.consumeAndVerify(
                expiredNonce,
                nowMs = 1_000L + InternalIntentAuthenticator.DEFAULT_TTL_MS + 1L,
            ),
        )
    }

    @Test
    fun s3_webDomainPolicyAndBrowserSignatureVerifierEnforceCertificatePinning() {
        assertFalse(WebDomainPolicy.shouldTrustWebDomain(isVerifiedBrowser = false))
        assertTrue(WebDomainPolicy.shouldTrustWebDomain(isVerifiedBrowser = true))

        val chromeCert = "F0:FD:6C:5B:41:0F:25:CB:25:C3:B5:33:46:C8:97:2F:AE:30:F8:EE:74:11:DF:91:04:80:AD:6B:2D:60:DB:83"
        val evilCert = "AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99"

        // Official Chrome cert passes
        assertTrue(BrowserSignatureVerifier.isVerifiedBrowser("com.android.chrome", setOf(chromeCert)))
        // Spoofed sideloaded APK impersonating com.android.chrome with wrong cert fails
        assertFalse(BrowserSignatureVerifier.isVerifiedBrowser("com.android.chrome", setOf(evilCert)))
        // Empty certs or unverified package fail closed
        assertFalse(BrowserSignatureVerifier.isVerifiedBrowser("com.android.chrome", emptySet()))
        assertFalse(BrowserSignatureVerifier.isVerifiedBrowser("com.evil.browser", setOf(chromeCert)))
    }

    @Test
    fun s3_entryMatcherRejectsLoosePackageTokenTitleSpoofingAndSupportsAndroidAppUri() {
        val entries = listOf(
            AutofillCredentialEntry("1", "My Bank Main", "https://bank.com", "alice@bank.com", "secret1", ""),
            AutofillCredentialEntry("2", "GitHub Work", "https://github.com", "dev", "secret2", ""),
            AutofillCredentialEntry("3", "Custom Native App", "androidapp://com.corp.internal", "corpuser", "secret3", ""),
        )

        // Malicious app using "bank" or "github" in package name must NOT match via title/host tokens
        assertTrue(
            EntryMatcher.matchAndRankEntries(
                entries = entries,
                detectedDomains = emptySet(),
                packageName = "com.evil.bank",
            ).isEmpty(),
        )
        assertTrue(
            EntryMatcher.matchAndRankEntries(
                entries = entries,
                detectedDomains = emptySet(),
                packageName = "com.attacker.github.fake",
            ).isEmpty(),
        )

        // Explicit androidapp://<package> URI matches strictly
        val explicitMatch = EntryMatcher.matchAndRankEntries(
            entries = entries,
            detectedDomains = emptySet(),
            packageName = "com.corp.internal",
        )
        assertEquals(listOf("3"), explicitMatch.map { it.id })

        // Different package must NOT match androidapp://com.corp.internal
        assertTrue(
            EntryMatcher.matchAndRankEntries(
                entries = entries,
                detectedDomains = emptySet(),
                packageName = "com.corp.internal.evil",
            ).isEmpty(),
        )
    }
}
