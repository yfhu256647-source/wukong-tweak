// HuijingAdBlocker.m v3
// 悟空影视激励广告跳过 tweak（纯 ObjC runtime，零越狱依赖）
// 直接注入 Runner Mach-O（LC_LOAD_DYLIB），带屏幕诊断标签，便于定位通道/方法

#import <Flutter/Flutter.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>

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
            gDiagLabel = [[UILabel alloc] initWithFrame:CGRectMake(6, 50, 355, 88)];
            gDiagLabel.numberOfLines = 5;
            gDiagLabel.font = [UIFont fontWithName:@"Menlo" size:9];
            gDiagLabel.textColor = [UIColor whiteColor];
            gDiagLabel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.72];
            gDiagLabel.layer.cornerRadius = 4;
            gDiagLabel.clipsToBounds = YES;
            gDiagLabel.tag = 0x484A33;
            [win addSubview:gDiagLabel];
        }
        NSMutableArray *lines = [NSMutableArray arrayWithArray:[gDiagLabel.text componentsSeparatedByString:@"\n"]];
        [lines addObject:msg];
        while (lines.count > 5) [lines removeObjectAtIndex:0];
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
        @"success": @YES
    };
}

static void emitAdEvents(NSDictionary *reward) {
    NSArray *channels;
    NSArray *sinks;
    @synchronized (gAdChannels) { channels = [gAdChannels copy]; }
    @synchronized (gEventSinks) { sinks = [gEventSinks copy]; }
    for (NSString *ev in @[@"onAdReward", @"onAdSucceed", @"onAdExposure", @"onAdClose"]) {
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
        // 所有 com.huijingads 调用都直接回奖励字典，避免 Dart 侧 await 卡住
        if (result) result(reward);
        emitAdEvents(reward);
    };
    if (origSetHandler) origSetHandler(self, _cmd, hooked);
}

// 截获 FlutterEventChannel 的 eventSink
typedef FlutterError *(*OnListenIMP)(id, SEL, id, FlutterEventSink);
static OnListenIMP origOnListen = NULL;
static IMP hookedOnListen = NULL;

static FlutterError *hooks_onListen(id handler, SEL _cmd, id args, FlutterEventSink sink) {
    if (sink) {
        @synchronized (gEventSinks) {
            if (![gEventSinks containsObject:sink]) [gEventSinks addObject:sink];
        }
    }
    if (origOnListen) return origOnListen(handler, _cmd, args, sink);
    return nil;
}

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
                hookedOnListen = imp_implementationWithBlock(^(id h, id a, FlutterEventSink s) {
                    if (s) {
                        FlutterEventSink copySink = [s copy];
                        @synchronized (gEventSinks) {
                            if (![gEventSinks containsObject:copySink]) [gEventSinks addObject:copySink];
                        }
                    }
                    return origOnListen ? origOnListen(h, ls, a, s) : nil;
                });
                class_replaceMethod(hc, ls, hookedOnListen, method_getTypeEncoding(lm));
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
    diag(@"HJBlocker v3 READY");
}

__attribute__((constructor)) static void huijing_ad_blocker_init(void) {
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
    if (![bundleId isEqualToString:@"com.xdasda.jiamubao"]) return;
    gAdChannels = [NSMutableArray array];
    gEventSinks = [NSMutableArray array];
    install_hooks();
    // 兜底：Flutter 类若晚于本 dylib 注册，延迟重试
    for (int delay = 1; delay <= 3; delay++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ install_hooks(); });
    }
}
