#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#include "../../Shared/ZNDonorProcessExit.h"
#include <sys/wait.h>
#include <assert.h>
#include <stdio.h>
#include "../../Shared/ZNDonorRegionLifecycle.h"

static void test_disconnect_retains_region(void) {
    ZNDonorRegionState s = ZNDonorRegionStateActive;
    s = ZNDonorRegionLifecycleApply(s, ZNDonorRegionEventDisconnected, 0);
    assert(s == ZNDonorRegionStateOrphanPending);
    assert(!ZNDonorRegionMayRelease(s));
}
static void test_host_interruption_is_not_exit(void) {
    ZNDonorRegionState s = ZNDonorRegionLifecycleApply(
        ZNDonorRegionStateActive, ZNDonorRegionEventHostInterrupted, 0);
    assert(s == ZNDonorRegionStateOrphanPending);
    assert(!ZNDonorRegionMayRelease(s));
}
static void test_explicit_unmap_allows_release(void) {
    ZNDonorRegionState s = ZNDonorRegionLifecycleApply(
        ZNDonorRegionStateOrphanPending, ZNDonorRegionEventGuestUnmapAcknowledged, 0);
    assert(ZNDonorRegionMayRelease(s));
    s = ZNDonorRegionLifecycleApply(s, ZNDonorRegionEventReleaseCompleted, 0);
    assert(s == ZNDonorRegionStateReleased);
    assert(!ZNDonorRegionMayRelease(s));
}
static void test_only_confirmed_exact_exit_allows_release(void) {
    ZNDonorRegionState s = ZNDonorRegionLifecycleApply(
        ZNDonorRegionStateOrphanPending, ZNDonorRegionEventGuestProcessExitConfirmed, 0);
    assert(s == ZNDonorRegionStateUnknown);
    assert(!ZNDonorRegionMayRelease(s));
    s = ZNDonorRegionLifecycleApply(
        ZNDonorRegionStateOrphanPending, ZNDonorRegionEventGuestProcessExitConfirmed, 1);
    assert(ZNDonorRegionMayRelease(s));
}
static void test_provider_restart_quarantines(void) {
    ZNDonorRegionState s = ZNDonorRegionLifecycleApply(
        ZNDonorRegionStateActive, ZNDonorRegionEventProviderRestarted, 0);
    assert(s == ZNDonorRegionStateUnknown);
    assert(!ZNDonorRegionMayRelease(s));
}
static void test_identity_uncertainty_quarantines(void) {
    ZNDonorRegionState s = ZNDonorRegionLifecycleApply(
        ZNDonorRegionStateActive, ZNDonorRegionEventIdentityUncertain, 0);
    assert(s == ZNDonorRegionStateUnknown);
    assert(!ZNDonorRegionMayRelease(s));
}
static void test_duplicate_release_is_idempotent(void) {
    ZNDonorRegionState s = ZNDonorRegionStateSafeToRelease;
    s = ZNDonorRegionLifecycleApply(s, ZNDonorRegionEventReleaseCompleted, 0);
    assert(s == ZNDonorRegionStateReleased);
    s = ZNDonorRegionLifecycleApply(s, ZNDonorRegionEventReleaseCompleted, 0);
    assert(s == ZNDonorRegionStateReleased);
}
static void test_disconnect_after_safe_proof_preserves_safe_state(void) {
    ZNDonorRegionState s = ZNDonorRegionLifecycleApply(
        ZNDonorRegionStateActive, ZNDonorRegionEventGuestUnmapAcknowledged, 0);
    s = ZNDonorRegionLifecycleApply(s, ZNDonorRegionEventDisconnected, 0);
    assert(ZNDonorRegionMayRelease(s));
}
static void test_exit_probe_is_fail_closed(void) {
    assert(!ZNDonorGuestProcessHasExited(0));
    assert(!ZNDonorGuestProcessHasExited(-1));
    assert(!ZNDonorGuestProcessHasExited((int)getpid()));
    assert(!ZNDonorGuestProcessHasExited(1)); /* exists, but not ours (EPERM) */
}
static void test_exit_probe_detects_reaped_process(void) {
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) { pause(); _exit(0); }
    assert(!ZNDonorGuestProcessHasExited((int)child));
    assert(kill(child, SIGKILL) == 0);
    assert(waitpid(child, NULL, 0) == child);
    assert(ZNDonorGuestProcessHasExited((int)child));
}
int main(void) {
    test_exit_probe_is_fail_closed();
    test_exit_probe_detects_reaped_process();
    test_disconnect_retains_region();
    test_host_interruption_is_not_exit();
    test_explicit_unmap_allows_release();
    test_only_confirmed_exact_exit_allows_release();
    test_provider_restart_quarantines();
    test_identity_uncertainty_quarantines();
    test_duplicate_release_is_idempotent();
    test_disconnect_after_safe_proof_preserves_safe_state();
    puts("PASS: ZN Donor Region Lifecycle contract (10 cases)");
    return 0;
}
