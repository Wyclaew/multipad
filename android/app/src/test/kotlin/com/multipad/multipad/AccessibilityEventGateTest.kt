package com.multipad.multipad

import org.junit.Assert.*
import org.junit.Test

class AccessibilityEventGateTest {

    companion object {
        // Mirrors AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED | TYPE_WINDOW_CONTENT_CHANGED
        private const val ACTIVE_MASK = 0x20 or 0x800
    }

    @Test
    fun idleQueueProducesZeroEventTypesAndAvoidsRedundantWrites() {
        val queue = PendingQuickFillQueue(ttlMs = 60_000L)
        val gate = AccessibilityEventGate(queue, activeEventMask = ACTIVE_MASK)
        val writes = mutableListOf<Int>()

        assertEquals(0, gate.computeDesiredEventTypes(nowMs = 1_000L))
        assertEquals(0, gate.sync(nowMs = 1_000L) { writes.add(it) })
        assertTrue("No redundant serviceInfo write when already idle", writes.isEmpty())
    }

    @Test
    fun activePayloadEnablesEventsAndConsumeReturnsToZero() {
        val queue = PendingQuickFillQueue(ttlMs = 60_000L)
        val gate = AccessibilityEventGate(queue, activeEventMask = ACTIVE_MASK)
        val writes = mutableListOf<Int>()

        val payload = PendingQuickFillPayload(
            username = "alice",
            password = "secret",
            targetPackage = "com.example.app",
            createdAtMs = 10_000L,
        )
        queue.enqueue(payload)

        // Enable active window
        assertEquals(ACTIVE_MASK, gate.sync(nowMs = 10_050L) { writes.add(it) })
        assertEquals(listOf(ACTIVE_MASK), writes)
        assertEquals(ACTIVE_MASK, gate.getCurrentEventTypes())

        // Repeated sync while still active does not re-write serviceInfo
        assertEquals(ACTIVE_MASK, gate.sync(nowMs = 10_200L) { writes.add(it) })
        assertEquals(1, writes.size)

        // Consuming single-use payload transitions back to 0 immediately
        assertNotNull(queue.consume(nowMs = 10_300L))
        assertEquals(0, gate.sync(nowMs = 10_300L) { writes.add(it) })
        assertEquals(listOf(ACTIVE_MASK, 0), writes)
        assertEquals(0, gate.getCurrentEventTypes())
    }

    @Test
    fun expiredOrClearedPayloadTransitionsBackToZero() {
        val queue = PendingQuickFillQueue(ttlMs = 5_000L)
        val gate = AccessibilityEventGate(queue, activeEventMask = ACTIVE_MASK)
        val writes = mutableListOf<Int>()

        queue.enqueue(
            PendingQuickFillPayload(
                username = "bob",
                createdAtMs = 1_000L,
            ),
        )
        assertEquals(ACTIVE_MASK, gate.sync(nowMs = 2_000L) { writes.add(it) })

        // Expired after TTL -> automatically returns to 0
        assertEquals(0, gate.sync(nowMs = 6_001L) { writes.add(it) })
        assertEquals(listOf(ACTIVE_MASK, 0), writes)

        // Re-enqueue and explicitly cancel via null
        queue.enqueue(
            PendingQuickFillPayload(
                otpCode = "123456",
                createdAtMs = 7_000L,
            ),
        )
        assertEquals(ACTIVE_MASK, gate.sync(nowMs = 7_100L) { writes.add(it) })
        queue.enqueue(null)
        assertEquals(0, gate.sync(nowMs = 7_200L) { writes.add(it) })
        assertEquals(listOf(ACTIVE_MASK, 0, ACTIVE_MASK, 0), writes)
    }

    @Test
    fun emptyCredentialPayloadNeverEnablesEventsAndForceIdleIsIdempotent() {
        val queue = PendingQuickFillQueue(ttlMs = 60_000L)
        val gate = AccessibilityEventGate(queue, activeEventMask = ACTIVE_MASK)
        val writes = mutableListOf<Int>()

        queue.enqueue(PendingQuickFillPayload(targetPackage = "com.example.app"))
        assertEquals(0, gate.sync(nowMs = 1_000L) { writes.add(it) })
        assertTrue(writes.isEmpty())

        queue.enqueue(PendingQuickFillPayload(password = "pw", createdAtMs = 1_000L))
        gate.sync(nowMs = 1_000L) { writes.add(it) }
        gate.forceIdle { writes.add(it) }
        gate.forceIdle { writes.add(it) } // Idempotent second call
        assertEquals(listOf(ACTIVE_MASK, 0), writes)
    }
}
