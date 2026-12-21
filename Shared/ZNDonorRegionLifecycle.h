#ifndef ZN_DONOR_REGION_LIFECYCLE_H
#define ZN_DONOR_REGION_LIFECYCLE_H

/*
 * Shared fail-closed lifecycle contract for Host and Provider region owners.
 * This header is intentionally dependency-free so production code and the
 * standalone regression harness compile the exact same transition function.
 *
 * A disconnect, timeout, cancellation, or Provider restart is never proof
 * that a Guest unmapped a shared region or that its process exited.
 */
typedef enum {
    ZNDonorRegionStateActive = 0,
    ZNDonorRegionStateOrphanPending = 1,
    ZNDonorRegionStateSafeToRelease = 2,
    ZNDonorRegionStateReleased = 3,
    ZNDonorRegionStateUnknown = 4
} ZNDonorRegionState;

typedef enum {
    ZNDonorRegionEventMapAcknowledged = 0,
    ZNDonorRegionEventDisconnected = 1,
    ZNDonorRegionEventHostInterrupted = 2,
    ZNDonorRegionEventGuestUnmapAcknowledged = 3,
    ZNDonorRegionEventGuestProcessExitConfirmed = 4,
    ZNDonorRegionEventIdentityUncertain = 5,
    ZNDonorRegionEventProviderRestarted = 6,
    ZNDonorRegionEventReleaseCompleted = 7
} ZNDonorRegionEvent;

static inline ZNDonorRegionState
ZNDonorRegionLifecycleApply(ZNDonorRegionState state,
                             ZNDonorRegionEvent event,
                             int exactProcessExitProof) {
    switch (event) {
        case ZNDonorRegionEventMapAcknowledged:
            return state == ZNDonorRegionStateActive ? state : ZNDonorRegionStateUnknown;
        case ZNDonorRegionEventDisconnected:
        case ZNDonorRegionEventHostInterrupted:
            if (state == ZNDonorRegionStateReleased ||
                state == ZNDonorRegionStateSafeToRelease) return state;
            return ZNDonorRegionStateOrphanPending;
        case ZNDonorRegionEventGuestUnmapAcknowledged:
            return state == ZNDonorRegionStateReleased ? state : ZNDonorRegionStateSafeToRelease;
        case ZNDonorRegionEventGuestProcessExitConfirmed:
            return exactProcessExitProof
                ? (state == ZNDonorRegionStateReleased ? state : ZNDonorRegionStateSafeToRelease)
                : ZNDonorRegionStateUnknown;
        case ZNDonorRegionEventIdentityUncertain:
        case ZNDonorRegionEventProviderRestarted:
            if (state == ZNDonorRegionStateReleased) return state;
            return ZNDonorRegionStateUnknown;
        case ZNDonorRegionEventReleaseCompleted:
            return state == ZNDonorRegionStateSafeToRelease
                ? ZNDonorRegionStateReleased : state;
    }
    return ZNDonorRegionStateUnknown;
}

static inline int ZNDonorRegionMayRelease(ZNDonorRegionState state) {
    return state == ZNDonorRegionStateSafeToRelease;
}

#endif
