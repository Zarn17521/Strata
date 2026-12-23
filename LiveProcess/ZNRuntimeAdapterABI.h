#ifndef ZN_RUNTIME_ADAPTER_ABI_H
#define ZN_RUNTIME_ADAPTER_ABI_H
#include "ZNUniversalAllocator.h"
#ifdef __cplusplus
extern "C" {
#endif
#define ZN_RUNTIME_ADAPTER_ABI_VERSION 1u
enum {
 ZN_RUNTIME_ADAPTER_CAP_ALLOCATE=1ull<<0, ZN_RUNTIME_ADAPTER_CAP_REALLOCATE=1ull<<1,
 ZN_RUNTIME_ADAPTER_CAP_TELEMETRY=1ull<<2, ZN_RUNTIME_ADAPTER_CAP_PRESSURE_AWARE=1ull<<3
};
/* Runtime adapters explicitly route supported allocation paths through this ABI.
 * This is not an automatic malloc/mmap interceptor for arbitrary third-party IPAs. */
typedef struct ZNRuntimeAdapterV1 {
 uint32_t abi_version, struct_size;
 const char *runtime_id;
 uint32_t minimum_runtime_version, maximum_runtime_version;
 uint64_t capabilities;
 int (*arena_attach)(ZNArena *arena);
 void *(*allocate)(ZNArena *arena, size_t size);
 void *(*reallocate)(ZNArena *arena, void *pointer, size_t size);
 int (*deallocate)(ZNArena *arena, void *pointer);
 int (*get_stats)(ZNArena *arena, ZNArenaStats *stats);
 void (*arena_detach)(ZNArena *arena);
} ZNRuntimeAdapterV1;
int zn_allocator_register_runtime_adapter(ZNAllocator *allocator, const ZNRuntimeAdapterV1 *adapter);
const ZNRuntimeAdapterV1 *zn_allocator_find_runtime_adapter(ZNAllocator *allocator, const char *runtime_id);
const ZNRuntimeAdapterV1 *zn_runtime_adapter_native_v1(void);
#ifdef __cplusplus
}
#endif
#endif
