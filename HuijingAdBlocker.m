// HuijingAdBlocker.m v5
// 悟空影视激励广告跳过 tweak（纯 ObjC runtime，零越狱依赖）
// v5: 只拦 show/showAD 展示方法；load/isReady/init 等放行原生 handler，让 Dart 正常走完加载流程

#import <Flutter/Flutter.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *const kAdPrefix = @"com.huijingads";
static char kOrigHandlerKey;

typedef void (*SetHandlerIMP)(id, SEL, FlutterMethodCallHandler);
static SetHandlerIMP origSetHandler = NULL;
static BOOL gHooked = NO;
static NSMutableArray<FlutterMethodChannel *> *gAdChannels = nil;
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
        @"success": @YES
    };
}

static void emitAdEvents(NSDictionary *reward) {
    NSArray *channels;
    @synchronized (gAdChannels) { channels = [gAdChannels copy]; }
    for (NSString *ev in @[@"onAdReward", @"onAdClose"]) {
        for (FlutterMethodChannel *ch in channels) {
            @try { [ch invokeMethod:ev arguments:reward]; } @catch (NSException *e) {}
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
    objc_setAssociatedObject(self, &kOrigHandlerKey, handler, OBJC_ASSOCIATION_COPY_NONATOMIC);
    diag([NSString stringWithFormat:@"CH %@", name]);

    BOOL isRewardChannel = [name containsString:@"reward"];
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

        BOOL isShow = ([method rangeOfString:@"show" options:NSCaseInsensitiveSearch].location != NSNotFound);
        if (!isShow) {
            // load / isReady / init 等全部放行原生 handler，保持 SDK 真实加载与事件链路
            FlutterMethodCallHandler orig = objc_getAssociatedObject(self, &kOrigHandlerKey);
            if (orig) { orig(call, result); return; }
            if (result) result(nil);
            return;
        }

        // 拦截展示：不播广告，直接回奖励字典并广播奖励/关闭事件
        NSDictionary *reward = rewardDict(rewardId);
        if (isRewardChannel) {
            if (result) result(reward);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ emitAdEvents(reward); });
        } else {
            if (result) result(nil);
        }
    };
    if (origSetHandler) origSetHandler(self, _cmd, hooked);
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
    gHooked = YES;
    diag(@"HJBlocker v5 READY");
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
