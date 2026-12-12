#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>

// XVideoMax v6 —— 纯钩子版（不碰网络、不碰播放地址、不开线程、不替换播放列表）
// 前几版（v2-v5）都试图在 AVURLAsset 层改写播放列表：真机上要么「内容不可用」、
// 要么没声音，还会拖累刷新和登录。v6 把这些全部撤掉，只保留“参数层”的钩子：
// 1) 画质档位固定最高
// 2) 播放器码率上限取消
// 3) MP4 变体选择码率提高到 20Mbps（X 用这个值给 MP4 变体挑清晰度）
// 风险：只拦截方法返回值，不发起任何网络请求，不创建线程，异常也不外抛。

%hook T1VideoQualitySettings

- (long long)currentValue {
    return 2; // 0=低 1=中 2=高
}

- (BOOL)isHighQualityEnabledForVideoQuality:(long long)quality wifiOn:(BOOL)wifiOn {
    return YES;
}

%end

%hook T1VideoBitRateManager

- (long long)currentBitrateForMp4VariantSelectionWithAutoplaying:(BOOL)autoplaying {
    return 20000000; // 20 Mbps，远高于任何实际变体，保证挑最高档
}

%end

%hook AVPlayerItem

- (void)setPreferredPeakBitRate:(double)bitrate {
    %orig(0.0);
}

%end
