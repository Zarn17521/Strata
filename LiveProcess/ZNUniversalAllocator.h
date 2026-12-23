#ifndef ZN_UNIVERSAL_ALLOCATOR_H
#define ZN_UNIVERSAL_ALLOCATOR_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
#define ZN_ALLOCATOR_ABI_VERSION 1u
#define ZN_ALLOCATOR_ALIGNMENT 16u
typedef struct ZNAllocator ZNAllocator;
typedef struct ZNArena ZNArena;
typedef enum {
 ZN_ALLOCATOR_OK=0, ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT=1, ZN_ALLOCATOR_ERROR_OUT_OF_MEMORY=2,
 ZN_ALLOCATOR_ERROR_QUOTA_EXCEEDED=3, ZN_ALLOCATOR_ERROR_INVALID_POINTER=4,
 ZN_ALLOCATOR_ERROR_BUSY=5, ZN_ALLOCATOR_ERROR_REGION_INVALID=6, ZN_ALLOCATOR_ERROR_DUPLICATE=7,
 ZN_ALLOCATOR_ERROR_ABI_MISMATCH=8, ZN_ALLOCATOR_ERROR_CORRUPT=9, ZN_ALLOCATOR_ERROR_BUFFER_TOO_SMALL=10
} ZNAllocatorError;
typedef struct { uint32_t abi_version, struct_size; uint64_t max_region_bytes, preferred_region_bytes; } ZNAllocatorConfig;
typedef struct {
 uint32_t abi_version, struct_size; uint64_t arena_id, quota_bytes, allocated_bytes, peak_allocated_bytes;
 uint64_t allocation_count, free_count, failed_allocation_count, region_bytes, pool_free_bytes, largest_free_block_bytes;
 uint32_t fragmentation_permille, reserved;
 char app_bundle_id[256];
 char instance_id[64];
} ZNArenaStats;
typedef struct {
 uint32_t abi_version, struct_size; uint64_t region_bytes, allocated_bytes, free_bytes, largest_free_block_bytes;
 uint64_t allocation_count, free_count, failed_allocation_count, arena_count, region_count, reclaimable_region_bytes;
 uint32_t fragmentation_permille, reserved;
} ZNAllocatorStats;
/* Called outside the allocator lock. Provider maps a Donor region and attaches it
 * before returning OK. It may be called lazily when an allocation cannot be served. */
typedef int (*ZNAllocatorRegionProvider)(void *context, size_t minimum_bytes, size_t preferred_bytes, ZNAllocator *allocator);
int zn_allocator_create(const ZNAllocatorConfig *config, ZNAllocator **out_allocator);
/* Process-teardown only: frees metadata, never unmaps caller-owned shared mappings. */
void zn_allocator_destroy(ZNAllocator *allocator);
int zn_allocator_set_region_provider(ZNAllocator *allocator, ZNAllocatorRegionProvider provider, void *context);
int zn_allocator_attach_region(ZNAllocator *allocator, const char *region_id, void *mapped_base, size_t mapped_bytes);
/* Normal detach succeeds only when every block is free and coalesced. */
int zn_allocator_detach_region(ZNAllocator *allocator, const char *region_id);
int zn_allocator_create_arena(ZNAllocator *allocator, const char *app_bundle_id, const char *instance_id,
                              uint64_t quota_bytes, ZNArena **out_arena);
int zn_allocator_destroy_arena(ZNArena *arena);
void *zn_malloc(ZNArena *arena, size_t size);
void *zn_calloc(ZNArena *arena, size_t count, size_t size);
void *zn_realloc(ZNArena *arena, void *pointer, size_t new_size);
int zn_free(ZNArena *arena, void *pointer);
int zn_arena_get_stats(ZNArena *arena, ZNArenaStats *out_stats);
size_t zn_allocator_get_arena_count(ZNAllocator *allocator);
int zn_allocator_copy_arena_stats(ZNAllocator *allocator, ZNArenaStats *out_stats,
                                   size_t capacity, size_t *out_count);
int zn_allocator_get_stats(ZNAllocator *allocator, ZNAllocatorStats *out_stats);
uint64_t zn_allocator_get_reclaimable_bytes(ZNAllocator *allocator);
const char *zn_arena_bundle_id(const ZNArena *arena);
uint64_t zn_arena_identifier(const ZNArena *arena);
const char *zn_allocator_error_string(int error_code);
#ifdef __cplusplus
}
#endif
#endif
