package com.multipad.multipad

import org.junit.Assert.*
import org.junit.Test

class QuickFillContextAndPayloadTest {

    @Test
    fun testQuickSearchLaunchContext_roundTrip() {
        assertNull(QuickSearchLaunchContext.fromMap(null))

        val ctx = QuickSearchLaunchContext.fromMap(
            mapOf(
                "packageName" to "  com.example.bank  ",
                "domain" to "  bank.example.com ",
                "quickFillPending" to true,
                "hasPasswordField" to true,
                "hasOtpField" to false,
            ),
        )
        assertNotNull(ctx)
        assertEquals("com.example.bank", ctx!!.packageName)
        assertEquals("bank.example.com", ctx.domain)
        assertTrue(ctx.quickFillPending)
        assertTrue(ctx.hasPasswordField)
        assertFalse(ctx.hasOtpField)

        val map = ctx.toMap()
        assertEquals("com.example.bank", map["packageName"])
        assertEquals("bank.example.com", map["domain"])
        assertEquals(true, map["quickFillPending"])
        assertEquals(true, map["hasPasswordField"])
        assertEquals(false, map["hasOtpField"])

        val blankStrings = QuickSearchLaunchContext.fromMap(
            mapOf("packageName" to "   ", "domain" to ""),
        )
        assertNotNull(blankStrings)
        assertNull(blankStrings!!.packageName)
        assertNull(blankStrings.domain)
    }

    @Test
    fun testPendingQuickFillPayload_fromMapAndMatchesTarget() {
        assertNull(PendingQuickFillPayload.fromMap(null))
        assertNull(
            PendingQuickFillPayload.fromMap(
                mapOf("targetPackage" to "com.example.bank"),
            ),
        )

        val browserPayload = PendingQuickFillPayload.fromMap(
            mapOf(
                "username" to "alice",
                "password" to "s3cr3t",
                "totpSecret" to "JBSWY3DPEHPK3PXP",
                "targetPackage" to "com.android.chrome",
                "targetDomain" to "bank.com",
            ),
            nowMs = 1_000L,
        )
        assertNotNull(browserPayload)
        assertTrue(browserPayload!!.hasAnyCredential)

        // Exact & eTLD+1 domain match in same browser -> true
        assertTrue(browserPayload.matchesTarget("com.android.chrome", setOf("bank.com")))
        assertTrue(browserPayload.matchesTarget("com.android.chrome", setOf("login.bank.com")))

        // Cross-domain tab switch in same browser -> MUST reject (false)
        assertFalse(browserPayload.matchesTarget("com.android.chrome", setOf("evil.com")))
        assertFalse(browserPayload.matchesTarget("com.android.chrome", emptySet()))

        // Different browser on the same domain -> true
        assertTrue(browserPayload.matchesTarget("org.mozilla.firefox", setOf("bank.com")))

        // Non-browser app spoofing browser targetDomain -> MUST reject (false)
        assertFalse(browserPayload.matchesTarget("com.malicious.fakeapp", setOf("bank.com")))

        // Native app targetPackage cannot cross-match a browser even with same domain
        val nativeWithDomain = PendingQuickFillPayload(
            username = "alice",
            password = "pw",
            targetPackage = "com.example.bank",
            targetDomain = "bank.com",
        )
        assertFalse(nativeWithDomain.matchesTarget("com.android.chrome", setOf("bank.com")))

        // Null/blank targetPackage with non-blank targetDomain MUST enforce browser + domain check
        val domainOnlyPayload = PendingQuickFillPayload(
            username = "a",
            targetPackage = null,
            targetDomain = "bank.com",
        )
        assertFalse(domainOnlyPayload.matchesTarget("com.android.chrome", setOf("evil.com")))
        assertFalse(domainOnlyPayload.matchesTarget("com.android.chrome", emptySet()))
        assertFalse(domainOnlyPayload.matchesTarget("com.malicious.fakeapp", emptySet()))
        assertFalse(domainOnlyPayload.matchesTarget("com.malicious.fakeapp", setOf("bank.com")))
        assertTrue(domainOnlyPayload.matchesTarget("com.android.chrome", setOf("bank.com")))

        // Shared PSL isolation (github.io)
        val pagesPayload = PendingQuickFillPayload(
            username = "u1",
            targetPackage = "com.android.chrome",
            targetDomain = "user1.github.io",
        )
        assertFalse(pagesPayload.matchesTarget("com.android.chrome", setOf("user2.github.io")))
        assertTrue(pagesPayload.matchesTarget("com.android.chrome", setOf("app.user1.github.io")))

        // Native app matching by package
        val nativePayload = PendingQuickFillPayload(
            username = "alice",
            password = "pw",
            targetPackage = "com.example.bank",
        )
        assertTrue(nativePayload.matchesTarget("com.example.bank", emptySet()))
        assertFalse(nativePayload.matchesTarget("com.example.other", emptySet()))
    }

    @Test
    fun testPendingQuickFillQueue_ttlAndSingleUseConsume() {
        val queue = PendingQuickFillQueue(ttlMs = 60_000L)
        val payload = PendingQuickFillPayload(
            username = "alice",
            password = "pw",
            targetPackage = "com.example.bank",
            createdAtMs = 10_000L,
        )

        queue.enqueue(payload)
        assertNotNull(queue.peekValid(nowMs = 10_000L))
        assertNotNull(queue.peekValid(nowMs = 70_000L))

        // Expired after TTL -> returns null and clears queue
        assertNull(queue.peekValid(nowMs = 70_001L))
        assertNull(queue.consume(nowMs = 15_000L))

        // Re-enqueue and verify single-use consumption
        queue.enqueue(payload)
        val consumed = queue.consume(nowMs = 20_000L)
        assertNotNull(consumed)
        assertEquals("alice", consumed!!.username)
        assertNull(queue.peekValid(nowMs = 20_001L))
        assertNull(queue.consume(nowMs = 20_002L))

        // Enqueuing invalid/empty payload clears queue
        queue.enqueue(payload)
        queue.enqueue(PendingQuickFillPayload())
        assertNull(queue.peekValid(nowMs = 20_000L))
    }
}
