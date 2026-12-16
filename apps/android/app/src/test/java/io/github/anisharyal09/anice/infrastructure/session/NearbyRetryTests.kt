// SPDX-License-Identifier: GPL-3.0-or-later
// Tests backoff/exclusion bounds and role-specific renewal margins/coalescing.
package io.github.anisharyal09.anice.infrastructure.session

import io.github.anisharyal09.anice.infrastructure.connections.NearbyRetry
import org.junit.Assert.*
import org.junit.Test

class NearbyRetryTests {
  @Test fun repeatedShortReadinessIntervalsKeepIncreasingRetryDelay() {
    val policy = NearbyRetry()
    val expected = listOf(2000L, 5000L, 15000L, 30000L, 60000L, 90000L, 90000L)
    assertEquals(7, expected.size)
    expected.forEachIndexed { index, delay ->
      val started = index * 2000L
      policy.observeReadiness(true, started)
      policy.observeReadiness(false, started + 1000)
      assertEquals(delay, policy.next(0.0))
    }
  }

  @Test fun workReadinessPreservesFailureHistoryUntilFifteenContinuousSeconds() {
    for (duration in listOf(1000L, 14000L, 14999L, 15000L)) {
      val policy = NearbyRetry()
      repeat(2) { policy.next(0.0) }
      policy.reject("rejected-locator", 0)
      policy.observeReadiness(true, 100)
      policy.observeReadiness(true, 100 + duration / 2)
      policy.observeReadiness(false, 100 + duration)
      assertEquals("Incorrect reset after $duration ms", if (duration >= 15000) 2000L else 15000L, policy.next(0.0))
      assertEquals(if (duration >= 15000) emptySet<String>() else setOf("rejected-locator"), policy.exclusions(15100))
    }
  }

  @Test fun interruptedWorkReadinessAndOwnerCancellationCannotCompleteAnOldDeadline() {
    val policy = NearbyRetry()
    repeat(2) { policy.next(0.0) }
    policy.observeReadiness(true, 0)
    policy.observeReadiness(false, 14000)
    policy.observeReadiness(true, 14001)
    policy.observeReadiness(false, 15000)
    assertEquals("Separate readiness intervals were combined", 15000L, policy.next(0.0))
    policy.observeReadiness(true, 20000)
    policy.retired()
    policy.observeReadiness(false, 50000)
    assertEquals("Cancelled ownership reset the failure history", 30000L, policy.next(0.0))
    policy.observeReadiness(true, 60000)
    policy.observeReadiness(false, 75000)
    assertEquals(2000L, policy.next(0.0))
  }

  @Test fun retiringAnOwnerPreservesRediscoveryAndCandidateExclusions() {
    val policy = NearbyRetry()
    repeat(2) { policy.next(0.0) }
    policy.reject("stale", 100)
    policy.secured(200)
    policy.retired()
    policy.tick(20_000)
    assertTrue(policy.claimRediscovery())
    assertEquals(15_000L, policy.next(0.0))
    assertEquals(40_100L, policy.exclusionDelay("stale", 20_000))
    policy.secured(30_000)
    policy.tick(45_000)
    assertFalse(policy.claimRediscovery())
    assertEquals(2_000L, policy.next(0.0))
  }

  @Test fun rediscoveryIsBoundedPerAttemptAndExclusionsUseOneDeadline() {
    val policy = NearbyRetry()
    assertFalse(policy.claimRediscovery())
    policy.next(0.0)
    assertFalse(policy.claimRediscovery())
    policy.next(0.0)
    assertTrue(policy.claimRediscovery())
    repeat(20) {
      assertFalse(policy.claimRediscovery())
      policy.next(0.0)
      assertTrue(policy.claimRediscovery())
    }
    policy.reject("locator", 100)
    assertEquals(60_000L, policy.exclusionDelay("locator", 100))
    assertEquals(1L, policy.exclusionDelay("locator", 60_099))
    assertEquals(0L, policy.exclusionDelay("locator", 60_100))
    assertEquals(0L, policy.exclusionDelay("other", 100))
    policy.reset()
    assertFalse(policy.claimRediscovery())
    repeat(2) { policy.next(0.0) }
    assertTrue(policy.claimRediscovery())
  }
  @Test fun onlyUninterruptedReadinessResetsBackoff() {
    val policy = NearbyRetry()
    repeat(5) { policy.next(0.0) }
    policy.secured(100)
    policy.tick(15_099)
    assertEquals(90_000L, policy.next(0.0))
    policy.retired()
    policy.tick(50_000)
    assertEquals(90_000L, policy.next(0.0))
    policy.secured(60_000)
    policy.tick(75_000)
    assertEquals(2_000L, policy.next(0.0))
    assertFalse(policy.claimRediscovery())
  }
  @Test fun boundedDelaysJitterAndEphemeralExclusions() {
    val policy = NearbyRetry()
    assertEquals(listOf(2000L, 5000L, 15000L, 30000L, 60000L, 90000L, 90000L), List(7) { policy.next(0.0) })
    policy.reset()
    assertEquals(1800L, policy.next(-0.1))
    assertEquals(5500L, policy.next(0.1))
    for (bad in listOf(-0.101, 0.101, Double.NaN)) {
      try { policy.next(bad); fail("Accepted jitter $bad") } catch (_: IllegalArgumentException) {}
    }
    repeat(33) { policy.reject("candidate-$it", 0) }
    assertEquals(32, policy.exclusions(59999).size)
    assertFalse("candidate-0" in policy.exclusions(59999))
    assertTrue(policy.exclusions(60000).isEmpty())
    policy.reject("candidate", 60001); policy.reset()
    assertTrue(policy.exclusions(60002).isEmpty())
    assertEquals(2000L, policy.next(0.0))
  }
  @Test fun positiveJitterCannotExceedNinetySecondsAfterSaturationOrReset() {
    val cases = listOf(-0.1, 0.0, 0.1)
    assertEquals(3, cases.size)
    cases.forEach { jitter ->
      val policy = NearbyRetry()
      val nominal = listOf(2000L, 5000L, 15000L, 30000L, 60000L, 90000L)
      assertEquals(6, nominal.size)
      nominal.forEach { delay ->
        assertEquals(minOf((delay * (1 + jitter)).toLong(), 90000L), policy.next(jitter))
      }
      repeat(16) { assertEquals(if (jitter < 0) 81000L else 90000L, policy.next(jitter)) }
      policy.reset()
      assertEquals((2000 * (1 + jitter)).toLong(), policy.next(jitter))
    }
  }
  @Test fun renewalMarginsCoalescingAndRoleValidation() {
    val threshold = (1uL shl 20) - 1024uL
    assertNull(SecureSession.renewalReason(3299999, threshold - 1u, threshold - 1u))
    assertEquals(1L, SecureSession.renewalReason(3300000, 0u, 0u))
    assertEquals(2L, SecureSession.renewalReason(0, threshold, 0u))
    assertEquals(2L, SecureSession.renewalReason(0, 0u, threshold))
    for (profile in listOf(SessionProfile.LAN_TRANSFER, SessionProfile.LAN_TRANSFER_512)) {
      val blockThreshold = SecureSession.renewalBlockThreshold(profile)
      assertTrue(blockThreshold < SecureSession.MAXIMUM_DIRECTIONAL_BLOCKS)
      assertNull(SecureSession.renewalReason(0, 0u, 0u, blockThreshold - 1u, blockThreshold - 1u, profile))
      assertEquals(2L, SecureSession.renewalReason(0, 0u, 0u, blockThreshold, 0u, profile))
      assertEquals(2L, SecureSession.renewalReason(0, 0u, 0u, 0u, blockThreshold, profile))
    }
    val c = SessionLiveness(false); val s = SessionLiveness(true)
    c.start(0); s.start(0)
    val hello = requireNotNull(c.pending)
    c.issuing(hello, 0); c.submitted(hello, 0); s.receive(hello, 0)
    val ack = requireNotNull(s.pending)
    s.issuing(ack, 0); s.submitted(ack, 0); c.receive(ack, 0)
    c.requestRenewal(2); s.requestRenewal(1); s.poll(1)
    val request = requireNotNull(s.pending)
    assertEquals(SessionControl(ControlKind.RENEWAL_REQUEST, 1), request)
    c.receive(request, 1); c.receive(request, 2)
    assertEquals(2L, c.renewalReason)
    s.issuing(request, 2); s.submitted(request, 2); s.poll(3)
    assertNull(s.pending)
    c.poll(60000); assertNull(c.pending)
    try { s.receive(request, 3); fail("Responder accepted renewal request") }
    catch (error: SessionException) { assertEquals(SessionFailure.STATE, error.reason) }

    val reverted = SessionLiveness(false)
    reverted.start(0)
    val pendingHello = requireNotNull(reverted.pending)
    val prior = reverted.issuingSnapshot()
    reverted.issuing(pendingHello, 0)
    assertTrue(reverted.issuingSnapshot().helloIssued)
    reverted.revertIssuing(pendingHello, prior)
    assertFalse(reverted.issuingSnapshot().helloIssued)
    assertEquals(pendingHello, reverted.pending)
    try { reverted.receive(SessionControl(ControlKind.HELLO_ACK), 1); fail("Reverted HELLO still accepted ACK") }
    catch (error: SessionException) { assertEquals(SessionFailure.STATE, error.reason) }
  }
}
