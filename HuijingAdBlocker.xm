// HuijingAdBlocker.xm
// 针对「悟空影视 / 牛牛影视 / 追剧猫」(com.xdasda.jiamubao) 的激励广告跳过 tweak
// 原理：hook FlutterMethodChannel 的 setMethodCallHandler:，拦截 com.huijingads* 通道，
//       不调用原生的 HJAdsSdkReward 展示逻辑，直接回调 onAdReward(isReward=true) 放行播放。
// 需要：越狱 (rootless/rootful) + Theos，或 TrollStore + TrollFools 注入已编译的 dylib。

#import <Flutter/Flutter.h>
#import <UIKit/UIKit.h>

static NSString *const kAdChannelPrefix = @"com.huijingads";

%hook FlutterMethodChannel

- (void)setMethodCallHandler:(FlutterMethodCallHandler)handler {
    NSString *name = [self valueForKey:@"name"];
    if (![name isKindOfClass:[NSString class]] ||
        ![name hasPrefix:kAdChannelPrefix]) {
        %orig;
        return;
    }

    BOOL isRewardChannel = [name containsString:@"reward"];

    %orig(^(FlutterMethodCall *call, FlutterResult result) {
        if (!isRewardChannel) {
            // 开屏 / 插屏 / 信息流等：直接返回 nil，不展示广告
            if (result) result(nil);
            return;
        }

        // 激励视频：立即回传奖励成功，让 Dart 侧 HjRewardInfo.isReward = true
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
    });
}

%end

%ctor {
    // 仅对目标 App 生效，避免影响其他 Flutter 应用
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
    if (![bundleId isEqualToString:@"com.xdasda.jiamubao"]) return;
    %init;
}
