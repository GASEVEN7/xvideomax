#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#include <pthread.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <stdio.h>
#include <errno.h>

// XVideoMax v4
// 1) T1VideoQualitySettings.currentValue == 2（最高档）
// 2) AVPlayerItem preferredPeakBitRate == 0（不限码率）
// 3) m3u8 主播放列表处理：
//    - 无独立音轨（变体自带音频）：直接把 URL 换成 BANDWIDTH 最大的变体（已验证可播）
//    - 有独立音轨（#EXT-X-MEDIA:TYPE=AUDIO）：用本机 HTTP 服务（127.0.0.1）交付
//      “只留最高变体 + 原音频组”的 master。v2/v3 用自定义 scheme 失败（真机「内容不可用」），
//      改用真 http 协议后 AVFoundation 走正常加载路径，兼容性最好。
//    - 抓取带 Referer/Cookie；主线程只读缓存、绝不联网；后台 3 次×2.5s；成功缓存 1 小时、失败 60 秒

static NSMutableDictionary *gMasterCache; // masterURL -> {text,e}
static NSMutableDictionary *gSynth;       // uuid -> {text,e}
static NSLock *gLock;
static dispatch_once_t gOnce;

#define XVM_TTL 3600.0
#define XVM_FAIL_TTL 60.0

static NSString *XVM_Key(NSString *s) {
    uint64_t h = 1469598103934665603ULL;
    const char *p = s.UTF8String;
    while (p && *p) { h ^= (unsigned char)(*p++); h *= 1099511628211ULL; }
    return [NSString stringWithFormat:@"%016llx", (unsigned long long)h];
}

static NSString *XVM_DiskCacheDir(void) {
    NSString *base = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject];
    if (base.length == 0) return nil;
    NSString *dir = [base stringByAppendingPathComponent:@"XVideoMax"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    return dir;
}

static NSString *XVM_DiskRead(NSString *masterURL, NSTimeInterval ttl) {
    NSString *dir = XVM_DiskCacheDir();
    if (!dir) return nil;
    NSString *path = [dir stringByAppendingPathComponent:[XVM_Key(masterURL) stringByAppendingString:@".m3u8"]];
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    if (!attrs) return nil;
    NSDate *mtime = attrs[NSFileModificationDate];
    if (!mtime || [[NSDate date] timeIntervalSinceDate:mtime] > ttl) return nil;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (![text containsString:@"#EXTM3U"]) return nil;
    return text;
}

static void XVM_DiskWrite(NSString *masterURL, NSString *text) {
    if (text.length == 0) return;
    NSString *dir = XVM_DiskCacheDir();
    if (!dir) return;
    NSString *path = [dir stringByAppendingPathComponent:[XVM_Key(masterURL) stringByAppendingString:@".m3u8"]];
    [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

static BOOL XVM_IsTwitterVideoHost(NSString *s) {
    return [s containsString:@"video.twimg.com"] || [s containsString:@"video.x.com"] ||
           [s containsString:@"video-upload.x.com"];
}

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

static NSString *XVM_MasterText(NSString *masterURLString) {
    dispatch_once(&gOnce, ^{
        gMasterCache = [NSMutableDictionary new];
        gSynth = [NSMutableDictionary new];
        gLock = [NSLock new];
    });

    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    [gLock lock];
    NSDictionary *hit = gMasterCache[masterURLString];
    [gLock unlock];
    if (hit && now < [hit[@"e"] doubleValue]) return hit[@"text"];

    // 磁盘缓存：命中则零网络等待
    NSString *disk = XVM_DiskRead(masterURLString, XVM_TTL);
    if (disk) {
        [gLock lock];
        gMasterCache[masterURLString] = @{ @"text": disk, @"e": @(now + XVM_TTL) };
        [gLock unlock];
        return disk;
    }

    NSURL *master = [NSURL URLWithString:masterURLString];
    NSString *text = nil;
    if (master) {
        BOOL mainThread = [NSThread isMainThread];
        int attempts = mainThread ? 2 : 3;
        NSTimeInterval per = mainThread ? 0.35 : 2.5;
        for (int i = 0; i < attempts; i++) {
            text = XVM_Fetch(master, per);
            if (text) break;
        }
    }
    if (text) XVM_DiskWrite(masterURLString, text);
    [gLock lock];
    gMasterCache[masterURLString] = @{ @"text": text ?: (id)[NSNull null],
                                       @"e": @(now + (text ? XVM_TTL : XVM_FAIL_TTL)) };
    [gLock unlock];
    return text;
}

// 只读缓存（绝不联网），主线程专用；未命中返回 nil
static NSString *XVM_CachedMasterText(NSString *masterURLString) {
    dispatch_once(&gOnce, ^{
        gMasterCache = [NSMutableDictionary new];
        gSynth = [NSMutableDictionary new];
        gLock = [NSLock new];
    });
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    [gLock lock];
    NSDictionary *hit = gMasterCache[masterURLString];
    [gLock unlock];
    if (hit && now < [hit[@"e"] doubleValue]) {
        id t = hit[@"text"];
        if ([t isKindOfClass:[NSString class]]) return t;
        return nil; // 缓存的是失败结果
    }
    return XVM_DiskRead(masterURLString, XVM_TTL);
}

// 后台预取：主线程不等待网络，先返回原地址，缓存热了下次就命中
static void XVM_PrefetchMaster(NSString *masterURLString) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        XVM_MasterText(masterURLString);
    });
}

// ---------------- 本机 HTTP 服务：交付改写后的 master ----------------
// v4：自定义 scheme 在真机上被 AVFoundation 判为「内容不可用」，改用 127.0.0.1 + 真 http，
//     播放器按普通网络地址加载，子播放列表/分片仍是 video.twimg.com 的 https 绝对地址。
static int gSrvFD = -1;
static int gSrvPort = 0;
static pthread_t gSrvThread;

static NSString *XVM_SynthForKey(NSString *key) {
    dispatch_once(&gOnce, ^{
        gMasterCache = [NSMutableDictionary new];
        gSynth = [NSMutableDictionary new];
        gLock = [NSLock new];
    });
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    [gLock lock];
    NSDictionary *hit = gSynth[key];
    [gLock unlock];
    if (!hit || now >= [hit[@"e"] doubleValue]) return nil;
    return hit[@"text"];
}

static void *XVM_SrvLoop(void *arg) {
    for (;;) {
        int fd = accept(gSrvFD, NULL, NULL);
        if (fd < 0) {
            if (errno == EINTR) continue;
            continue;
        }
        char buf[2048];
        ssize_t n = read(fd, buf, sizeof(buf) - 1);
        if (n <= 0) { close(fd); continue; }
        buf[n] = 0;
        char method[8] = {0}, path[1024] = {0};
        if (sscanf(buf, "%7s %1023s", method, path) != 2) { close(fd); continue; }
        @autoreleasepool {
            NSString *p = [NSString stringWithUTF8String:path];
            NSString *key = [p lastPathComponent];
            if ([key rangeOfString:@"?"].location != NSNotFound)
                key = [key componentsSeparatedByString:@"?"].firstObject;
            NSString *text = XVM_SynthForKey(key);
            NSData *body = [(text ?: @"#EXTM3U\n") dataUsingEncoding:NSUTF8StringEncoding];
            NSString *head = [NSString stringWithFormat:
                @"HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\n"
                 "Content-Length: %lu\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n",
                (unsigned long)body.length];
            NSMutableData *resp = [[head dataUsingEncoding:NSASCIIStringEncoding] mutableCopy];
            [resp appendData:body];
            ssize_t off = 0;
            while (off < (ssize_t)resp.length) {
                ssize_t w = write(fd, (const uint8_t *)resp.bytes + off, resp.length - off);
                if (w <= 0) break;
                off += w;
            }
        }
        close(fd);
    }
    return NULL;
}

static int XVM_EnsureServer(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        if (fd < 0) return;
        int one = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
        struct sockaddr_in a;
        memset(&a, 0, sizeof(a));
        a.sin_family = AF_INET;
        a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        a.sin_port = 0;
        if (bind(fd, (struct sockaddr *)&a, sizeof(a)) != 0 || listen(fd, 16) != 0) {
            close(fd);
            return;
        }
        socklen_t len = sizeof(a);
        getsockname(fd, (struct sockaddr *)&a, &len);
        gSrvFD = fd;
        gSrvPort = ntohs(a.sin_port);
        pthread_create(&gSrvThread, NULL, XVM_SrvLoop, NULL);
        pthread_detach(gSrvThread);
    });
    return gSrvPort;
}

static NSString *XVM_Resolve(NSString *rel, NSURL *base) {
    if (rel.length == 0) return nil;
    NSURL *u = [NSURL URLWithString:rel relativeToURL:base];
    return u.absoluteString;
}

// 取 master 里 BANDWIDTH 最大的 STREAM-INF 行及其 URL
static BOOL XVM_BestVariant(NSString *text, NSURL *base, NSString **outLine, NSString **outURL) {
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
                if (outLine) *outLine = line;
                if (outURL) *outURL = XVM_Resolve(nx, base);
            }
            break;
        }
    }
    return best >= 0;
}

static BOOL XVM_HasAudioRendition(NSString *text) {
    return [text containsString:@"#EXT-X-MEDIA"] && [text containsString:@"TYPE=AUDIO"];
}

// 生成“只留最高视频变体、保留音频 rendition”的 master
static NSString *XVM_SynthMaster(NSString *text, NSURL *base) {
    NSString *bestLine = nil, *bestURL = nil;
    if (!XVM_BestVariant(text, base, &bestLine, &bestURL)) return nil;

    NSArray *lines = [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSMutableArray<NSString *> *media = [NSMutableArray array];
    NSString *version = nil;
    for (NSString *raw in lines) {
        NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([line hasPrefix:@"#EXT-X-VERSION"] && !version) version = line;
        if (![line hasPrefix:@"#EXT-X-MEDIA"]) continue;

        // 把 URI="..." 里的相对地址换成绝对地址
        NSString *fixed = line;
        NSRange r = [line rangeOfString:@"URI=\""];
        if (r.location != NSNotFound) {
            NSUInteger start = NSMaxRange(r);
            NSRange rest = [line rangeOfString:@"\"" options:0 range:NSMakeRange(start, line.length - start)];
            if (rest.location != NSNotFound) {
                NSString *rel = [line substringWithRange:NSMakeRange(start, rest.location - start)];
                NSString *abs = XVM_Resolve(rel, base);
                if (abs) {
                    fixed = [line stringByReplacingCharactersInRange:NSMakeRange(start, rest.location - start)
                                                          withString:abs];
                }
            }
        }
        [media addObject:fixed];
    }

    NSMutableString *out = [NSMutableString stringWithString:@"#EXTM3U\n"];
    if (version) [out appendFormat:@"%@\n", version];
    for (NSString *m in media) [out appendFormat:@"%@\n", m];
    [out appendFormat:@"%@\n", bestLine];
    [out appendFormat:@"%@\n", bestURL];
    return out;
}

static NSURL *XVM_MaybeRewrite(NSURL *url) {
  @try {
    NSString *s = url.absoluteString;
    if (s.length == 0) return url;
    if ([s rangeOfString:@".m3u8"].location == NSNotFound) return url;
    if (!XVM_IsTwitterVideoHost(s)) return url;

    NSString *text = nil;
    if ([NSThread isMainThread]) {
        // 主线程绝不联网：X 启动时会预加载时间线视频，同步抓 m3u8 会拖死主线程导致被系统杀掉
        text = XVM_CachedMasterText(s);
        if (!text) {
            XVM_PrefetchMaster(s);
            return url;
        }
    } else {
        text = XVM_MasterText(s);
    }
    if (!text) return url;

    // 变体播放列表本身没有 STREAM-INF，不是 master，不处理
    if ([text rangeOfString:@"#EXT-X-STREAM-INF"].location == NSNotFound) return url;

    if (!XVM_HasAudioRendition(text)) {
        // 老式：变体自带音频，直接换 URL（原方案，已验证不会静音）
        NSString *best = nil;
        if (XVM_BestVariant(text, url, NULL, &best) && best.length > 0) {
            NSURL *u = [NSURL URLWithString:best];
            return u ?: url;
        }
        return url;
    }

    // 新式：音视频分离，用自定义 scheme 交付改写后的 master（保留音频组）
    NSString *synth = XVM_SynthMaster(text, url);
    if (!synth) return url;
    NSString *uuid = [[[NSUUID UUID].UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""] lowercaseString];
    NSString *keyName = [uuid stringByAppendingString:@".m3u8"]; // 必须和 URL 的 lastPathComponent 一致
    dispatch_once(&gOnce, ^{
        gMasterCache = [NSMutableDictionary new];
        gSynth = [NSMutableDictionary new];
        gLock = [NSLock new];
    });
    int port = XVM_EnsureServer();
    if (port <= 0) return url;
    [gLock lock];
    gSynth[keyName] = @{ @"text": synth, @"e": @([[NSDate date] timeIntervalSince1970] + XVM_TTL) };
    [gLock unlock];
    return [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/%@", port, keyName]];
  } @catch (NSException *e) {
    return url;
  }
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

// ---------------- 2) HLS 主列表改写 ----------------
// v3：v2 在真机上闪退。怀疑点是启动阶段 X 预加载时间线视频时，钩子里同步抓 m3u8 拖死主线程
//     （watchdog 直接杀进程），或 AVFoundation 抛异常。v3 的策略：
//   1) 主线程只读缓存、绝不联网；未命中就立刻返回原地址，并丢一个后台任务去预热缓存。
//   2) 非主线程（播放器自己的线程）才允许同步抓取。
//   3) 整个改写流程 + 两个钩子都包 @try/@catch，任何异常都退回原始 URL，不让 app 崩。
%hook AVURLAsset

- (instancetype)initWithURL:(NSURL *)URL options:(NSDictionary *)options {
    @try {
        NSURL *u = XVM_MaybeRewrite(URL);
        id asset = %orig(u, options);
        if (!asset && u != URL) asset = %orig(URL, options); // 改写失败就退回原地址
        return asset;
    } @catch (NSException *e) {
        return %orig(URL, options);
    }
}

+ (instancetype)URLAssetWithURL:(NSURL *)URL options:(NSDictionary *)options {
    @try {
        NSURL *u = XVM_MaybeRewrite(URL);
        AVURLAsset *asset = %orig(u, options);
        if (!asset && u != URL) asset = %orig(URL, options); // 改写失败就退回原地址
        return asset;
    } @catch (NSException *e) {
        return %orig(URL, options);
    }
}

%end

// ---------------- 3) 码率上限取消 ----------------
%hook AVPlayerItem

- (void)setPreferredPeakBitRate:(double)bitrate {
    %orig(0.0);
}

%end
