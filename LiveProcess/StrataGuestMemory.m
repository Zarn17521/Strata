#import "StrataGuestMemory.h"
#import "../LiveContainer/StrataProcessMemory.h"
#import <os/lock.h>
#import <stdint.h>

static os_unfair_lock znHeapTelemetryLock = OS_UNFAIR_LOCK_INIT;
static uintptr_t znHeapBaseAddress = 0;
static uint64_t znHeapRegionBytes = 0;
static uint64_t znHeapAllocatedBytes = 0;
static uint64_t znHeapPeakAllocatedBytes = 0;
static uint64_t znHeapAllocationCount = 0;
static uint64_t znHeapFreeCount = 0;
static uint64_t znHeapOutsideAllocationCount = 0;
static uint64_t znHeapInvalidFreeCount = 0;
static BOOL znHeapAttached = NO;
static BOOL znHeapAllocatorHooksReady = NO;
static NSString *znHeapAppGroupID = nil;
static NSString *znHeapGuestBundleID = nil;

void StrataStartGuestMemoryDiagnostics(NSString *group, NSString *guestName, NSNumber *hostPID) {
    StrataStartProcessMemoryDiagnostics(group, guestName, @"guestExtension", hostPID, @(getpid()));
}

void ZNDonorGuestHeapDidAttach(void *baseAddress, uint64_t regionBytes,
                               NSString *appGroupID, NSString *guestBundleID) {
    uintptr_t base = (uintptr_t)baseAddress;
    os_unfair_lock_lock(&znHeapTelemetryLock);
    znHeapBaseAddress = base;
    znHeapRegionBytes = regionBytes;
    znHeapAllocatedBytes = 0;
    znHeapPeakAllocatedBytes = 0;
    znHeapAllocationCount = 0;
    znHeapFreeCount = 0;
    znHeapOutsideAllocationCount = 0;
    znHeapInvalidFreeCount = 0;
    znHeapAttached = base != 0 && regionBytes > 0 && base <= UINTPTR_MAX - regionBytes;
    znHeapAllocatorHooksReady = NO;
    znHeapAppGroupID = [appGroupID copy];
    znHeapGuestBundleID = [guestBundleID copy];
    os_unfair_lock_unlock(&znHeapTelemetryLock);
    ZNDonorGuestHeapPublishTelemetry();
}

void ZNDonorGuestHeapSetAllocatorHooksReady(BOOL ready) {
    os_unfair_lock_lock(&znHeapTelemetryLock);
    znHeapAllocatorHooksReady = ready && znHeapAttached;
    os_unfair_lock_unlock(&znHeapTelemetryLock);
    ZNDonorGuestHeapPublishTelemetry();
}

BOOL ZNDonorGuestHeapRecordAllocation(void *address, uint64_t usableBytes) {
    uintptr_t pointer = (uintptr_t)address;
    BOOL inside = NO;
    os_unfair_lock_lock(&znHeapTelemetryLock);
    if (znHeapAttached && pointer >= znHeapBaseAddress) {
        uint64_t offset = (uint64_t)(pointer - znHeapBaseAddress);
        inside = offset < znHeapRegionBytes && usableBytes > 0 &&
                 usableBytes <= znHeapRegionBytes - offset &&
                 usableBytes <= UINT64_MAX - znHeapAllocatedBytes;
    }
    if (inside) {
        znHeapAllocatedBytes += usableBytes;
        znHeapPeakAllocatedBytes = MAX(znHeapPeakAllocatedBytes, znHeapAllocatedBytes);
        znHeapAllocationCount++;
    } else {
        znHeapOutsideAllocationCount++;
    }
    os_unfair_lock_unlock(&znHeapTelemetryLock);
    return inside;
}

BOOL ZNDonorGuestHeapRecordFree(void *address, uint64_t usableBytes) {
    uintptr_t pointer = (uintptr_t)address;
    BOOL inside = NO;
    os_unfair_lock_lock(&znHeapTelemetryLock);
    if (znHeapAttached && pointer >= znHeapBaseAddress) {
        uint64_t offset = (uint64_t)(pointer - znHeapBaseAddress);
        inside = offset < znHeapRegionBytes && usableBytes > 0 &&
                 usableBytes <= znHeapRegionBytes - offset;
    }
    if (inside && usableBytes <= znHeapAllocatedBytes) {
        znHeapAllocatedBytes -= usableBytes;
        znHeapFreeCount++;
    } else if (inside) {
        znHeapInvalidFreeCount++;
    } else {
        znHeapOutsideAllocationCount++;
    }
    os_unfair_lock_unlock(&znHeapTelemetryLock);
    return inside;
}

void ZNDonorGuestHeapPublishTelemetry(void) {
    NSString *groupID = nil;
    NSString *guestBundleID = nil;
    NSDictionary *snapshot = nil;
    os_unfair_lock_lock(&znHeapTelemetryLock);
    groupID = [znHeapAppGroupID copy];
    guestBundleID = [znHeapGuestBundleID copy];
    snapshot = @{
        @"schemaVersion": @1,
        @"testName": @"ZN Donor Guest Heap Allocation Telemetry",
        @"timestamp": @(NSDate.date.timeIntervalSince1970),
        @"pid": @(getpid()),
        @"guestBundleID": guestBundleID ?: @"Unknown",
        @"donorHeapAttached": @(znHeapAttached),
        @"allocationTelemetryAvailable": @(znHeapAttached && znHeapAllocatorHooksReady),
        @"allocatorHooksReady": @(znHeapAllocatorHooksReady),
        @"donorRegionBytes": @(znHeapRegionBytes),
        @"donorAllocatedBytes": @(znHeapAllocatedBytes),
        @"donorPeakAllocatedBytes": @(znHeapPeakAllocatedBytes),
        @"donorAllocationCount": @(znHeapAllocationCount),
        @"donorFreeCount": @(znHeapFreeCount),
        @"allocationEventsOutsideDonorRegion": @(znHeapOutsideAllocationCount),
        @"invalidFreeEvents": @(znHeapInvalidFreeCount),
        @"measurementContract": @"Counts only allocations/frees explicitly reported by the guest allocator hooks; does not infer usage from mmap size or process footprint."
    };
    os_unfair_lock_unlock(&znHeapTelemetryLock);

    if (!groupID.length) return;
    NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:groupID];
    if (!root) return;
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/StrataDiagnostics" isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory
                                withIntermediateDirectories:YES
                                                 attributes:nil error:nil]) return;
    NSData *json = [NSJSONSerialization dataWithJSONObject:snapshot
                                                   options:NSJSONWritingPrettyPrinted error:nil];
    if (json) {
        [json writeToURL:[directory URLByAppendingPathComponent:@"donor-heap-allocation.json"]
                 options:NSDataWritingAtomic error:nil];
    }
}
