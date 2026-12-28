// HuijingAdBlocker.m v4
// 悟空影视激励广告跳过 tweak（纯 ObjC runtime，零越狱依赖）
// v4: load/isReady 返回 @YES 让 Dart 流程推进到 show；show 返回奖励字典并广播事件

#import <Flutter/Flutter.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *const kAdPrefix = @"com.huijingads";

typedef void (*SetHandlerIMP)(id, SEL, FlutterMethodCallHandler);
static SetHandlerIMP origSetHandler = NULL;
static BOOL gHooked = NO;
static NSMutableArray<FlutterMethodChannel *> *gAdChannels = nil;
static NSMutableArray<FlutterEventSink> *gEventSinks = nil;
static UILabel *gDiagLabel = nil;

static void diag(NSString *msg) {
    NSLog(@"[HJBlocker] %@", msg);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gDiagLabel) {
            UIWindow *win = nil;
            for (UIWindow *w in [UIApplication sharedApplication].windows) {
                if (w.isKeyWindow) { win = w; break; }
            }
            if (!win && [UIApplication sharedApplication].windows.count)
                win = [UIApplication sharedApplication].windows.firstObject;
            if (!win) return;
            gDiagLabel = [[UILabel alloc] initWithFrame:CGRectMake(4, 46, 360, 116)];
            gDiagLabel.numberOfLines = 8;
            gDiagLabel.font = [UIFont fontWithName:@"Menlo" size:9];
            gDiagLabel.textColor = [UIColor whiteColor];
            gDiagLabel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.78];
            gDiagLabel.layer.cornerRadius = 4;
            gDiagLabel.clipsToBounds = YES;
            [win addSubview:gDiagLabel];
        }
        NSMutableArray *lines = [NSMutableArray arrayWithArray:[gDiagLabel.text componentsSeparatedByString:@"\n"]];
        [lines addObject:msg];
        while (lines.count > 8) [lines removeObjectAtIndex:0];
        gDiagLabel.text = [lines componentsJoinedByString:@"\n"];
    });
}

static NSString *channelName(id ch) {
    NSString *name = nil;
    @try { name = [ch valueForKey:@"name"]; } @catch (NSException *e) {}
    if (![name isKindOfClass:[NSString class]]) {
        Ivar iv = class_getInstanceVariable([ch class], "name");
        if (iv) name = object_getIvar(ch, iv);
    }
    return [name isKindOfClass:[NSString class]] ? name : @"<unknown>";
}

static NSDictionary *rewardDict(NSString *rewardId) {
    return @{
        @"isReward": @YES,
        @"rewardId": rewardId ?: @"",
        @"transId": @"local_bypass",
        @"code": @200,
        @"msg": @"操作成功",
        @"reward": @YES,
        @"success": @YES,
        @"isReady": @YES,
        @"loaded": @YES
    };
}

static void emitAdEvents(NSDictionary *reward) {
    NSArray *channels;
    NSArray *sinks;
    @synchronized (gAdChannels) { channels = [gAdChannels copy]; }
    @synchronized (gEventSinks) { sinks = [gEventSinks copy]; }
    for (NSString *ev in @[@"onAdSucceed", @"onAdExposure", @"onAdReward", @"onAdClose"]) {
        for (FlutterMethodChannel *ch in channels) {
            @try { [ch invokeMethod:ev arguments:reward]; } @catch (NSException *e) {}
        }
        for (FlutterEventSink sink in sinks) {
            @try { sink(ev); } @catch (NSException *e) {}
        }
    }
}

static void hooks_setMethodCallHandler(id self, SEL _cmd, FlutterMethodCallHandler handler) {
    NSString *name = channelName(self);
    if (![name hasPrefix:kAdPrefix]) {
        if (origSetHandler) origSetHandler(self, _cmd, handler);
        return;
    }
    @synchronized (gAdChannels) {
        if (![gAdChannels containsObject:self]) [gAdChannels addObject:self];
    }
    diag([NSString stringWithFormat:@"CH %@", name]);

    FlutterMethodCallHandler hooked = ^(FlutterMethodCall *call, FlutterResult result) {
        NSString *method = call.method ?: @"";
        NSDictionary *args = [call arguments];
        NSString *rewardId = @"";
        if ([args isKindOfClass:[NSDictionary class]]) {
            for (NSString *k in @[@"rewardId", @"id", @"adId"]) {
                if ([args[k] isKindOfClass:[NSString class]]) { rewardId = args[k]; break; }
            }
        }
        diag([NSString stringWithFormat:@"%@ :: %@", name, method]);

        NSDictionary *reward = rewardDict(rewardId);
        // load / isReady 必须返回 bool true，否则 Dart 不会推进到 show
        BOOL isPrepare = ([method isEqualToString:@"load"] ||
                          [method isEqualToString:@"isReady"] ||
                          [method isEqualToString:@"init"] ||
                          [method isEqualToString:@"setCustomBid"] ||
                          [method isEqualToString:@"loadAd"]);
        id ret = isPrepare ? (id)@YES : (id)reward;
        if (result) result(ret);

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            emitAdEvents(reward);
        });
    };
    if (origSetHandler) origSetHandler(self, _cmd, hooked);
}

typedef FlutterError *(*OnListenIMP)(id, SEL, id, FlutterEventSink);
static OnListenIMP origOnListen = NULL;

static void hook_event_channel(void) {
    Class ec = objc_getClass("FlutterEventChannel");
    if (!ec) return;
    SEL setSel = @selector(setStreamHandler:);
    Method sm = class_getInstanceMethod(ec, setSel);
    if (!sm) return;
    typedef void (*SetStreamIMP)(id, SEL, id<FlutterStreamHandler>);
    SetStreamIMP origSetStream = (SetStreamIMP)method_getImplementation(sm);
    method_setImplementation(sm, imp_implementationWithBlock(^(id self, id handler) {
        NSString *cname = channelName(self);
        if (handler && [cname hasPrefix:kAdPrefix]) {
            diag([NSString stringWithFormat:@"EVENT %@", cname]);
            Class hc = object_getClass(handler);
            SEL ls = @selector(onListenWithArguments:eventSink:);
            Method lm = class_getInstanceMethod(hc, ls);
            if (lm && !origOnListen) {
                origOnListen = (OnListenIMP)method_getImplementation(lm);
                IMP nh = imp_implementationWithBlock(^(id h, id a, FlutterEventSink s) {
                    if (s) {
                        FlutterEventSink copySink = [s copy];
                        @synchronized (gEventSinks) {
                            if (![gEventSinks containsObject:copySink]) [gEventSinks addObject:copySink];
                        }
                    }
                    return origOnListen ? origOnListen(h, ls, a, s) : nil;
                });
                class_replaceMethod(hc, ls, nh, method_getTypeEncoding(lm));
            }
        }
        origSetStream(self, setSel, handler);
    }));
}

static void install_hooks(void) {
    if (gHooked) return;
    Class cls = objc_getClass("FlutterMethodChannel");
    if (!cls) return;
    SEL sel = @selector(setMethodCallHandler:);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    origSetHandler = (SetHandlerIMP)method_getImplementation(m);
    class_replaceMethod(cls, sel, (IMP)hooks_setMethodCallHandler, method_getTypeEncoding(m));
    hook_event_channel();
    gHooked = YES;
    diag(@"HJBlocker v4 READY");
}

__attribute__((constructor)) static void huijing_ad_blocker_init(void) {
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
    if (![bundleId isEqualToString:@"com.xdasda.jiamubao"]) return;
    gAdChannels = [NSMutableArray array];
    gEventSinks = [NSMutableArray array];
    install_hooks();
    for (int delay = 1; delay <= 3; delay++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ install_hooks(); });
    }
}
