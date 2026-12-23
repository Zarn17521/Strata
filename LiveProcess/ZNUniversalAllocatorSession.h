#import <Foundation/Foundation.h>
#import "ZNUniversalAllocator.h"

NS_ASSUME_NONNULL_BEGIN

/* Starts one lazy per-IPA arena and binds its region-provider callback to the
 * authenticated ZN Guest Bridge endpoint supplied in appInfo. No Donor pages
 * are mapped until the first zn_malloc request needs a region. */
BOOL ZNUniversalAllocatorStartForGuest(NSDictionary *appInfo);
void ZNUniversalAllocatorStop(void);
ZNAllocator * _Nullable ZNUniversalAllocatorGetGlobal(void);
ZNArena * _Nullable ZNUniversalAllocatorGetCurrentArena(void);
void * _Nullable ZNUniversalAllocatorAllocate(size_t size);
int ZNUniversalAllocatorDeallocate(void * _Nullable pointer);
void ZNUniversalAllocatorPublishTelemetry(void);
/* Reclaims only completely free Donor regions; live blocks are never revoked. */
void ZNUniversalAllocatorHandleMemoryPressure(void);

NS_ASSUME_NONNULL_END
