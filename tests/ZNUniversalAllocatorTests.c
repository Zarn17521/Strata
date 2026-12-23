#define _POSIX_C_SOURCE 200112L
#include "../LiveProcess/ZNUniversalAllocator.h"
#include "../LiveProcess/ZNRuntimeAdapterABI.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef struct { void *regions[8]; size_t sizes[8]; unsigned count; } TestProvider;
static int provide_region(void *context,size_t minimum,size_t preferred,ZNAllocator *allocator) {
 TestProvider *p=context;(void)preferred;if(p->count>=8)return ZN_ALLOCATOR_ERROR_OUT_OF_MEMORY;
 size_t bytes=minimum<1024u*1024u?1024u*1024u:minimum;bytes=(bytes+4095u)&~(size_t)4095u;
 void *base=NULL;if(posix_memalign(&base,4096u,bytes)!=0)return ZN_ALLOCATOR_ERROR_OUT_OF_MEMORY;
 char id[32];(void)snprintf(id,sizeof(id),"test-region-%u",p->count);
 int result=zn_allocator_attach_region(allocator,id,base,bytes);
 if(result!=ZN_ALLOCATOR_OK){free(base);return result;}
 p->regions[p->count]=base;p->sizes[p->count]=bytes;p->count++;return ZN_ALLOCATOR_OK;
}
int main(void) {
 ZNAllocatorConfig config={.abi_version=ZN_ALLOCATOR_ABI_VERSION,.struct_size=sizeof(config),
  .max_region_bytes=4u*1024u*1024u,.preferred_region_bytes=1024u*1024u};
 ZNAllocator *allocator=NULL;assert(zn_allocator_create(&config,&allocator)==ZN_ALLOCATOR_OK);
 TestProvider provider={0};assert(zn_allocator_set_region_provider(allocator,provide_region,&provider)==ZN_ALLOCATOR_OK);
 ZNArena *a=NULL,*b=NULL;
 assert(zn_allocator_create_arena(allocator,"example.app.a","launch-a",256u*1024u,&a)==ZN_ALLOCATOR_OK);
 assert(zn_allocator_create_arena(allocator,"example.app.b","launch-b",256u*1024u,&b)==ZN_ALLOCATOR_OK);
 const ZNRuntimeAdapterV1 *native=zn_runtime_adapter_native_v1();
 assert(native&&native->abi_version==ZN_RUNTIME_ADAPTER_ABI_VERSION);
 assert(zn_allocator_register_runtime_adapter(allocator,native)==ZN_ALLOCATOR_OK);
 assert(zn_allocator_find_runtime_adapter(allocator,"native-c")!=NULL);
 assert(zn_allocator_register_runtime_adapter(allocator,native)==ZN_ALLOCATOR_ERROR_DUPLICATE);
 unsigned char *x=zn_malloc(a,4096);unsigned char *y=zn_calloc(b,128,32);assert(x&&y&&x!=y);
 for(size_t i=0;i<4096;i++)x[i]=(unsigned char)(i&255u);
 for(size_t i=0;i<4096;i++)assert(y[i]==0);
 assert(zn_free(b,x)==ZN_ALLOCATOR_ERROR_INVALID_POINTER);
 assert(zn_free(a,x)==ZN_ALLOCATOR_OK);
 void *grown=zn_realloc(b,y,8192);assert(grown);
 for(size_t i=0;i<4096;i++)assert(((unsigned char *)grown)[i]==0);
 grown=zn_realloc(b,grown,2048);assert(grown);
 assert(zn_free(b,grown)==ZN_ALLOCATOR_OK);
 ZNArenaStats as;assert(zn_arena_get_stats(a,&as)==ZN_ALLOCATOR_OK);
 assert(as.allocated_bytes==0&&as.allocation_count==1&&as.free_count==1);
 ZNArenaStats snapshots[2];size_t snapshotCount=0;
 assert(zn_allocator_copy_arena_stats(allocator,snapshots,2,&snapshotCount)==ZN_ALLOCATOR_OK);
 assert(snapshotCount==2);
 int sawA=0,sawB=0;
 for(size_t i=0;i<snapshotCount;i++){
  if(strcmp(snapshots[i].app_bundle_id,"example.app.a")==0)sawA=1;
  if(strcmp(snapshots[i].app_bundle_id,"example.app.b")==0)sawB=1;
 }
 assert(sawA&&sawB);
 ZNAllocatorStats gs;assert(zn_allocator_get_stats(allocator,&gs)==ZN_ALLOCATOR_OK);
 assert(gs.arena_count==2&&gs.region_count==1&&gs.allocated_bytes==0);
 assert(gs.reclaimable_region_bytes==provider.sizes[0]);
 ZNArena *small=NULL;assert(zn_allocator_create_arena(allocator,"example.app.small","launch-s",64,&small)==ZN_ALLOCATOR_OK);
 assert(zn_malloc(small,128)==NULL);assert(zn_allocator_destroy_arena(small)==ZN_ALLOCATOR_OK);
 assert(zn_allocator_destroy_arena(a)==ZN_ALLOCATOR_OK);
 assert(zn_allocator_destroy_arena(b)==ZN_ALLOCATOR_OK);
 assert(zn_allocator_detach_region(allocator,"test-region-0")==ZN_ALLOCATOR_OK);
 zn_allocator_destroy(allocator);
 for(unsigned i=0;i<provider.count;i++)free(provider.regions[i]);
 puts("ZN Universal Allocator tests: PASS");return 0;
}
