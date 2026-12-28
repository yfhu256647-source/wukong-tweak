// HuijingAdBlocker.m
// 悟空影视激励广告跳过 tweak（纯 ObjC runtime，无 CydiaSubstrate 依赖）
// 原理：hook FlutterMethodChannel 的 setMethodCallHandler:，拦截 com.huijingads* 通道，
//       不调用原生 HJAdsSdkReward 展示逻辑，直接回调 onAdReward(isReward=true) 放行播放。
// 适用于：轻松签「动态库注入」/ TrollFools 注入 / TrollStore 安装

#import <Flutter/Flutter.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *const kAdChannelPrefix = @"com.huijingads";

typedef void (*SetHandlerIMP)(id, SEL, FlutterMethodCallHandler);
static SetHandlerIMP origSetHandler = NULL;

static void hooks_setMethodCallHandler(id self, SEL _cmd, FlutterMethodCallHandler handler) {
    NSString *name = [self valueForKey:@"name"];
    if (![name isKindOfClass:[NSString class]] ||
        ![name hasPrefix:kAdChannelPrefix]) {
        if (origSetHandler) origSetHandler(self, _cmd, handler);
        return;
    }

    BOOL isRewardChannel = [name containsString:@"reward"];

    FlutterMethodCallHandler hooked = ^(FlutterMethodCall *call, FlutterResult result) {
        if (!isRewardChannel) {
            if (result) result(nil);
            return;
        }

        if (result) result(@YES);

        NSDictionary *args = [call arguments];
        NSString *rewardId = ([args isKindOfClass:[NSDictionary class]] &&
                              [args[@"rewardId"] isKindOfClass:[NSString class]])
                                 ? args[@"rewardId"] : @"";
        NSDictionary *reward = @{
            @"isReward": @YES,
            @"rewardId": rewardId ?: @"",
            @"transId": @"local_bypass"
        };
        [self invokeMethod:@"onAdReward" arguments:reward];
    };

    if (origSetHandler) origSetHandler(self, _cmd, hooked);
}

__attribute__((constructor)) static void huijing_ad_blocker_init(void) {
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
    if (![bundleId isEqualToString:@"com.xdasda.jiamubao"]) return;

    Class cls = objc_getClass("FlutterMethodChannel");
    if (!cls) return;
    SEL sel = @selector(setMethodCallHandler:);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;

    origSetHandler = (SetHandlerIMP)method_getImplementation(m);
    class_replaceMethod(cls, sel, (IMP)hooks_setMethodCallHandler, method_getTypeEncoding(m));
}
