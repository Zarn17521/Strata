#include "ZNUniversalAllocator.h"
#include "ZNRuntimeAdapterABI.h"
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <stdio.h>

#define ZN_MAGIC UINT64_C(0x5A4E414C4C4F4331)
#define ZN_ALLOCATED 1u
typedef struct ZNRegion ZNRegion;
typedef struct ZNAdapterNode ZNAdapterNode;
typedef struct __attribute__((aligned(ZN_ALLOCATOR_ALIGNMENT))) {
 uint64_t magic, block_size, previous_size, requested_size, arena_id;
 uint32_t flags, reserved;
} ZNBlock;
_Static_assert(sizeof(ZNBlock)%ZN_ALLOCATOR_ALIGNMENT==0,"header alignment");
struct ZNRegion { char *id; uint8_t *base; size_t size; ZNRegion *next; };
struct ZNArena {
 ZNAllocator *allocator; char *bundle_id,*instance_id; uint64_t id,quota,used,peak,allocs,frees,failures;
 ZNArena *next;
};
struct ZNAdapterNode { ZNRuntimeAdapterV1 abi; char *id; ZNAdapterNode *next; };
struct ZNAllocator {
 pthread_mutex_t lock; pthread_cond_t condition; ZNRegion *regions; ZNArena *arenas; ZNAdapterNode *adapters;
 uint64_t next_id,max_bytes,preferred_bytes,total_bytes,allocs,frees,failures;
 ZNAllocatorRegionProvider provider; void *provider_context; int provider_busy;
};
static char *copy_string(const char *s) {
 if(!s)return NULL; size_t n=strlen(s); if(n>1024)return NULL;
 char *p=malloc(n+1); if(p)memcpy(p,s,n+1); return p;
}
static size_t align16(size_t n) {
 if(n>SIZE_MAX-15u)return 0; return (n+15u)&~(size_t)15u;
}
static ZNRegion *find_region(ZNAllocator *a,const void *p) {
 uintptr_t x=(uintptr_t)p;
 for(ZNRegion *r=a->regions;r;r=r->next){uintptr_t b=(uintptr_t)r->base;if(x>b&&x-b<r->size)return r;}
 return NULL;
}
static ZNBlock *find_fit(ZNAllocator *a,size_t need) {
 for(ZNRegion *r=a->regions;r;r=r->next){
  size_t off=0;
  while(off<r->size){ZNBlock *b=(ZNBlock *)(r->base+off);
   if(b->magic!=ZN_MAGIC||b->block_size<sizeof(*b)||b->block_size>r->size-off)return NULL;
   if(!(b->flags&ZN_ALLOCATED)&&b->block_size>=need)return b;
   off+=(size_t)b->block_size;
  }
 }
 return NULL;
}
static void *allocate_locked(ZNArena *ar,size_t requested) {
 ZNAllocator *a=ar->allocator;if(!requested)requested=1;
 if(ar->used>ar->quota||requested>ar->quota-ar->used){ar->failures++;a->failures++;return NULL;}
 size_t payload=align16(requested);if(!payload||payload>SIZE_MAX-sizeof(ZNBlock)){ar->failures++;a->failures++;return NULL;}
 size_t need=sizeof(ZNBlock)+payload;ZNBlock *b=find_fit(a,need);if(!b)return NULL;
 size_t old=(size_t)b->block_size,remain=old-need;
 if(remain>=sizeof(ZNBlock)+16u){
  b->block_size=need;ZNBlock *tail=(ZNBlock *)((uint8_t *)b+need);
  memset(tail,0,sizeof(*tail));tail->magic=ZN_MAGIC;tail->block_size=remain;tail->previous_size=need;
  ZNRegion *r=find_region(a,tail);if(r){uint8_t *after=(uint8_t *)tail+remain;if(after<r->base+r->size)((ZNBlock *)after)->previous_size=remain;}
 }
 b->magic=ZN_MAGIC;b->requested_size=requested;b->arena_id=ar->id;b->flags=ZN_ALLOCATED;
 ar->used+=requested;if(ar->used>ar->peak)ar->peak=ar->used;ar->allocs++;a->allocs++;
 return (uint8_t *)b+sizeof(ZNBlock);
}
static void *malloc_internal(ZNArena *ar,size_t n) {
 if(!ar||!ar->allocator||!n)return NULL;ZNAllocator *a=ar->allocator;
 size_t payload=align16(n),minimum=(!payload||payload>SIZE_MAX-sizeof(ZNBlock))?SIZE_MAX:payload+sizeof(ZNBlock);
 pthread_mutex_lock(&a->lock);
 for(;;){
  void *p=allocate_locked(ar,n);if(p){pthread_mutex_unlock(&a->lock);return p;}
  if(ar->used>=ar->quota||n>ar->quota-ar->used||!a->provider){pthread_mutex_unlock(&a->lock);return NULL;}
  if(minimum==SIZE_MAX){pthread_mutex_unlock(&a->lock);return NULL;}
  if(a->provider_busy){pthread_cond_wait(&a->condition,&a->lock);continue;}
  ZNAllocatorRegionProvider cb=a->provider;void *ctx=a->provider_context;size_t preferred=(size_t)a->preferred_bytes;
  uint64_t bytes_before=a->total_bytes;
  a->provider_busy=1;pthread_mutex_unlock(&a->lock);
  int result=cb(ctx,minimum,preferred,a);
  pthread_mutex_lock(&a->lock);a->provider_busy=0;pthread_cond_broadcast(&a->condition);
  if(result!=ZN_ALLOCATOR_OK||a->total_bytes<=bytes_before){ar->failures++;a->failures++;pthread_mutex_unlock(&a->lock);return NULL;}
 }
}
int zn_allocator_create(const ZNAllocatorConfig *c,ZNAllocator **out) {
 if(!out)return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;*out=NULL;
 if(c&&(c->abi_version!=ZN_ALLOCATOR_ABI_VERSION||c->struct_size<sizeof(*c)))return ZN_ALLOCATOR_ERROR_ABI_MISMATCH;
 ZNAllocator *a=calloc(1,sizeof(*a));if(!a)return ZN_ALLOCATOR_ERROR_OUT_OF_MEMORY;
 if(pthread_mutex_init(&a->lock,NULL)){free(a);return ZN_ALLOCATOR_ERROR_OUT_OF_MEMORY;}
 if(pthread_cond_init(&a->condition,NULL)){pthread_mutex_destroy(&a->lock);free(a);return ZN_ALLOCATOR_ERROR_OUT_OF_MEMORY;}
 a->next_id=1;a->max_bytes=c?c->max_region_bytes:0;
 a->preferred_bytes=c&&c->preferred_region_bytes?c->preferred_region_bytes:64u*1024u*1024u;*out=a;return ZN_ALLOCATOR_OK;
}
void zn_allocator_destroy(ZNAllocator *a) {
 if(!a)return;pthread_mutex_lock(&a->lock);ZNRegion *r=a->regions;ZNArena *ar=a->arenas;ZNAdapterNode *ad=a->adapters;
 a->regions=NULL;a->arenas=NULL;a->adapters=NULL;pthread_mutex_unlock(&a->lock);
 while(r){ZNRegion *n=r->next;free(r->id);free(r);r=n;}
 while(ar){ZNArena *n=ar->next;free(ar->bundle_id);free(ar->instance_id);free(ar);ar=n;}
 while(ad){ZNAdapterNode *n=ad->next;free(ad->id);free(ad);ad=n;}
 pthread_cond_destroy(&a->condition);pthread_mutex_destroy(&a->lock);free(a);
}
int zn_allocator_set_region_provider(ZNAllocator *a,ZNAllocatorRegionProvider cb,void *ctx) {
 if(!a)return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;pthread_mutex_lock(&a->lock);a->provider=cb;a->provider_context=ctx;
 pthread_mutex_unlock(&a->lock);return ZN_ALLOCATOR_OK;
}
int zn_allocator_attach_region(ZNAllocator *a,const char *id,void *base,size_t bytes) {
 if(!a||!id||!id[0]||!base||bytes<sizeof(ZNBlock)+16u||((uintptr_t)base&15u)||(bytes&15u))return ZN_ALLOCATOR_ERROR_REGION_INVALID;
 ZNRegion *r=calloc(1,sizeof(*r));if(!r)return ZN_ALLOCATOR_ERROR_OUT_OF_MEMORY;r->id=copy_string(id);
 if(!r->id){free(r);return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;}r->base=base;r->size=bytes;
 pthread_mutex_lock(&a->lock);
 for(ZNRegion *e=a->regions;e;e=e->next)if(!strcmp(e->id,id)||e->base==base){
  pthread_mutex_unlock(&a->lock);free(r->id);free(r);return ZN_ALLOCATOR_ERROR_DUPLICATE;}
 if(a->max_bytes&&(bytes>a->max_bytes||a->total_bytes>a->max_bytes-bytes)){
  pthread_mutex_unlock(&a->lock);free(r->id);free(r);return ZN_ALLOCATOR_ERROR_QUOTA_EXCEEDED;}
 /* Do not touch the mapping until duplicate and quota validation have passed. */
 ZNBlock *first=(ZNBlock *)base;memset(first,0,sizeof(*first));first->magic=ZN_MAGIC;first->block_size=bytes;
 r->next=a->regions;a->regions=r;a->total_bytes+=bytes;pthread_cond_broadcast(&a->condition);pthread_mutex_unlock(&a->lock);
 return ZN_ALLOCATOR_OK;
}
int zn_allocator_detach_region(ZNAllocator *a,const char *id) {
 if(!a||!id)return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;pthread_mutex_lock(&a->lock);ZNRegion **it=&a->regions;
 while(*it&&strcmp((*it)->id,id))it=&(*it)->next;if(!*it){pthread_mutex_unlock(&a->lock);return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;}
 ZNRegion *r=*it;ZNBlock *b=(ZNBlock *)r->base;
 if(b->magic!=ZN_MAGIC||b->flags||b->block_size!=r->size||b->previous_size){pthread_mutex_unlock(&a->lock);return ZN_ALLOCATOR_ERROR_BUSY;}
 *it=r->next;a->total_bytes-=r->size;pthread_mutex_unlock(&a->lock);free(r->id);free(r);return ZN_ALLOCATOR_OK;
}
int zn_allocator_create_arena(ZNAllocator *a,const char *bundle,const char *instance,uint64_t quota,ZNArena **out) {
 if(!a||!bundle||!bundle[0]||!instance||!instance[0]||!quota||!out)return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;
 *out=NULL;ZNArena *ar=calloc(1,sizeof(*ar));if(!ar)return ZN_ALLOCATOR_ERROR_OUT_OF_MEMORY;
 ar->bundle_id=copy_string(bundle);ar->instance_id=copy_string(instance);
 if(!ar->bundle_id||!ar->instance_id){free(ar->bundle_id);free(ar->instance_id);free(ar);return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;}
 ar->allocator=a;ar->quota=quota;pthread_mutex_lock(&a->lock);ar->id=a->next_id++;if(!ar->id)ar->id=a->next_id++;
 ar->next=a->arenas;a->arenas=ar;pthread_mutex_unlock(&a->lock);*out=ar;return ZN_ALLOCATOR_OK;
}
int zn_allocator_destroy_arena(ZNArena *ar) {
 if(!ar||!ar->allocator)return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;ZNAllocator *a=ar->allocator;pthread_mutex_lock(&a->lock);
 if(ar->used){pthread_mutex_unlock(&a->lock);return ZN_ALLOCATOR_ERROR_BUSY;}
 ZNArena **it=&a->arenas;while(*it&&*it!=ar)it=&(*it)->next;if(!*it){pthread_mutex_unlock(&a->lock);return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;}
 *it=ar->next;pthread_mutex_unlock(&a->lock);free(ar->bundle_id);free(ar->instance_id);free(ar);return ZN_ALLOCATOR_OK;
}
void *zn_malloc(ZNArena *ar,size_t n){return malloc_internal(ar,n);}
void *zn_calloc(ZNArena *ar,size_t count,size_t size) {
 if(count&&size>SIZE_MAX/count)return NULL;size_t n=count*size;void *p=malloc_internal(ar,n);if(p)memset(p,0,n);return p;
}
static int validate_pointer(ZNArena *ar,void *p,ZNRegion **out_r,ZNBlock **out_b) {
 ZNRegion *r=find_region(ar->allocator,p);if(!r)return ZN_ALLOCATOR_ERROR_INVALID_POINTER;
 uintptr_t x=(uintptr_t)p,b=(uintptr_t)r->base;if(x<b+sizeof(ZNBlock)||x-b>=r->size)return ZN_ALLOCATOR_ERROR_INVALID_POINTER;
 ZNBlock *h=(ZNBlock *)(x-sizeof(ZNBlock));
 if(h->magic!=ZN_MAGIC||!(h->flags&ZN_ALLOCATED)||h->arena_id!=ar->id||h->block_size<sizeof(*h)||
    h->block_size>r->size-(size_t)((uint8_t *)h-r->base))return ZN_ALLOCATOR_ERROR_INVALID_POINTER;
 *out_r=r;*out_b=h;return ZN_ALLOCATOR_OK;
}
int zn_free(ZNArena *ar,void *p) {
 if(!p)return ZN_ALLOCATOR_OK;if(!ar||!ar->allocator)return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;ZNAllocator *a=ar->allocator;
 pthread_mutex_lock(&a->lock);ZNRegion *r=NULL;ZNBlock *b=NULL;int v=validate_pointer(ar,p,&r,&b);
 if(v!=ZN_ALLOCATOR_OK){pthread_mutex_unlock(&a->lock);return v;}if(b->requested_size>ar->used){pthread_mutex_unlock(&a->lock);return ZN_ALLOCATOR_ERROR_CORRUPT;}
 ar->used-=b->requested_size;ar->frees++;a->frees++;b->flags=0;b->arena_id=0;b->requested_size=0;
 uint8_t *end=r->base+r->size;ZNBlock *next=(ZNBlock *)((uint8_t *)b+b->block_size);
 if((uint8_t *)next<end&&next->magic==ZN_MAGIC&&!(next->flags&ZN_ALLOCATED)&&next->block_size<=(uint64_t)(end-(uint8_t *)next)){
  b->block_size+=next->block_size;uint8_t *after=(uint8_t *)b+b->block_size;if(after<end)((ZNBlock *)after)->previous_size=b->block_size;}
 if(b->previous_size&&b->previous_size<=(uint64_t)((uint8_t *)b-r->base)){
  ZNBlock *prev=(ZNBlock *)((uint8_t *)b-b->previous_size);
  if(prev->magic==ZN_MAGIC&&!(prev->flags&ZN_ALLOCATED)&&prev->block_size==b->previous_size){
   prev->block_size+=b->block_size;uint8_t *after=(uint8_t *)prev+prev->block_size;if(after<end)((ZNBlock *)after)->previous_size=prev->block_size;}}
 pthread_mutex_unlock(&a->lock);return ZN_ALLOCATOR_OK;
}
void *zn_realloc(ZNArena *ar,void *p,size_t n) {
 if(!p)return malloc_internal(ar,n);if(!n){(void)zn_free(ar,p);return NULL;}if(!ar||!ar->allocator)return NULL;
 ZNAllocator *a=ar->allocator;pthread_mutex_lock(&a->lock);ZNRegion *r=NULL;ZNBlock *b=NULL;
 int v=validate_pointer(ar,p,&r,&b);size_t old=v==ZN_ALLOCATOR_OK?(size_t)b->requested_size:0;
 if(v==ZN_ALLOCATOR_OK&&n<=old){uint64_t delta=old-n;b->requested_size=n;ar->used-=delta;pthread_mutex_unlock(&a->lock);return p;}
 pthread_mutex_unlock(&a->lock);if(v!=ZN_ALLOCATOR_OK)return NULL;void *q=malloc_internal(ar,n);if(!q)return NULL;
 memcpy(q,p,old<n?old:n);if(zn_free(ar,p)!=ZN_ALLOCATOR_OK){(void)zn_free(ar,q);return NULL;}return q;
}
static uint32_t fragmentation(uint64_t free_bytes,uint64_t largest) {
 if(!free_bytes||!largest||largest>=free_bytes)return 0;uint64_t n=(free_bytes-largest)*1000u/free_bytes;return n>1000?1000:(uint32_t)n;
}
static int fill_arena_stats_locked(ZNArena *ar,ZNArenaStats *out) {
 memset(out,0,sizeof(*out));out->abi_version=ZN_ALLOCATOR_ABI_VERSION;out->struct_size=sizeof(*out);
 out->arena_id=ar->id;out->quota_bytes=ar->quota;out->allocated_bytes=ar->used;
 out->peak_allocated_bytes=ar->peak;out->allocation_count=ar->allocs;out->free_count=ar->frees;
 out->failed_allocation_count=ar->failures;
 (void)snprintf(out->app_bundle_id,sizeof(out->app_bundle_id),"%s",ar->bundle_id?ar->bundle_id:"");
 (void)snprintf(out->instance_id,sizeof(out->instance_id),"%s",ar->instance_id?ar->instance_id:"");
 ZNAllocator *a=ar->allocator;
 for(ZNRegion *r=a->regions;r;r=r->next){size_t off=0;while(off<r->size){ZNBlock *b=(ZNBlock *)(r->base+off);
  if(b->magic!=ZN_MAGIC||b->block_size<sizeof(*b)||b->block_size>r->size-off)return ZN_ALLOCATOR_ERROR_CORRUPT;
  if((b->flags&ZN_ALLOCATED)&&b->arena_id==ar->id)out->region_bytes+=b->block_size;
  else if(!(b->flags&ZN_ALLOCATED)){uint64_t f=b->block_size-sizeof(*b);out->pool_free_bytes+=f;if(f>out->largest_free_block_bytes)out->largest_free_block_bytes=f;}
  off+=(size_t)b->block_size;}}
 out->fragmentation_permille=fragmentation(out->pool_free_bytes,out->largest_free_block_bytes);
 return ZN_ALLOCATOR_OK;
}
int zn_arena_get_stats(ZNArena *ar,ZNArenaStats *out) {
 if(!ar||!ar->allocator||!out)return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;
 ZNAllocator *a=ar->allocator;pthread_mutex_lock(&a->lock);
 int result=fill_arena_stats_locked(ar,out);pthread_mutex_unlock(&a->lock);return result;
}
size_t zn_allocator_get_arena_count(ZNAllocator *a) {
 if(!a)return 0;size_t count=0;pthread_mutex_lock(&a->lock);
 for(ZNArena *ar=a->arenas;ar;ar=ar->next)count++;
 pthread_mutex_unlock(&a->lock);return count;
}
int zn_allocator_copy_arena_stats(ZNAllocator *a,ZNArenaStats *out,size_t capacity,size_t *out_count) {
 if(!a||!out_count||(capacity&&!out))return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;
 pthread_mutex_lock(&a->lock);size_t count=0;for(ZNArena *ar=a->arenas;ar;ar=ar->next)count++;
 *out_count=count;if(capacity<count){pthread_mutex_unlock(&a->lock);return ZN_ALLOCATOR_ERROR_BUFFER_TOO_SMALL;}
 size_t index=0;int result=ZN_ALLOCATOR_OK;
 for(ZNArena *ar=a->arenas;ar;ar=ar->next){result=fill_arena_stats_locked(ar,&out[index++]);if(result!=ZN_ALLOCATOR_OK)break;}
 pthread_mutex_unlock(&a->lock);return result;
}
int zn_allocator_get_stats(ZNAllocator *a,ZNAllocatorStats *out) {
 if(!a||!out)return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;memset(out,0,sizeof(*out));pthread_mutex_lock(&a->lock);
 out->abi_version=ZN_ALLOCATOR_ABI_VERSION;out->struct_size=sizeof(*out);out->region_bytes=a->total_bytes;
 out->allocation_count=a->allocs;out->free_count=a->frees;out->failed_allocation_count=a->failures;
 for(ZNArena *ar=a->arenas;ar;ar=ar->next)out->arena_count++;
 for(ZNRegion *r=a->regions;r;r=r->next){out->region_count++;size_t off=0,guard=0;
  while(off<r->size&&guard++<r->size/sizeof(ZNBlock)+1){ZNBlock *b=(ZNBlock *)(r->base+off);
   if(b->magic!=ZN_MAGIC||b->block_size>r->size-off){pthread_mutex_unlock(&a->lock);return ZN_ALLOCATOR_ERROR_CORRUPT;}
   if(b->flags&ZN_ALLOCATED)out->allocated_bytes+=b->requested_size;
   else{uint64_t f=b->block_size-sizeof(*b);out->free_bytes+=f;if(f>out->largest_free_block_bytes)out->largest_free_block_bytes=f;}
   off+=(size_t)b->block_size;}
  if(off==r->size){ZNBlock *first=(ZNBlock *)r->base;if(first->magic==ZN_MAGIC&&!first->flags&&first->block_size==r->size&&!first->previous_size)out->reclaimable_region_bytes+=r->size;}}
 out->fragmentation_permille=fragmentation(out->free_bytes,out->largest_free_block_bytes);pthread_mutex_unlock(&a->lock);return ZN_ALLOCATOR_OK;
}
uint64_t zn_allocator_get_reclaimable_bytes(ZNAllocator *a){ZNAllocatorStats s;return zn_allocator_get_stats(a,&s)==ZN_ALLOCATOR_OK?s.reclaimable_region_bytes:0;}
const char *zn_arena_bundle_id(const ZNArena *a){return a?a->bundle_id:NULL;}
uint64_t zn_arena_identifier(const ZNArena *a){return a?a->id:0;}
const char *zn_allocator_error_string(int e){switch(e){
 case ZN_ALLOCATOR_OK:return "OK";case ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT:return "Invalid argument";
 case ZN_ALLOCATOR_ERROR_OUT_OF_MEMORY:return "Out of memory";case ZN_ALLOCATOR_ERROR_QUOTA_EXCEEDED:return "Quota exceeded";
 case ZN_ALLOCATOR_ERROR_INVALID_POINTER:return "Pointer is not owned by this arena";case ZN_ALLOCATOR_ERROR_BUSY:return "Resource is still in use";
 case ZN_ALLOCATOR_ERROR_REGION_INVALID:return "Invalid shared region";case ZN_ALLOCATOR_ERROR_DUPLICATE:return "Duplicate region or adapter";
 case ZN_ALLOCATOR_ERROR_ABI_MISMATCH:return "ABI mismatch";case ZN_ALLOCATOR_ERROR_CORRUPT:return "Allocator metadata is corrupt";
 case ZN_ALLOCATOR_ERROR_BUFFER_TOO_SMALL:return "Output buffer too small";
 default:return "Unknown allocator error";}}
static int native_attach(ZNArena *a){return a?ZN_ALLOCATOR_OK:ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;}
static void *native_alloc(ZNArena *a,size_t n){return zn_malloc(a,n);}
static void *native_realloc(ZNArena *a,void *p,size_t n){return zn_realloc(a,p,n);}
static int native_free(ZNArena *a,void *p){return zn_free(a,p);}
static int native_stats(ZNArena *a,ZNArenaStats *s){return zn_arena_get_stats(a,s);}
static void native_detach(ZNArena *a){(void)a;}
const ZNRuntimeAdapterV1 *zn_runtime_adapter_native_v1(void){
 static const ZNRuntimeAdapterV1 d={.abi_version=ZN_RUNTIME_ADAPTER_ABI_VERSION,.struct_size=sizeof(ZNRuntimeAdapterV1),
 .runtime_id="native-c",.minimum_runtime_version=1,.maximum_runtime_version=UINT32_MAX,
 .capabilities=ZN_RUNTIME_ADAPTER_CAP_ALLOCATE|ZN_RUNTIME_ADAPTER_CAP_REALLOCATE|ZN_RUNTIME_ADAPTER_CAP_TELEMETRY,
 .arena_attach=native_attach,.allocate=native_alloc,.reallocate=native_realloc,.deallocate=native_free,.get_stats=native_stats,.arena_detach=native_detach};return &d;
}
int zn_allocator_register_runtime_adapter(ZNAllocator *a,const ZNRuntimeAdapterV1 *d){
 if(!a||!d||!d->runtime_id||!d->runtime_id[0]||d->abi_version!=ZN_RUNTIME_ADAPTER_ABI_VERSION||
    d->struct_size<sizeof(*d)||!d->allocate||!d->deallocate)return ZN_ALLOCATOR_ERROR_ABI_MISMATCH;
 ZNAdapterNode *n=calloc(1,sizeof(*n));if(!n)return ZN_ALLOCATOR_ERROR_OUT_OF_MEMORY;n->id=copy_string(d->runtime_id);
 if(!n->id){free(n);return ZN_ALLOCATOR_ERROR_INVALID_ARGUMENT;}n->abi=*d;n->abi.runtime_id=n->id;pthread_mutex_lock(&a->lock);
 for(ZNAdapterNode *e=a->adapters;e;e=e->next)if(!strcmp(e->id,n->id)){pthread_mutex_unlock(&a->lock);free(n->id);free(n);return ZN_ALLOCATOR_ERROR_DUPLICATE;}
 n->next=a->adapters;a->adapters=n;pthread_mutex_unlock(&a->lock);return ZN_ALLOCATOR_OK;
}
const ZNRuntimeAdapterV1 *zn_allocator_find_runtime_adapter(ZNAllocator *a,const char *id){
 if(!a||!id)return NULL;pthread_mutex_lock(&a->lock);const ZNRuntimeAdapterV1 *d=NULL;
 for(ZNAdapterNode *n=a->adapters;n;n=n->next)if(!strcmp(n->id,id)){d=&n->abi;break;}
 pthread_mutex_unlock(&a->lock);return d;
}
