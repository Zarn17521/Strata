#import <Foundation/Foundation.h>
#import <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

void StrataStartGuestMemoryDiagnostics(NSString *group, NSString *guestName, NSNumber *hostPID);

// NxNative allocator integration contract. Call DidAttach only after the donor-backed
// heap mapping is installed; call RecordAllocation/RecordFree from the real allocator
// hooks with the allocator's actual pointer and usable allocation size. These APIs
// measure only events explicitly reported by the guest allocator, not all process mallocs.
void ZNDonorGuestHeapDidAttach(void *baseAddress, uint64_t regionBytes,
                               NSString *appGroupID, NSString *guestBundleID);
void ZNDonorGuestHeapSetAllocatorHooksReady(BOOL ready);
BOOL ZNDonorGuestHeapRecordAllocation(void *address, uint64_t usableBytes);
BOOL ZNDonorGuestHeapRecordFree(void *address, uint64_t usableBytes);
void ZNDonorGuestHeapPublishTelemetry(void);

#ifdef __cplusplus
}
#endif
