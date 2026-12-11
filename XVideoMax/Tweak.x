#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>

// XVideoMax v2
// 1) T1VideoQualitySettings.currentValue == 2（最高档）
// 2) AVPlayerItem preferredPeakBitRate == 0（不限码率）
// 3) m3u8 主播放列表 -> 改写成 BANDWIDTH 最大的变体（起播即最高，不再先糊后清）
//    - 抓取带 Referer/Cookie（覆盖需要登录态的受保护视频）
//    - 失败重试：主线程 2 次(0.6s/次)，后台 3 次(2.5s/次)
//    - 成功缓存 1 小时，失败缓存 60 秒（不再一次失败锁死整个会话）

static NSMutableDictionary *gHLSCache;
static NSLock *gHLSLock;
static dispatch_once_t gHLSOnce;

#define XVM_SUCCESS_TTL 3600.0
#define XVM_FAILURE_TTL 60.0

static BOOL XVM_IsTwitterVideoHost(NSString *s) {
    return [s containsString:@"video.twimg.com"] || [s containsString:@"video.x.com"] ||
           [s containsString:@"video-upload.x.com"];
}

// 单次抓取，失败返回 nil
static NSString *XVM_Fetch(NSURL *url, NSTimeInterval timeout) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = timeout + 0.5;
    [req setValue:@"https://x.com/" forHTTPHeaderField:@"Referer"];
    NSArray<NSHTTPCookie *> *cookies = [[NSHTTPCookieStorage sharedHTTPCookieStorage] cookiesForURL:url];
    if (cookies.count > 0) {
        NSDictionary *headers = [NSHTTPCookie requestHeaderFieldsWithCookies:cookies];
        for (NSString *k in headers) [req setValue:headers[k] forHTTPHeaderField:k];
    }

    __block NSData *data = nil;
    __block long status = 0;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task =
        [[NSURLSession sharedSession] dataTaskWithRequest:req
                                       completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        data = d;
        if ([r isKindOfClass:[NSHTTPURLResponse class]]) status = ((NSHTTPURLResponse *)r).statusCode;
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)));
    if (!data || status >= 400) return nil;
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (![text containsString:@"#EXTM3U"]) return nil;
    return text;
}

static NSString *XVM_HighestVariant(NSString *masterURLString) {
    dispatch_once(&gHLSOnce, ^{
        gHLSCache = [NSMutableDictionary new];
        gHLSLock = [NSLock new];
    });

    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    [gHLSLock lock];
    NSDictionary *hit = gHLSCache[masterURLString];
    [gHLSLock unlock];
    if (hit && now < [hit[@"e"] doubleValue]) {
        id v = hit[@"v"];
        return (v == [NSNull null]) ? nil : v;
    }

    NSURL *master = [NSURL URLWithString:masterURLString];
    NSString *text = nil;
    if (master) {
        BOOL mainThread = [NSThread isMainThread];
        int attempts = mainThread ? 2 : 3;
        NSTimeInterval per = mainThread ? 0.6 : 2.5;
        for (int i = 0; i < attempts; i++) {
            text = XVM_Fetch(master, per);
            if (text) break;
        }
    }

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

            for (NSUInteger j = i + 1; j < lines.count && j <= i + 6; j++) {
                NSString *nx = [lines[j] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (nx.length == 0) continue;
                if ([nx hasPrefix:@"#EXT-X-STREAM-INF"]) break;
                if ([nx hasPrefix:@"#"]) continue;
                if (bw > best) {
                    best = bw;
                    NSURL *varURL = [NSURL URLWithString:nx relativeToURL:master];
                    result = varURL.absoluteString;
                }
                break;
            }
        }
    }

    NSTimeInterval exp = now + (result ? XVM_SUCCESS_TTL : XVM_FAILURE_TTL);
    [gHLSLock lock];
    gHLSCache[masterURLString] = @{ @"v": result ?: (id)[NSNull null], @"e": @(exp) };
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
