// XVideoMax v16 — 抓取 X 保存的“视频画质”偏好（启动后可靠弹窗 + 写入监听）
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static BOOL XVM_WantKey(NSString *k) {
    if (![k isKindOfClass:[NSString class]]) return NO;
    NSString *l = [k lowercaseString];
    return [l containsString:@"quality"] || [l containsString:@"t1video"] || [l containsString:@"playback"];
}

static NSString *XVM_Desc(id v) {
    if (!v) return @"nil";
    NSString *s = [v description];
    if (s.length > 80) s = [s substringToIndex:80];
    return s;
}

static UIViewController *XVM_Host(void) {
    UIApplication *app = [UIApplication sharedApplication];
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        if (ws.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *w in ws.windows) {
            if (!w.isKeyWindow) continue;
            UIViewController *vc = w.rootViewController;
            while (vc.presentedViewController) vc = vc.presentedViewController;
            if (vc) return vc;
        }
    }
    UIWindow *kw = app.keyWindow;
    UIViewController *vc = kw.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

static void XVM_Show(NSString *title, NSString *msg) {
    UIViewController *host = XVM_Host();
    if (!host) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [host presentViewController:a animated:YES completion:nil];
}

static void XVM_AlertRetry(NSString *title, NSString *msg, int tries) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (XVM_Host()) {
            XVM_Show(title, msg);
        } else if (tries > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                XVM_AlertRetry(title, msg, tries - 1);
            });
        }
    });
}

static void XVM_DumpDefaults(int tries) {
    NSDictionary *d = [[NSUserDefaults standardUserDefaults] dictionaryRepresentation];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *k in [d allKeys]) {
        if (XVM_WantKey(k)) [lines addObject:[NSString stringWithFormat:@"%@=%@", k, XVM_Desc(d[k])]];
        if (lines.count >= 10) break;
    }
    if (lines.count == 0) [lines addObject:@"(no quality keys yet)"];
    XVM_AlertRetry(@"XVM defaults", [lines componentsJoinedByString:@"\n"], tries);
}

@interface NSUserDefaults (XVM)
@end
@implementation NSUserDefaults (XVM)
- (void)xvm_setObject:(id)value forKey:(NSString *)key {
    [self xvm_setObject:value forKey:key];
    if (XVM_WantKey(key)) XVM_AlertRetry(@"XVM write", [NSString stringWithFormat:@"%@=%@", key, XVM_Desc(value)], 2);
}
- (void)xvm_setInteger:(NSInteger)value forKey:(NSString *)key {
    [self xvm_setInteger:value forKey:key];
    if (XVM_WantKey(key)) XVM_AlertRetry(@"XVM write", [NSString stringWithFormat:@"%@=%ld", key, (long)value], 2);
}
- (void)xvm_setBool:(BOOL)value forKey:(NSString *)key {
    [self xvm_setBool:value forKey:key];
    if (XVM_WantKey(key)) XVM_AlertRetry(@"XVM write", [NSString stringWithFormat:@"%@=%d", key, value], 2);
}
@end

__attribute__((constructor))
static void XVideoMaxInit(void) {
    XVM_AlertRetry(@"XVM", @"v16 loaded", 5);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        XVM_DumpDefaults(6);
    });
    Class d = NSClassFromString(@"NSUserDefaults");
    method_exchangeImplementations(class_getInstanceMethod(d, @selector(setObject:forKey:)),
                                   class_getInstanceMethod(d, @selector(xvm_setObject:forKey:)));
    method_exchangeImplementations(class_getInstanceMethod(d, @selector(setInteger:forKey:)),
                                   class_getInstanceMethod(d, @selector(xvm_setInteger:forKey:)));
    method_exchangeImplementations(class_getInstanceMethod(d, @selector(setBool:forKey:)),
                                   class_getInstanceMethod(d, @selector(xvm_setBool:forKey:)));
}
