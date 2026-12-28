// HuijingAdBlocker.m v14 - simplified
#import <Flutter/Flutter.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *const kAdPrefix = @"com.huijingads";
static char kOrigHandlerKey;

typedef void (*SetHandlerIMP)(id, SEL, FlutterMethodCallHandler);
typedef id (*InitChannelIMP)(id, SEL, NSString *, id, id);
typedef id (*InitChannelQueueIMP)(id, SEL, NSString *, id, id, id);

static SetHandlerIMP origSetHandler = NULL;
static InitChannelIMP origInitChannel = NULL;
static InitChannelQueueIMP origInitChannelQueue = NULL;
static BOOL gHooked = NO;
static NSMutableArray *gAdChannels = nil;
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
    if ([name isKindOfClass:[NSString class]]) return name;
    return @"<unknown>";
}

static void addAdChannel(id ch, NSString *name) {
    if (!ch) return;
    if (![name hasPrefix:kAdPrefix]) return;
    if (!gAdChannels) gAdChannels = [NSMutableArray array];
    if (![gAdChannels containsObject:ch]) {
        [gAdChannels addObject:ch];
        diag([NSString stringWithFormat:@"CH %@", name]);
    }
}

static NSDictionary *rewardDict(NSString *rewardId) {
    return @{
        @"isReward": @YES,
        @"rewardId": rewardId ? rewardId : @"",
        @"transId": @"local_bypass",
        @"code": @200,
        @"msg": @"操作成功"
    };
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
        NSString *method = call.method ? call.method : @"";
        id args = [call arguments];

        // Log args
        if ([args isKindOfClass:[NSDictionary class]]) {
            diag([NSString stringWithFormat:@"%@ :: %@ keys=%@", name, method, [[args allKeys] componentsJoinedByString:@","]]);
            for (NSString *k in args) {
                diag([NSString stringWithFormat:@"  %@=%@", k, args[k]]);
            }
        } else {
            diag([NSString stringWithFormat:@"%@ :: %@ arg=%@", name, method, args]);
        }

        BOOL isShow = [method rangeOfString:@"show" options:NSCaseInsensitiveSearch].location != NSNotFound;
        BOOL isDestroy = [method rangeOfString:@"destroy" options:NSCaseInsensitiveSearch].location != NSNotFound;

        if (isDestroy) {
            diag(@"DESTROY -> normal");
            FlutterMethodCallHandler orig = objc_getAssociatedObject(self, &kOrigHandlerKey);
            if (orig) { orig(call, result); return; }
            if (result) result(nil);
            return;
        }

        if (!isShow) {
            FlutterMethodCallHandler orig = objc_getAssociatedObject(self, &kOrigHandlerKey);
            if (orig) { orig(call, result); return; }
            if (result) result(nil);
            return;
        }

        // showAd: extract rewardId
        NSString *rewardId = @"";
        if ([args isKindOfClass:[NSDictionary class]]) {
            for (NSString *k in @[@"rewardId", @"id", @"adId", @"posId"]) {
                id v = args[k];
                if ([v isKindOfClass:[NSString class]]) { rewardId = v; break; }
                if ([v isKindOfClass:[NSNumber class]]) { rewardId = [v stringValue]; break; }
            }
        } else if ([args isKindOfClass:[NSString class]]) {
            rewardId = args;
        } else if ([args isKindOfClass:[NSNumber class]]) {
            rewardId = [args stringValue];
        }

        diag([NSString stringWithFormat:@"BLOCK showAd rewardId=%@", rewardId]);

        NSDictionary *reward = rewardDict(rewardId);
        // Send to all channels
        for (id ch in gAdChannels) {
            @try { [ch invokeMethod:@"onAdReward" arguments:reward]; } @catch (NSException *e) {}
            @try { [ch invokeMethod:@"onAdClose" arguments:reward]; } @catch (NSException *e) {}
            @try { [ch invokeMethod:@"onAdSucceed" arguments:reward]; } @catch (NSException *e) {}
        }
        // Return nil
        if (result) result(nil);
    };
    if (origSetHandler) origSetHandler(self, _cmd, hooked);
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
    gHooked = YES;
    diag(@"HJBlocker v14 READY");
}

__attribute__((constructor)) static void huijing_ad_blocker_init(void) {
    if (![[[NSBundle mainBundle] bundleIdentifier] isEqualToString:@"com.xdasda.jiamubao"]) return;
    gAdChannels = [NSMutableArray array];
    install_hooks();
    for (int delay = 1; delay <= 3; delay++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ install_hooks(); });
    }
}
