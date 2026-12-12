#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <UIKit/UIKit.h>

// ============================================================
// XVideoMax — force the TOP HLS variant from the first frame.
//
// X requests video.twimg.com ... .m3u8 (HLS master) and AVPlayer's ABR
// then starts on a low variant and ramps up. We intercept the asset
// creation, fetch the tiny master playlist ourselves, rewrite it to a
// single top-resolution variant (audio group preserved, all URIs made
// absolute), write it to a local file and hand AVPlayer that file URL.
// Result: the player only ever sees the highest variant.
// ============================================================


// ---------------- diagnostics (v12) ----------------
static UIViewController *XVM_TopVC(void) {
    UIWindow *w = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if (![sc isKindOfClass:[UIWindowScene class]]) continue;
            if (sc.activationState != UISceneActivationStateForegroundActive) continue;
            for (UIWindow *ww in ((UIWindowScene *)sc).windows) {
                if (ww.isKeyWindow) { w = ww; break; }
            }
            if (w) break;
        }
    }
    if (!w) w = [UIApplication sharedApplication].keyWindow;
    UIViewController *vc = w.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

static void XVM_Alert(NSString *tag, NSString *text) {
    static NSMutableSet *shown;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shown = [NSMutableSet set]; });
    @synchronized (shown) {
        if ([shown containsObject:tag]) return;
        [shown addObject:tag];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *vc = XVM_TopVC();
        if (!vc) return;
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"XVM"
                                                                  message:text
                                                           preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [vc presentViewController:a animated:YES completion:nil];
    });
}

@interface XVMItemWatch : NSObject @end
@implementation XVMItemWatch
- (void)observeValueForKeyPath:(NSString *)kp ofObject:(id)obj change:(NSDictionary *)ch context:(void *)ctx {
    @try {
        AVPlayerItem *item = (AVPlayerItem *)obj;
        if ([kp isEqualToString:@"status"] && item.status == AVPlayerItemStatusFailed) {
            NSError *e = item.error;
            NSString *msg = [NSString stringWithFormat:@"player fail %@ %ld %@",
                             e.domain ?: @"?", (long)e.code, e.localizedDescription ?: @"?"];
            XVM_Alert(@"pe", msg);
        }
    } @catch (NSException *e) {
    }
}
@end

static NSString *XVM_Attr(NSString *attrs, NSString *key) {
    NSMutableString *cur = [NSMutableString string];
    NSMutableArray *parts = [NSMutableArray array];
    BOOL q = NO;
    for (NSUInteger i = 0; i < attrs.length; i++) {
        unichar c = [attrs characterAtIndex:i];
        if (c == '"') q = !q;
        if (c == ',' && !q) {
            [parts addObject:[cur copy]];
            [cur setString:@""];
        } else {
            [cur appendFormat:@"%C", c];
        }
    }
    [parts addObject:[cur copy]];

    NSString *pre = [key stringByAppendingString:@"="];
    for (NSString *p in parts) {
        NSString *t = [p stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (![t hasPrefix:pre]) continue;
        NSString *v = [t substringFromIndex:pre.length];
        if (v.length > 1 && [v hasPrefix:@"\""] && [v hasSuffix:@"\""])
            v = [v substringWithRange:NSMakeRange(1, v.length - 2)];
        return v;
    }
    return nil;
}

static NSURL *XVM_AbsoluteURL(NSString *uri, NSURL *base) {
    if (uri.length == 0) return nil;
    NSURL *u = [NSURL URLWithString:uri];
    if (u.scheme.length) return u;
    return [NSURL URLWithString:uri relativeToURL:base];
}

// Replace URI="..." inside an #EXT-X-MEDIA line with an absolute URL.
static NSString *XVM_AbsolutizeMediaLine(NSString *line, NSURL *base) {
    NSString *uri = XVM_Attr(line, @"URI");
    if (!uri) return line;
    NSURL *abs = XVM_AbsoluteURL(uri, base);
    if (!abs) return line;
    NSString *old = [NSString stringWithFormat:@"URI=\"%@\"", uri];
    NSString *neu = [NSString stringWithFormat:@"URI=\"%@\"", abs.absoluteString];
    if ([line containsString:old]) return [line stringByReplacingOccurrencesOfString:old withString:neu];
    return line;
}

// Fetch the master playlist synchronously. Returns nil on any failure.
static NSData *XVM_Fetch(NSURL *url) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 4.0;
    [req setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148" forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"https://x.com/" forHTTPHeaderField:@"Referer"];
    [req setValue:@"*/*" forHTTPHeaderField:@"Accept"];

    __block NSData *out = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (!err && data.length) out = data;
            dispatch_semaphore_signal(sem);
        }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    return out;
}

// Rewrite a master playlist so that only the best variant survives.
static NSString *XVM_Rewrite(NSString *text, NSURL *base) {
    if (![text containsString:@"#EXT-X-STREAM-INF"]) return nil;

    NSMutableArray *mediaLines = [NSMutableArray array];
    NSMutableArray *audioGroups = [NSMutableArray array];
    NSMutableArray *variants = [NSMutableArray array]; // @{attr, uri, bw}

    NSArray *lines = [text componentsSeparatedByString:@"\n"];
    NSString *pending = nil;
    for (NSString *raw in lines) {
        NSString *l = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (l.length == 0) continue;

        if ([l hasPrefix:@"#EXT-X-MEDIA:"]) {
            NSString *attrs = [l substringFromIndex:13];
            if ([[XVM_Attr(attrs, @"TYPE") lowercaseString] isEqualToString:@"audio"]) {
                NSString *grp = XVM_Attr(attrs, @"GROUP-ID");
                if (grp) [audioGroups addObject:grp];
            }
            [mediaLines addObject:XVM_AbsolutizeMediaLine(l, base)];
        } else if ([l hasPrefix:@"#EXT-X-STREAM-INF:"]) {
            pending = [l substringFromIndex:18];
        } else if ([l hasPrefix:@"#"]) {
            continue; // EXT-X-VERSION / I-FRAME etc. dropped
        } else if (pending) {
            NSURL *abs = XVM_AbsoluteURL(l, base);
            if (abs) {
                long long bw = [(XVM_Attr(pending, @"BANDWIDTH") ?: @"0") longLongValue];
                [variants addObject:@{@"attr": pending, @"uri": abs.absoluteString, @"bw": @(bw)}];
            }
            pending = nil;
        }
    }
    if (variants.count == 0) return nil;

    NSArray *sorted = [variants sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"bw"] compare:a[@"bw"]];
    }];

    NSDictionary *chosen = nil;
    for (NSDictionary *v in sorted) {
        NSString *grp = XVM_Attr(v[@"attr"], @"AUDIO");
        if (grp && [audioGroups containsObject:grp]) { chosen = v; break; }
    }
    if (!chosen) chosen = sorted.firstObject;

    NSMutableString *out = [NSMutableString stringWithString:@"#EXTM3U\n#EXT-X-VERSION:6\n"];
    for (NSString *m in mediaLines) [out appendFormat:@"%@\n", m];
    [out appendFormat:@"#EXT-X-STREAM-INF:%@\n%@\n", chosen[@"attr"], chosen[@"uri"]];
    return out;
}

static NSMutableDictionary *XVM_Payload = nil;
static NSMutableArray *XVM_Resolvers = nil;

static void XVM_InitState(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        XVM_Payload = [NSMutableDictionary dictionary];
        XVM_Resolvers = [NSMutableArray array];
    });
}

// Custom-scheme master playlist served through AVAssetResourceLoader.
@interface XVMResolver : NSObject <AVAssetResourceLoaderDelegate>
@property (nonatomic, copy) NSString *key;
@end

@implementation XVMResolver
- (BOOL)resourceLoader:(AVAssetResourceLoader *)resourceLoader
    shouldWaitForLoadingOfRequestedResource:(AVAssetResourceLoadingRequest *)req {
    @try {
        if (![req.request.URL.scheme.lowercaseString isEqualToString:@"xvmhls"]) return NO;
        NSString *key = req.request.URL.pathComponents.lastObject;
        NSDictionary *p = nil;
        @synchronized (XVM_Payload) { p = XVM_Payload[key]; }
        if (!p) {
            [req finishLoadingWithError:[NSError errorWithDomain:@"XVM" code:404 userInfo:nil]];
            return YES;
        }
        NSData *data = p[@"data"] ?: [NSData data];
        req.contentInformationRequest.contentType = @"application/vnd.apple.mpegurl";
        req.contentInformationRequest.contentLength = data.length;
        [req.dataRequest respondWithData:data];
        [req finishLoading];
        NSLog(@"[XVM] served custom master %@ (%lu bytes)", key, (unsigned long)data.length);
        return YES;
    } @catch (NSException *e) {
        NSLog(@"[XVM] resolver exception %@", e);
        return NO;
    }
}
@end

// Pick the best playable variant; nil when this is not a usable master playlist.
static NSDictionary *XVM_PickVariant(NSString *text, NSURL *base) {
    if (![text containsString:@"#EXT-X-STREAM-INF"]) return nil;
    NSMutableArray *variants = [NSMutableArray array];
    BOOL audioSplit = NO;
    NSString *pending = nil;
    for (NSString *raw in [text componentsSeparatedByString:@"\n"]) {
        NSString *l = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (l.length == 0) continue;
        if ([l hasPrefix:@"#EXT-X-MEDIA:"]) {
            if ([[XVM_Attr([l substringFromIndex:13], @"TYPE") lowercaseString] isEqualToString:@"audio"]) audioSplit = YES;
        } else if ([l hasPrefix:@"#EXT-X-STREAM-INF:"]) {
            pending = l;
        } else if ([l hasPrefix:@"#EXT"]) {
            continue;
        } else if (pending) {
            NSURL *abs = XVM_AbsoluteURL(l, base);
            if (abs) {
                NSString *res = XVM_Attr(pending, @"RESOLUTION") ?: @"";
                long long bw = [(XVM_Attr(pending, @"BANDWIDTH") ?: @"0") longLongValue];
                long long px = 0;
                NSArray *wh = [res componentsSeparatedByString:@"x"];
                if (wh.count == 2) px = [wh[0] longLongValue] * [wh[1] longLongValue];
                [variants addObject:@{@"uri": abs.absoluteString, @"bw": @(bw), @"res": res, @"px": @(px), @"line": pending}];
            }
            pending = nil;
        }
    }
    if (variants.count == 0) return nil;
    [variants sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        long long pa = [a[@"px"] longLongValue], pb = [b[@"px"] longLongValue];
        if (pa != pb) return pb > pa ? NSOrderedAscending : NSOrderedDescending;
        long long ba = [a[@"bw"] longLongValue], bb = [b[@"bw"] longLongValue];
        if (ba == bb) return NSOrderedSame;
        return bb > ba ? NSOrderedAscending : NSOrderedDescending;
    }];
    return @{@"variants": variants, @"audioSplit": @(audioSplit)};
}

static NSString *XVM_Summary(NSDictionary *pick) {
    NSMutableArray *parts = [NSMutableArray array];
    int n = 0;
    for (NSDictionary *v in pick[@"variants"]) {
        if (n++ >= 6) { [parts addObject:@"..."]; break; }
        BOOL needsAudio = [v[@"line"] rangeOfString:@"AUDIO="].location != NSNotFound;
        [parts addObject:[NSString stringWithFormat:@"%@|%@|%@", v[@"res"], v[@"bw"], needsAudio ? @"A" : @"-"]];
    }
    return [parts componentsJoinedByString:@"\n"];
}

// Fetch the master and return the best variant's absolute https URL. nil => keep original.
static NSString *XVM_BestURL(NSURL *url) {
    NSData *data = XVM_Fetch(url);
    if (!data) {
        XVM_Alert(@"fetch", [NSString stringWithFormat:@"fetch failed: %@", url.lastPathComponent]);
        return nil;
    }
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSDictionary *pick = text ? XVM_PickVariant(text, url) : nil;
    if (!pick) {
        XVM_Alert(@"nostream", [NSString stringWithFormat:@"media playlist, %d chars", (int)(text.length ?: 0)]);
        return nil;
    }
    XVM_Alert(@"variants", XVM_Summary(pick));
    NSDictionary *top = pick[@"variants"][0];
    if ([pick[@"audioSplit"] boolValue] || [top[@"line"] rangeOfString:@"AUDIO="].location != NSNotFound) {
        XVM_Alert(@"audiosplit", @"separate audio playlist -> fallback");
        return nil;
    }
    return top[@"uri"];
}

@interface AVURLAsset (XVM)
- (instancetype)xvm_initWithURL:(NSURL *)URL options:(NSDictionary *)options;
@end

@implementation AVURLAsset (XVM)
- (instancetype)xvm_initWithURL:(NSURL *)URL options:(NSDictionary *)options {
    @try {
        XVM_InitState();
        NSString *scheme = URL.scheme.lowercaseString;
        NSString *host = URL.host.lowercaseString;
        if ([scheme isEqualToString:@"https"] &&
            ([host hasSuffix:@".twimg.com"] || [host hasSuffix:@".x.com"] || [host isEqualToString:@"x.com"]) &&
            [URL.path containsString:@".m3u8"]) {
            NSString *best = XVM_BestURL(URL);
            if (best) {
                AVURLAsset *asset = [self xvm_initWithURL:[NSURL URLWithString:best] options:options];
                if (asset) {
                    NSLog(@"[XVM] variant asset %@ -> %@", URL.lastPathComponent, [NSURL URLWithString:best].lastPathComponent);
                    return asset;
                }
            }
            NSLog(@"[XVM] keep original %@", URL.lastPathComponent);
        }
    } @catch (NSException *e) {
        NSLog(@"[XVM] exception: %@", e);
    }
    return [self xvm_initWithURL:URL options:options];
}
@end


@interface AVPlayerItem (XVM)
- (instancetype)xvm_initWithAsset:(AVAsset *)asset;
@end

@implementation AVPlayerItem (XVM)
- (instancetype)xvm_initWithAsset:(AVAsset *)asset {
    AVPlayerItem *item = [self xvm_initWithAsset:asset];
    @try {
        if ([asset isKindOfClass:[AVURLAsset class]] &&
            [[[(AVURLAsset *)asset URL] scheme].lowercaseString isEqualToString:@"xvmhls"]) {
            XVMItemWatch *watch = [XVMItemWatch new];
            [item addObserver:watch forKeyPath:@"status" options:NSKeyValueObservingOptionNew context:NULL];
            @synchronized (XVM_Resolvers) { [XVM_Resolvers addObject:watch]; }
        }
    } @catch (NSException *e) {
    }
    return item;
}
@end

__attribute__((constructor)) static void XVM_Init(void) {
    @autoreleasepool {
        XVM_InitState();
        Method orig = class_getInstanceMethod([AVURLAsset class], @selector(initWithURL:options:));
        Method repl = class_getInstanceMethod([AVURLAsset class], @selector(xvm_initWithURL:options:));
        if (orig && repl) {
            method_exchangeImplementations(orig, repl);
            NSLog(@"[XVM] hooked -[AVURLAsset initWithURL:options:]");
        }
        Method oi = class_getInstanceMethod([AVPlayerItem class], @selector(initWithAsset:));
        Method ri = class_getInstanceMethod([AVPlayerItem class], @selector(xvm_initWithAsset:));
        if (oi && ri) method_exchangeImplementations(oi, ri);
    }
}
