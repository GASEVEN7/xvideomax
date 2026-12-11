#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>

// XVideoMax
// 1) 强制 X 的「视频质量」始终为最高档（T1VideoQualitySettings.currentValue == 2）
// 2) AVPlayerItem 码率上限恒为 0（不设上限，不因网络自降）
// 3) 对 m3u8 主播放列表：抓下来解析 #EXT-X-STREAM-INF，改写成 BANDWIDTH 最大的变体
//    -> 起播即最高码率，不再“先糊后清”
// 只 hook 系统/A 层 selectors；类不存在时 substrate 会跳过，不会崩。

static NSMutableDictionary *gHLSCache;
static NSLock *gHLSLock;
static dispatch_once_t gHLSOnce;

static BOOL XVM_IsTwitterVideoHost(NSString *s) {
    return [s containsString:@"video.twimg.com"] || [s containsString:@"video.x.com"] ||
           [s containsString:@"video-upload.x.com"];
}

static NSString *XVM_Fetch(NSURL *url) {
    __block NSData *data = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithURL:url
                                                             completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        data = d;
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)));
    if (!data) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

// 返回最高 BANDWIDTH 的变体绝对 URL；抓不到返回 nil
static NSString *XVM_HighestVariant(NSString *masterURLString) {
    dispatch_once(&gHLSOnce, ^{
        gHLSCache = [NSMutableDictionary new];
        gHLSLock = [NSLock new];
    });

    [gHLSLock lock];
    id cached = gHLSCache[masterURLString];
    [gHLSLock unlock];
    if (cached) return (cached == [NSNull null]) ? nil : cached;

    NSURL *master = [NSURL URLWithString:masterURLString];
    NSString *text = master ? XVM_Fetch(master) : nil;
    NSString *result = nil;

    if (text.length > 0) {
        NSArray *lines = [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        long long best = -1;
        for (NSUInteger i = 0; i < lines.count; i++) {
            NSString *line = [lines[i] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (![line hasPrefix:@"#EXT-X-STREAM-INF"]) continue;

            NSRange br = [line rangeOfString:@"BANDWIDTH="];
            if (br.location == NSNotFound) continue;
            long long bw = [[line substringFromIndex:NSMaxRange(br)] longLongValue];

            for (NSUInteger j = i + 1; j < lines.count; j++) {
                NSString *nx = [lines[j] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (nx.length == 0) continue;
                if ([nx hasPrefix:@"#"]) break;
                if (bw > best) {
                    best = bw;
                    NSURL *varURL = [NSURL URLWithString:nx relativeToURL:master];
                    result = varURL.absoluteString;
                }
                break;
            }
        }
    }

    [gHLSLock lock];
    gHLSCache[masterURLString] = result ?: (id)[NSNull null];
    [gHLSLock unlock];
    return result;
}

static NSURL *XVM_MaybeRewrite(NSURL *url) {
    NSString *s = url.absoluteString;
    if (s.length == 0) return url;
    if ([s rangeOfString:@".m3u8"].location == NSNotFound) return url;
    if (!XVM_IsTwitterVideoHost(s)) return url;
    NSString *highest = XVM_HighestVariant(s);
    if (highest.length == 0) return url;
    NSURL *u = [NSURL URLWithString:highest];
    return u ?: url;
}

// ---------------- 1) 画质设置：始终最高档 ----------------
%hook T1VideoQualitySettings

- (long long)currentValue {
    return 2; // 0=低 1=中 2=高
}

- (void)setCurrentValue:(long long)value {
    %orig(2);
}

- (BOOL)isHighQualityEnabledForVideoQuality:(long long)quality wifiOn:(BOOL)wifiOn {
    return YES;
}

%end

// ---------------- 2) HLS 变体改写 ----------------
%hook AVURLAsset

- (instancetype)initWithURL:(NSURL *)URL options:(NSDictionary *)options {
    return %orig(XVM_MaybeRewrite(URL), options);
}

+ (instancetype)URLAssetWithURL:(NSURL *)URL options:(NSDictionary *)options {
    return %orig(XVM_MaybeRewrite(URL), options);
}

%end

// ---------------- 3) 码率上限取消 ----------------
%hook AVPlayerItem

- (void)setPreferredPeakBitRate:(double)bitrate {
    %orig(0.0);
}

%end
