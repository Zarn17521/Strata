#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <objc/runtime.h>
#import <atomic>
#import <os/proc.h>
#import <TargetConditionals.h>
#import "../Vendor/MetalFG/Headers/MetalFGWarper.h"

// Explicit guest-only entry point. This library has no injection constructor.
static thread_local bool internalDrawable = false;
static IMP originalNext;
static NSMutableDictionary<NSString *, NSValue *> *presentIMPs;
static NSLock *hookLock;

static thread_local bool forwardingPresent = false;
struct PresentForward { bool previous; PresentForward(): previous(forwardingPresent) { forwardingPresent = true; } ~PresentForward() { forwardingPresent = previous; } };
// The game's most recent committed command buffer: used when a game presents its drawable directly
// ([drawable present]) instead of through -[MTLCommandBuffer presentDrawable:] (MoltenVK / Metal 4 style).
// Metal 4 completion comes from the explicit guest bridge, not a guessed buffer.
static void StrataPresentDirect(id<CAMetalDrawable> drawable) { PresentForward guard; [drawable present]; }
static void StrataOnCompleted(id<MTLCommandBuffer> buffer, BOOL committed, void (^block)(id<MTLCommandBuffer>)) {
    if (!committed) { [buffer addCompletedHandler:block]; return; }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{ [buffer waitUntilCompleted]; block(buffer); });
}
static NSString *hookKey(Class cls, SEL sel) { return [NSString stringWithFormat:@"%p:%s", cls, sel_getName(sel)]; }

@class StrataFGEngine;
static StrataFGEngine *engine;
static void installPresentHooks(Class cls);

@interface StrataFGEngine : NSObject {
    dispatch_queue_t _queue;
    dispatch_semaphore_t _gate;
    MetalFGWarper *_warper;
    __weak CAMetalLayer *_layer;
    BOOL _benchmark;
    NSInteger _multiplier;   // requested 2, 3 or 4
    std::atomic<NSInteger> _effective;    // after the display cap
    std::atomic<bool> _metalReady;
    std::atomic<bool> _disabled;
    std::atomic<bool> _pressure;
    std::atomic<bool> _adaptive;
    std::atomic<double> _pauseUntil;
    std::atomic<double> _lastArrival;
    std::atomic<double> _arrivalInterval;
    std::atomic<uint64_t> _bypassEpoch;
    uint64_t _reservedEpoch;
    std::atomic<bool> _metal4Reserved;
    std::atomic<bool> _resetHistory;
    std::atomic<uint64_t> _metal4Native;
    double _interval, _lastNative, _started;
    std::atomic<uint64_t> _native, _generated, _presented, _fallback;
    UILabel *_hud;
    NSURL *_report;
    NSInteger _displayMax;
    NSMapTable<CAMetalLayer *, NSDictionary *> *_surfaceFailures;
}
@property (atomic, copy) NSString *status;
@property (atomic, copy) NSDictionary *surfaceError;
@property (atomic, copy) NSString *skipReason;   // why the last native frame was not used for generation
- (instancetype)initWithConfig:(NSDictionary *)config report:(NSURL *)report;
- (void)prepare:(CAMetalLayer *)layer;
- (BOOL)intercept:(id<CAMetalDrawable>)drawable command:(id<MTLCommandBuffer>)buffer;
- (BOOL)intercept:(id<CAMetalDrawable>)drawable command:(id<MTLCommandBuffer>)buffer committed:(BOOL)committed;
- (void)observePresented:(id<CAMetalDrawable>)drawable;
- (void)report;
- (BOOL)hasMetal;
- (void)refreshPressure;
- (BOOL)reserveMetal4:(id<CAMetalDrawable>)drawable;
- (void)completeMetal4:(id<CAMetalDrawable>)drawable success:(BOOL)success;
- (void)noteMetal4Native:(BOOL)success;
- (void)consumeCompleted:(id<CAMetalDrawable>)drawable;
- (void)noteArrival;
@end

@implementation StrataFGEngine
- (instancetype)initWithConfig:(NSDictionary *)config report:(NSURL *)report {
    if ((self = [super init])) {
        _benchmark = [config[@"mode"] isEqual:@"benchmark"];
        _multiplier = [config[@"mode"] isEqual:@"4x"] ? 4 : [config[@"mode"] isEqual:@"3x"] ? 3 : 2;
        _effective = _multiplier;
        _disabled=[config[@"mode"] isEqual:@"off"]; _metalReady=false; _pressure=false; _pauseUntil=0; _lastArrival=0;
        _arrivalInterval=1.0/30.0; _bypassEpoch=0; _metal4Native=0; _metal4Reserved=false; _resetHistory=false; _reservedEpoch=0;
        _native=0; _generated=0; _presented=0; _fallback=0;
        _adaptive = ![config[@"adaptive"] isEqual:@"0"];
        NSInteger hint = [config[@"sourceFPS"] integerValue];
        if (hint >= 15 && hint <= 120) _arrivalInterval = 1.0 / hint;
        _queue = dispatch_queue_create("Strata.FrameGeneration", DISPATCH_QUEUE_SERIAL);
        _gate = dispatch_semaphore_create(1); _interval = 1.0 / 60; _started = CACurrentMediaTime();
        _surfaceFailures = [NSMapTable weakToStrongObjectsMapTable];
        _report = report; self.status = _disabled ? @"Frame Generation disabled — native presentation telemetry only" : @"Waiting for a compatible Metal surface";
        if (_disabled) _effective = 1;
        _displayMax = MAX(1, UIScreen.mainScreen.maximumFramesPerSecond);
        __weak StrataFGEngine *weak = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) { [weak refreshPressure]; [weak report]; }];
            [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidReceiveMemoryWarningNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *n) {
                StrataFGEngine *owner=weak; if (!owner) return;
                owner->_pauseUntil=CACurrentMediaTime()+12;
                [owner refreshPressure];
            }];
        });
    }
    return self;
}
- (void)refreshPressure {
    size_t avail=os_proc_available_memory();
    NSProcessInfoThermalState thermal=NSProcessInfo.processInfo.thermalState;
    BOOL hard=thermal==NSProcessInfoThermalStateCritical || (avail>0 && avail<256ULL*1024*1024) || CACurrentMediaTime()<_pauseUntil.load();
    BOOL soft=_adaptive.load() && (thermal>=NSProcessInfoThermalStateSerious || (avail>0 && avail<(_pressure.load()?640ULL:384ULL)*1024*1024));
    _pressure=hard||soft;
    if (_pressure.load() && !dispatch_semaphore_wait(_gate,DISPATCH_TIME_NOW)) {
        _warper=nil; _metalReady=false; _effective=1;
        self.status=@"RAM/thermal protection — native rendering";
        dispatch_semaphore_signal(_gate);
    }
}
- (void)noteArrival {
    double now=CACurrentMediaTime(), last=_lastArrival.exchange(now), dt=now-last;
    if (last>0 && dt>.006 && dt<.20) _arrivalInterval=.80*_arrivalInterval.load()+.20*dt;
    else if(last>0 && dt>=.20) { _arrivalInterval=1.0/30.0; _resetHistory=true; }
}
- (void)prepare:(CAMetalLayer *)layer {
    if (_disabled || _pressure.load() || !layer.device || layer.framebufferOnly || layer.drawableSize.width < 250 || layer.drawableSize.height < 150) return;
    if (dispatch_semaphore_wait(_gate, DISPATCH_TIME_NOW)) return;
    NSString *signature = [NSString stringWithFormat:@"%lu:%.0fx%.0f:%p", (unsigned long)layer.pixelFormat, layer.drawableSize.width, layer.drawableSize.height, layer.device];
    NSDictionary *previous = [_surfaceFailures objectForKey:layer];
    if (![previous[@"surfaceSignature"] isEqual:signature]) previous = nil;
    NSInteger attempts = [previous[@"attempts"] integerValue];
    if (attempts >= 3 || [previous[@"retryAfter"] doubleValue] > CACurrentMediaTime()) { dispatch_semaphore_signal(_gate); return; }
    NSString *stage = @"initializing optical-flow shaders";
    @try {
        if (!_warper || _layer != layer || _warper.pixelFormat != layer.pixelFormat) {
            MetalFGWarper *candidate = [[MetalFGWarper alloc] initWithDevice:layer.device pixelFormat:layer.pixelFormat];
            if (!candidate.isReady) @throw [NSException exceptionWithName:@"StrataShaderInitialization" reason:@"Metal did not create a ready optical-flow pipeline" userInfo:nil];
            stage = @"configuring optical-flow parameters";
            candidate.motionScale = 0.5; candidate.disocclusionThreshold = 0.18; candidate.uiSensitivity = 0.035; candidate.motionDeadzone = 0.0003; candidate.benchmarkOnly = _benchmark;
            _warper = candidate; _layer = layer; _metalReady = true;
            [_surfaceFailures removeObjectForKey:layer];
            // The cadence hint seeds FG estimation; the game's own pacing remains untouched.
            self.status = _benchmark ? @"Uncapped offscreen 2× benchmark" : [NSString stringWithFormat:@"%ld× interpolation active", (long)_multiplier];
        }
    } @catch (NSException *exception) {
        NSString *reason = exception.reason ?: @"No reason supplied";
        if (reason.length > 768) reason = [reason substringToIndex:768];
        NSDictionary *failure = @{@"exception":exception.name ?: @"Unknown", @"reason":reason, @"stage":stage,
            @"layerClass":NSStringFromClass(layer.class), @"pixelFormat":@(layer.pixelFormat),
            @"width":@(layer.drawableSize.width), @"height":@(layer.drawableSize.height),
            @"surfaceSignature":signature, @"attempts":@(attempts + 1), @"retryAfter":@(CACurrentMediaTime() + 5),
            @"sampledAt":@(NSDate.date.timeIntervalSince1970)};
        [_surfaceFailures setObject:failure forKey:layer]; self.surfaceError = failure;
        self.status = [NSString stringWithFormat:@"Metal setup failed (%ld/3): %@ — %@. Native rendering retained; other surfaces can still initialize.", (long)(attempts + 1), exception.name, reason];
        NSLog(@"[StrataFG] Surface error: %@", failure);
    }
    dispatch_semaphore_signal(_gate);
}
- (BOOL)hasMetal { return _metalReady.load() && !_disabled.load() && !_pressure.load(); }
- (void)observePresented:(id<CAMetalDrawable>)drawable {
#if !TARGET_OS_SIMULATOR
    if ([drawable respondsToSelector:@selector(addPresentedHandler:)]) {
        [drawable addPresentedHandler:^(id<MTLDrawable> shown) { if (shown.presentedTime > 0) self->_presented.fetch_add(1); }];
    }
#endif
}
- (BOOL)intercept:(id<CAMetalDrawable>)drawable command:(id<MTLCommandBuffer>)buffer { return [self intercept:drawable command:buffer committed:NO]; }
- (BOOL)intercept:(id<CAMetalDrawable>)drawable command:(id<MTLCommandBuffer>)buffer committed:(BOOL)committed {
    if (!drawable || !buffer || [buffer.label hasPrefix:@"com.metalfg."]) return NO;
    [self observePresented:drawable];
    [self noteArrival];
    if (dispatch_semaphore_wait(_gate,DISPATCH_TIME_NOW)) {
        _bypassEpoch.fetch_add(1); _resetHistory=true; _fallback.fetch_add(1);
        StrataOnCompleted(buffer,committed,^(id<MTLCommandBuffer> cb){ if(cb.status==MTLCommandBufferStatusCompleted) self->_native.fetch_add(1); });
        return NO;
    }
    if (_disabled || _pressure.load() || !_warper.isReady || drawable.layer!=_layer || drawable.texture.framebufferOnly) {
        self.skipReason=@"Surface not ready or protection active";
        dispatch_semaphore_signal(_gate); _fallback.fetch_add(1);
        StrataOnCompleted(buffer,committed,^(id<MTLCommandBuffer> cb){ if(cb.status==MTLCommandBufferStatusCompleted) self->_native.fetch_add(1); });
        return NO;
    }
    self.skipReason=nil;
    _reservedEpoch=_bypassEpoch.load();
    StrataOnCompleted(buffer,committed,^(id<MTLCommandBuffer> cb){
        if(cb.status!=MTLCommandBufferStatusCompleted){ dispatch_semaphore_signal(self->_gate); return; }
        self->_native.fetch_add(1);
        dispatch_async(self->_queue,^{ [self consumeCompleted:drawable]; });
    });
    return !_benchmark;
}
// Explicit Metal 4 producer contract: reserve before commit, complete only
// after that exact commit's feedback and after the producer signals its drawable.
- (BOOL)reserveMetal4:(id<CAMetalDrawable>)drawable {
    if (!drawable || _benchmark) return NO;
    [self noteArrival];
    [self prepare:drawable.layer];
    if (dispatch_semaphore_wait(_gate,DISPATCH_TIME_NOW)) { _bypassEpoch.fetch_add(1); _resetHistory=true; _fallback.fetch_add(1); return NO; }
    if (_disabled || _pressure.load() || !_warper.isReady || drawable.layer!=_layer || drawable.texture.framebufferOnly) {
        dispatch_semaphore_signal(_gate); _fallback.fetch_add(1); return NO;
    }
    // Require a useful cadence and headroom before taking over presentation.
    if (_arrivalInterval.load()*_displayMax<1.80) { _resetHistory=true; _effective=1; self.status=@"Metal 4 native cadence near display limit"; dispatch_semaphore_signal(_gate); return NO; }
    _metal4Reserved=true; _reservedEpoch=_bypassEpoch.load();
    [self observePresented:drawable];
    self.skipReason=nil;
    return YES;
}
- (void)noteMetal4Native:(BOOL)success {
    if(success){ _native.fetch_add(1); _metal4Native.fetch_add(1); }
}
- (void)completeMetal4:(id<CAMetalDrawable>)drawable success:(BOOL)success {
    // The producer guarantees exactly one callback for every accepted reserve.
    dispatch_async(_queue,^{
        if (!self->_metal4Reserved.exchange(false)) return;
        if (!success) { self->_disabled=true; self.status=@"Metal 4 producer GPU error; future frames use native"; dispatch_semaphore_signal(self->_gate); return; }
        [self noteMetal4Native:YES];
        [self consumeCompleted:drawable];
    });
}
- (void)consumeCompleted:(id<CAMetalDrawable>)drawable {
    @autoreleasepool {
        uint64_t epoch=_reservedEpoch;
        if(epoch!=_bypassEpoch.load()) { _resetHistory=true; _fallback.fetch_add(1); dispatch_semaphore_signal(_gate); return; }
        _interval=_arrivalInterval.load();
        NSInteger fit=(NSInteger)floor(_interval*_displayMax+.20);
        // A16/60Hz path deliberately uses at most 2x; 3x/4x remain capped
        // to 2x in this validation build, avoiding unverified extra phases.
        NSInteger effective=_benchmark?2:MIN(2,MIN(_multiplier,fit));
        if (_pressure.load() || _disabled.load() || (!_benchmark && effective<2)) {
            _resetHistory=true; _effective=1; self.status=@"Native rendering — cadence or resource protection";
            if (!_benchmark) StrataPresentDirect(drawable);
            _fallback.fetch_add(1); dispatch_semaphore_signal(_gate); return;
        }
        if (_resetHistory.exchange(false)) [_warper resetInterpolationHistory];
        _effective=effective;
        self.status=_benchmark?@"Offscreen 2x benchmark":@"2x optical flow — waiting for measured presentation";
        _warper.interpolationPhase=.5f;
        _warper.presentationDuration=_benchmark?0:1.0/_displayMax;
        __weak StrataFGEngine *weak=self;
        _warper.frameCompleted=^(BOOL made,BOOL success){
            StrataFGEngine *owner=weak; if(!owner)return;
            (void)drawable.texture;
            if(made&&success)owner->_generated.fetch_add(1);
            dispatch_async(owner->_queue,^{
                owner->_warper.frameCompleted=nil;
                if(!success){owner->_disabled=true;owner.status=@"FG GPU error — future frames use native";}
                if(owner->_benchmark||!made||!success||epoch!=owner->_bypassEpoch.load()) {dispatch_semaphore_signal(owner->_gate);return;}
                // The first interpolated drawable already has a one-refresh minimum
                // presentation duration. Queue the real frame immediately, rather
                // than sleeping an extra refresh and missing the next scanout slot.
                id<CAMetalDrawable> next=nil;
                @try {
                    internalDrawable=true;
                    next=[owner->_layer nextDrawable];
                    internalDrawable=false;
                    if(next && epoch==owner->_bypassEpoch.load()) {
                        [owner observePresented:next];
                        if(![owner->_warper presentCachedNativeFrameToDrawable:next]) {owner->_fallback.fetch_add(1);owner.status=@"Cached native frame unavailable";}
                    } else owner->_fallback.fetch_add(1);
                } @catch(NSException *exception) {internalDrawable=false;owner->_disabled=true;owner.status=@"Drawable acquisition failed; native fallback";}
                dispatch_semaphore_signal(owner->_gate);
            });
        };
        @try {
            [_warper processAndInterpolateNativeDrawable:drawable];
            if(!_warper.lastFrameSubmitted) {
                _warper.frameCompleted=nil; _disabled=true; self.status=@"FG allocation failed; native fallback";
                if(!_benchmark)StrataPresentDirect(drawable);
                dispatch_semaphore_signal(_gate);
            }
        } @catch(NSException *exception) {
            _warper.frameCompleted=nil; _disabled=true; self.status=@"FG submission failed; native fallback";
            if(!_benchmark && !_warper.lastFrameSubmitted)StrataPresentDirect(drawable);
            dispatch_semaphore_signal(_gate);
        }
    }
}

- (void)report {
    double elapsed = MAX(0.001, CACurrentMediaTime() - _started);
    double native = _native.exchange(0) / elapsed, generated = _generated.exchange(0) / elapsed, shown = _presented.exchange(0) / elapsed;
    _started = CACurrentMediaTime();
    NSDictionary *data = @{@"schema":@1, @"pid":@(getpid()), @"sampledAt":@(NSDate.date.timeIntervalSince1970), @"nativeGPUFPS":@(native), @"generatedGPUFPS":@(generated), @"computedFPS":@(native + generated), @"presentedFPS":@(shown), @"displayMaximumHz":@(_displayMax), @"benchmark":@(_benchmark), @"status":self.status ?: @"Starting", @"skipReason":self.skipReason ?: @"", @"fallbackFrames":@(_fallback.load()), @"surfaceError":self.surfaceError ?: @{}, @"revision":@58, @"multiplier":@(_multiplier), @"effectiveMultiplier":@(_effective.load()), @"metal4CompletedTotal":@(_metal4Native.load()), @"protectionActive":@(_pressure.load())};
    NSData *json = [NSJSONSerialization dataWithJSONObject:data options:NSJSONWritingPrettyPrinted error:nil];
    [json writeToURL:_report options:NSDataWritingAtomic error:nil];
    UIWindow *window = nil;
    for (UIWindowScene *scene in UIApplication.sharedApplication.connectedScenes) if ([scene isKindOfClass:UIWindowScene.class]) for (UIWindow *candidate in scene.windows) if (candidate.isKeyWindow) window = candidate;
    // Controller-only full view suppresses the overlay, not FG or JSON reports.
    if (window && [objc_getAssociatedObject(window,NSSelectorFromString(@"znEdgeToEdgeControllerOnly")) boolValue]) {
        [_hud removeFromSuperview];
        _hud=nil;
        return;
    }
    if (window && (_metalReady.load() || _pressure.load() || _metal4Native.load()>0)) {
        if (!_hud) { _hud = [[UILabel alloc] initWithFrame:CGRectMake(12, 54, 330, 66)]; _hud.numberOfLines = 3; _hud.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium]; _hud.textColor = UIColor.whiteColor; _hud.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.7]; _hud.layer.cornerRadius = 10; _hud.clipsToBounds = YES; _hud.userInteractionEnabled = NO; }
        if (_hud.superview != window) [window addSubview:_hud];
        _hud.text = [NSString stringWithFormat:@" FG %ld× %@ | GPU %.0f + %.0f = %.0f\n Presented %.0f / %ld Hz\n %@", (long)(_benchmark ? 2 : _effective.load()), _benchmark ? @"BENCH" : @"", native, generated, native + generated, shown, (long)_displayMax, self.skipReason ? [@"Skipped: " stringByAppendingString:self.skipReason] : (self.status ?: @"Starting")];
    }
}
@end

static BOOL route(id object, id drawable) {
    return !forwardingPresent && engine && [drawable conformsToProtocol:@protocol(CAMetalDrawable)] && ![objc_getAssociatedObject(drawable, &kMetalFGIsSyntheticKey) boolValue] && [engine intercept:drawable command:object];
}
static BOOL routeDirect(id drawable) {
    if (forwardingPresent || !engine || [objc_getAssociatedObject(drawable, &kMetalFGIsSyntheticKey) boolValue]) return NO;
    // A direct present has no reliable legacy command-buffer association.
    // Count real presentation; only the explicit Metal 4 bridge may interpolate.
    if ([drawable conformsToProtocol:@protocol(CAMetalDrawable)]) [engine observePresented:drawable];
    engine.skipReason=@"Direct native presentation / explicit bridge not reserved";
    return NO;
}
static void installDrawableHooks(Class cls) {
    if (!cls) return;
    for (NSString *name in @[@"present", @"presentAtTime:", @"presentAfterMinimumDuration:"]) {
        SEL sel = NSSelectorFromString(name); [hookLock lock];
        if (presentIMPs[hookKey(cls, sel)]) { [hookLock unlock]; continue; }
        Method method = class_getInstanceMethod(cls, sel);
        if (!method) { [hookLock unlock]; continue; }
        IMP old = method_getImplementation(method), replacement;
        if ([name isEqualToString:@"present"]) replacement = imp_implementationWithBlock(^(id drawable) { if (!routeDirect(drawable)) { PresentForward guard; ((void(*)(id,SEL))old)(drawable, sel); } });
        else replacement = imp_implementationWithBlock(^(id drawable, CFTimeInterval time) { if (!routeDirect(drawable)) { PresentForward guard; ((void(*)(id,SEL,CFTimeInterval))old)(drawable, sel, time); } });
        presentIMPs[hookKey(cls, sel)] = [NSValue valueWithPointer:(const void *)old];
        if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(method))) method_setImplementation(class_getInstanceMethod(cls, sel), replacement);
        [hookLock unlock];
    }
}
static void installPresentHooks(Class cls) {
    if (!cls) return;
    SEL plain = @selector(presentDrawable:), timed = @selector(presentDrawable:atTime:), duration = @selector(presentDrawable:afterMinimumDuration:);
    for (NSString *name in @[@"presentDrawable:", @"presentDrawable:atTime:", @"presentDrawable:afterMinimumDuration:"]) {
        SEL sel = NSSelectorFromString(name); [hookLock lock];
        if (presentIMPs[hookKey(cls, sel)]) { [hookLock unlock]; continue; }
        Method method = class_getInstanceMethod(cls, sel);
        if (!method) { [hookLock unlock]; continue; }
        IMP old = method_getImplementation(method), replacement;
        if (sel == plain) replacement = imp_implementationWithBlock(^(id object, id drawable) { if (!route(object, drawable)) { PresentForward guard; ((void(*)(id,SEL,id))old)(object, plain, drawable); } });
        else if (sel == timed) replacement = imp_implementationWithBlock(^(id object, id drawable, CFTimeInterval time) { if (!route(object, drawable)) { PresentForward guard; ((void(*)(id,SEL,id,CFTimeInterval))old)(object, timed, drawable, time); } });
        else replacement = imp_implementationWithBlock(^(id object, id drawable, CFTimeInterval time) { if (!route(object, drawable)) { PresentForward guard; ((void(*)(id,SEL,id,CFTimeInterval))old)(object, duration, drawable, time); } });
        presentIMPs[hookKey(cls, sel)] = [NSValue valueWithPointer:(const void *)old];
        if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(method))) method_setImplementation(class_getInstanceMethod(cls, sel), replacement);
        [hookLock unlock];
    }
}

extern "C" __attribute__((visibility("default"))) void StrataFrameGenStart(NSDictionary *config, NSString *directory) {
    // Honor the per-guest mode supplied by the NxNative bridge. Unknown or
    // missing modes remain native-only; unsupported surfaces always fall back.
    if (engine) return;
    NSDictionary *requested = [config isKindOfClass:NSDictionary.class] ? config : @{};
    NSString *mode = [requested[@"mode"] isKindOfClass:NSString.class] ? requested[@"mode"] : @"off";
    NSSet *supportedModes = [NSSet setWithArray:@[@"off", @"2x", @"benchmark"]];
    NSMutableDictionary *effectiveConfig = [requested mutableCopy];
    if (![supportedModes containsObject:mode]) effectiveConfig[@"mode"] = @"off";
    if (!effectiveConfig[@"sourceFPS"]) effectiveConfig[@"sourceFPS"] = @"0";
    if (!effectiveConfig[@"adaptive"]) effectiveConfig[@"adaptive"] = @"1";
    hookLock = [NSLock new]; presentIMPs = [NSMutableDictionary new];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    engine = [[StrataFGEngine alloc] initWithConfig:effectiveConfig report:[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"latest.json"]]];
    Method next = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
    if (!next) return;
    originalNext = method_getImplementation(next);
    method_setImplementation(next, imp_implementationWithBlock(^id(CAMetalLayer *layer) {
        if (!internalDrawable && layer.device && layer.drawableSize.width >= 250 && layer.drawableSize.height >= 150) {
            if (!layer.framebufferOnly) [engine prepare:layer];
            static id<MTLDevice> hookedDevice;
            if (hookedDevice != layer.device) {
                hookedDevice = layer.device;
                id<MTLCommandQueue> probe = [layer.device newCommandQueue];
                installPresentHooks(object_getClass([probe commandBuffer]));
                installPresentHooks(object_getClass([probe commandBufferWithUnretainedReferences]));
                installPresentHooks(object_getClass([probe commandBufferWithDescriptor:[MTLCommandBufferDescriptor new]]));
            }
        }
        id drawable = ((id(*)(id,SEL))originalNext)(layer,@selector(nextDrawable));
        if (!internalDrawable && drawable) objc_setAssociatedObject(drawable, &kMetalFGIsSyntheticKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (drawable) { static Class hookedDrawable; if (object_getClass(drawable) != hookedDrawable) { hookedDrawable = object_getClass(drawable); installDrawableHooks(hookedDrawable); } }
        return drawable;
    }));
    [engine refreshPressure];
    [engine report];
}

// The paired NxNative patch resolves these symbols with dlsym. No guessed
// command-buffer relationship and no dependency on a private Metal 4 API.
extern "C" __attribute__((visibility("default"))) BOOL StrataFrameGenMetal4Reserve(id<CAMetalDrawable> drawable) { return engine && [engine reserveMetal4:drawable]; }
extern "C" __attribute__((visibility("default"))) void StrataFrameGenMetal4Complete(id<CAMetalDrawable> drawable, BOOL success) { if(engine)[engine completeMetal4:drawable success:success]; }
extern "C" __attribute__((visibility("default"))) void StrataFrameGenMetal4NativeCompleted(BOOL success) { if(engine)[engine noteMetal4Native:success]; }
