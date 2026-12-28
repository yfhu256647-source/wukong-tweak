// HuijingAdBlocker.m v6
// 悟空影视激励/插屏广告绕过（纯 ObjC runtime，零越狱依赖）
// v6 关键修复：v5 已能推进到 reward :: showAd，但事件只发到 setMethodCallHandler 注册的
//   通用通道；原生插件实际用带后缀的 com.huijingads/reward.<id> 通道向 Dart 推事件。
//   本版 hook FlutterMethodChannel 初始化，收集所有 com.huijingads* 通道（含带后缀的），
//   放行 load/isReady 给原生 SDK，仅拦 show* 直接回奖励并发送全套事件到全部广告通道。

#import <Flutter/Flutter.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *const kAdPrefix = @"com.huijingads";
static char kOrigHandlerKey;

typedef void (*SetHandlerIMP)(id, SEL, FlutterMethodCallHandler);
typedef void (*SetStreamIMP)(id, SEL, id);
typedef FlutterError *(*OnListenIMP)(id, SEL, id, FlutterEventSink);
typedef id (*InitChannelIMP)(id, SEL, NSString *, id, id);
typedef id (*InitChannelQueueIMP)(id, SEL, NSString *, id, id, id);

static SetHandlerIMP origSetHandler = NULL;
static SetStreamIMP origSetStream = NULL;
static OnListenIMP origOnListen = NULL;
static InitChannelIMP origInitChannel = NULL;
static InitChannelQueueIMP origInitChannelQueue = NULL;
static BOOL gHooked = NO;
static BOOL gEventHooked = NO;
static NSMutableArray<FlutterMethodChannel *> *gAdChannels = nil;
static NSMutableArray *gEventSinks = nil;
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
            gDiagLabel = [[UILabel alloc] initWithFrame:CGRectMake(4, 46, 380, 116)];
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

static void addAdChannel(id ch, NSString *name) {
    if (!ch || ![name hasPrefix:kAdPrefix]) return;
    @synchronized (gAdChannels) {
        if (![gAdChannels containsObject:ch]) {
            [gAdChannels addObject:ch];
            diag([NSString stringWithFormat:@"CH %@", name]);
        }
    }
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

static void emitOne(NSString *ev, NSDictionary *payload) {
    NSArray *channels;
    @synchronized (gAdChannels) { channels = [gAdChannels copy]; }
    NSArray *sinks;
    @synchronized (gEventSinks) { sinks = [gEventSinks copy]; }
    for (FlutterMethodChannel *ch in channels) {
        @try { [ch invokeMethod:ev arguments:payload]; } @catch (NSException *e) {}
    }
    for (id sink in sinks) {
        @try {
            FlutterEventSink s = (FlutterEventSink)sink;
            s(payload);
        } @catch (NSException *e) {}
    }
}

static void emitAdEvents(NSDictionary *reward) {
    // 先关键奖励/关闭事件，再辅助事件；isReward 同时覆盖 bool / int / 字符串三种编码
    for (NSString *ev in @[@"onAdReward", @"onAdClose"]) {
        for (id rv in @[@YES, @1, @"1", @"true"]) {
            NSMutableDictionary *payload = [reward mutableCopy];
            payload[@"event"] = ev;
            payload[@"isReward"] = rv;
            payload[@"reward"] = rv;
            payload[@"success"] = rv;
            emitOne(ev, payload);
        }
    }
    for (NSString *ev in @[@"onAdSucceed", @"onAdExposure"]) {
        NSMutableDictionary *payload = [reward mutableCopy];
        payload[@"event"] = ev;
        payload[@"isReward"] = @YES;
        emitOne(ev, payload);
    }
}

static id hooks_initWithName(id self, SEL _cmd, NSString *name, id messenger, id codec) {
    id ch = origInitChannel ? origInitChannel(self, _cmd, name, messenger, codec) : nil;
    addAdChannel(ch, name);
    return ch;
}

static id hooks_initWithNameQueue(id self, SEL _cmd, NSString *name, id messenger, id codec, id queue) {
    id ch = origInitChannelQueue ? origInitChannelQueue(self, _cmd, name, messenger, codec, queue) : nil;
    addAdChannel(ch, name);
    return ch;
}

static void hooks_setMethodCallHandler(id self, SEL _cmd, FlutterMethodCallHandler handler) {
    NSString *name = channelName(self);
    if (![name hasPrefix:kAdPrefix]) {
        if (origSetHandler) origSetHandler(self, _cmd, handler);
        return;
    }
    addAdChannel(self, name);
    objc_setAssociatedObject(self, &kOrigHandlerKey, handler, OBJC_ASSOCIATION_COPY_NONATOMIC);

    BOOL isRewardChannel = [name containsString:@"reward"];
    FlutterMethodCallHandler hooked = ^(FlutterMethodCall *call, FlutterResult result) {
        NSString *method = call.method ?: @"";
        NSDictionary *args = [call arguments];
        // 保留原始参数，完整记录类型和内容
        NSString *argType = @"nil";
        if ([args isKindOfClass:[NSDictionary class]]) argType = @"dict";
        else if ([args isKindOfClass:[NSArray class]]) argType = @"array";
        else if ([args isKindOfClass:[NSString class]]) argType = @"string";
        else if ([args isKindOfClass:[NSNumber class]]) argType = @"number";
        else if (args) argType = NSStringFromClass([args class]);
        diag([NSString stringWithFormat:@"%@ :: %@ argType=%@", name, method, argType]);
        if ([args isKindOfClass:[NSDictionary class]]) {
            diag([NSString stringWithFormat:@"keys=%@", [[args allKeys] componentsJoinedByString:@","]]);
            for (NSString *k in args) {
                diag([NSString stringWithFormat:@"  %@=%@", k, args[k]]);
            }
        } else if (args) {
            diag([NSString stringWithFormat:@"arg=%@", args]);
        }

        NSString *rewardId = @"";
        if ([args isKindOfClass:[NSDictionary class]]) {
            for (NSString *k in @[@"rewardId", @"id", @"adId", @"posId", @"placementId", @"unitId"]) {
                id v = args[k];
                if ([v isKindOfClass:[NSString class]]) { rewardId = v; break; }
                if ([v isKindOfClass:[NSNumber class]]) { rewardId = [v stringValue]; break; }
            }
        } else if ([args isKindOfClass:[NSString class]]) {
            rewardId = args;
        } else if ([args isKindOfClass:[NSNumber class]]) {
            rewardId = [args stringValue];
        }

        BOOL isShow = ([method rangeOfString:@"show" options:NSCaseInsensitiveSearch].location != NSNotFound);
        BOOL isDestroy = ([method rangeOfString:@"destroy" options:NSCaseInsensitiveSearch].location != NSNotFound);
        diag([NSString stringWithFormat:@"%@ :: %@%@", name, method, isShow ? @" -> BLOCK" : (isDestroy ? @" -> DESTROY" : @"")]);

        if (isDestroy) {
            // destroy 正常执行，不挂起
            FlutterMethodCallHandler orig = objc_getAssociatedObject(self, &kOrigHandlerKey);
            if (orig) { orig(call, result); return; }
            if (result) result(nil);
            return;
        }

        if (!isShow) {
            // load / isReady / init 等放行原生 handler，让 SDK 真实加载
            FlutterMethodCallHandler orig = objc_getAssociatedObject(self, &kOrigHandlerKey);
            if (orig) { orig(call, result); return; }
            if (result) result(nil);
            return;
        }

        // showAd：保留原始参数，发送奖励事件
        NSMutableDictionary *reward = [NSMutableDictionary dictionaryWithDictionary:@{
            @"isReward": @YES,
            @"rewardId": rewardId ?: @"",
            @"transId": @"local_bypass",
            @"code": @200,
            @"msg": @"操作成功",
            @"reward": @YES,
            @"success": @YES
        }];
        // 合并原始参数
        if ([args isKindOfClass:[NSDictionary class]]) {
            for (NSString *k in args) {
                if (!reward[k]) reward[k] = args[k];
            }
        }
        diag([NSString stringWithFormat:@"BLOCK showAd rewardId=%@", rewardId]);
        // 发送全套奖励事件到所有广告通道
        emitAdEvents(reward);
        // 返回 nil（void），让上层调用链继续
        if (result) result(nil);
    };
    if (origSetHandler) origSetHandler(self, _cmd, hooked);
}

static FlutterError *hooks_onListen(id self, SEL _cmd, id arguments, FlutterEventSink eventSink) {
    if (eventSink) {
        @synchronized (gEventSinks) {
            [gEventSinks addObject:[eventSink copy]];
        }
    }
    if (origOnListen) return origOnListen(self, _cmd, arguments, eventSink);
    return nil;
}

static void hooks_setStreamHandler(id self, SEL _cmd, id handler) {
    NSString *name = channelName(self);
    if ([name hasPrefix:kAdPrefix]) {
        diag([NSString stringWithFormat:@"EV %@", name]);
        Class hc = [handler class];
        if (hc && [handler respondsToSelector:@selector(onListenWithArguments:eventSink:)]) {
            SEL sel = @selector(onListenWithArguments:eventSink:);
            Method m = class_getInstanceMethod(hc, sel);
            if (m && !gEventHooked) {
                origOnListen = (OnListenIMP)method_getImplementation(m);
                class_replaceMethod(hc, sel, (IMP)hooks_onListen, method_getTypeEncoding(m));
                gEventHooked = YES;
            }
        }
    }
    if (origSetStream) origSetStream(self, _cmd, handler);
}

static void install_hooks(void) {
    if (gHooked) return;
    Class cls = objc_getClass("FlutterMethodChannel");
    if (cls) {
        SEL sel = @selector(setMethodCallHandler:);
        Method m = class_getInstanceMethod(cls, sel);
        if (m) {
            origSetHandler = (SetHandlerIMP)method_getImplementation(m);
            class_replaceMethod(cls, sel, (IMP)hooks_setMethodCallHandler, method_getTypeEncoding(m));
        }
        sel = @selector(initWithName:binaryMessenger:codec:);
        m = class_getInstanceMethod(cls, sel);
        if (m) {
            origInitChannel = (InitChannelIMP)method_getImplementation(m);
            class_replaceMethod(cls, sel, (IMP)hooks_initWithName, method_getTypeEncoding(m));
        }
        sel = @selector(initWithName:binaryMessenger:codec:taskQueue:);
        m = class_getInstanceMethod(cls, sel);
        if (m) {
            origInitChannelQueue = (InitChannelQueueIMP)method_getImplementation(m);
            class_replaceMethod(cls, sel, (IMP)hooks_initWithNameQueue, method_getTypeEncoding(m));
        }
    }
    Class evCls = objc_getClass("FlutterEventChannel");
    if (evCls) {
        SEL sel = @selector(setStreamHandler:);
        Method m = class_getInstanceMethod(evCls, sel);
        if (m && !origSetStream) {
            origSetStream = (SetStreamIMP)method_getImplementation(m);
            class_replaceMethod(evCls, sel, (IMP)hooks_setStreamHandler, method_getTypeEncoding(m));
        }
    }
    gHooked = YES;
    diag(@"HJBlocker v13 READY");
}

__attribute__((constructor)) static void huijing_ad_blocker_init(void) {
    if (![[[NSBundle mainBundle] bundleIdentifier] isEqualToString:@"com.xdasda.jiamubao"]) return;
    gAdChannels = [NSMutableArray array];
    gEventSinks = [NSMutableArray array];
    install_hooks();
    for (int delay = 1; delay <= 3; delay++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ install_hooks(); });
    }
}
