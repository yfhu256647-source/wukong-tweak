// HuijingAdBlocker.m v2
// 悟空影视激励广告跳过 tweak（纯 ObjC runtime，无 CydiaSubstrate 依赖）
// 原理：hook FlutterMethodChannel 的 setMethodCallHandler:，拦截 com.huijingads* 通道，
//       直接回传奖励字典 + onAdReward + onAdClose，让 Dart 侧结束 loading 并放行播放。
// 适用于：轻松签「动态库注入」/ TrollFools 注入 / TrollStore 安装

#import <Flutter/Flutter.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *const kAdChannelPrefix = @"com.huijingads";

typedef void (*SetHandlerIMP)(id, SEL, FlutterMethodCallHandler);
static SetHandlerIMP origSetHandler = NULL;
static NSMutableArray<FlutterMethodChannel *> *gAdChannels = nil;

static void hooks_setMethodCallHandler(id self, SEL _cmd, FlutterMethodCallHandler handler) {
    NSString *name = [self valueForKey:@"name"];
    if (![name isKindOfClass:[NSString class]] ||
        ![name hasPrefix:kAdChannelPrefix]) {
        if (origSetHandler) origSetHandler(self, _cmd, handler);
        return;
    }

    @synchronized (gAdChannels) {
        if (![gAdChannels containsObject:self]) {
            [gAdChannels addObject:self];
        }
    }

    BOOL isRewardChannel = [name containsString:@"reward"];

    FlutterMethodCallHandler hooked = ^(FlutterMethodCall *call, FlutterResult result) {
        if (!isRewardChannel) {
            if (result) result(nil);
            return;
        }

        NSDictionary *args = [call arguments];
        NSString *rewardId = ([args isKindOfClass:[NSDictionary class]] &&
                              [args[@"rewardId"] isKindOfClass:[NSString class]])
                                 ? args[@"rewardId"] : @"";
        if (rewardId.length == 0 && [args isKindOfClass:[NSDictionary class]] &&
            [args[@"id"] isKindOfClass:[NSString class]]) {
            rewardId = args[@"id"];
        }
        NSDictionary *reward = @{
            @"isReward": @YES,
            @"rewardId": rewardId ?: @"",
            @"transId": @"local_bypass",
            @"code": @200,
            @"msg": @"操作成功"
        };

        // 1) showAd 的 Future 直接返回奖励字典（不是 BOOL）
        if (result) result(reward);

        // 2) 向所有 com.huijingads* 通道广播奖励与关闭事件，结束 Dart 侧的 loading
        NSArray *channels;
        @synchronized (gAdChannels) {
            channels = [gAdChannels copy];
        }
        for (FlutterMethodChannel *ch in channels) {
            [ch invokeMethod:@"onAdReward" arguments:reward];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            for (FlutterMethodChannel *ch in channels) {
                [ch invokeMethod:@"onAdClose" arguments:reward];
            }
        });
    };

    if (origSetHandler) origSetHandler(self, _cmd, hooked);
}

__attribute__((constructor)) static void huijing_ad_blocker_init(void) {
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
    if (![bundleId isEqualToString:@"com.xdasda.jiamubao"]) return;

    gAdChannels = [NSMutableArray array];

    Class cls = objc_getClass("FlutterMethodChannel");
    if (!cls) return;
    SEL sel = @selector(setMethodCallHandler:);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;

    origSetHandler = (SetHandlerIMP)method_getImplementation(m);
    class_replaceMethod(cls, sel, (IMP)hooks_setMethodCallHandler, method_getTypeEncoding(m));
}
