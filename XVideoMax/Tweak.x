// XVideoMax v17 — 找出 X 的播放器画质接口（TAVPlayer / TAVVideoQualityEndpoint）
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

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
    return nil;
}

static void XVM_Alert(NSString *title, NSString *msg) {
    UIViewController *host = XVM_Host();
    if (!host) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [host presentViewController:a animated:YES completion:nil];
}

static NSString *XVM_Methods(NSString *clsName, BOOL classSide, NSArray *filters, int limit) {
    Class cls = NSClassFromString(clsName);
    if (!cls) return [NSString stringWithFormat:@"%@: missing", clsName];
    Class target = classSide ? object_getClass(cls) : cls;
    unsigned int n = 0;
    Method *ms = class_copyMethodList(target, &n);
    NSMutableArray *out = [NSMutableArray array];
    for (unsigned i = 0; i < n; i++) {
        NSString *sel = NSStringFromSelector(method_getName(ms[i]));
        BOOL ok = (filters.count == 0);
        for (NSString *f in filters) if ([sel rangeOfString:f options:NSCaseInsensitiveSearch].location != NSNotFound) ok = YES;
        if (!ok) continue;
        if (out.count < (NSUInteger)limit) [out addObject:sel];
    }
    free(ms);
    if (out.count == 0) return [NSString stringWithFormat:@"%@: none", clsName];
    return [NSString stringWithFormat:@"%@\n%@", clsName, [out componentsJoinedByString:@"\n"]];
}

static NSString *XVM_Props(NSString *clsName, int limit) {
    Class cls = NSClassFromString(clsName);
    if (!cls) return [NSString stringWithFormat:@"%@: missing", clsName];
    unsigned int n = 0;
    objc_property_t *ps = class_copyPropertyList(cls, &n);
    NSMutableArray *out = [NSMutableArray array];
    for (unsigned i = 0; i < n && (int)out.count < limit; i++) {
        NSString *p = [NSString stringWithUTF8String:property_getName(ps[i])];
        NSString *a = [NSString stringWithUTF8String:property_getAttributes(ps[i]) ?: ""];
        [out addObject:[NSString stringWithFormat:@"%@ %@", p, a]];
    }
    free(ps);
    return [NSString stringWithFormat:@"props %@\n%@", clsName, out.count ? [out componentsJoinedByString:@"\n"] : @"(none)"];
}

static IMP gEPOrig = NULL;

__attribute__((constructor))
static void XVideoMaxInit(void) {
    Class player = NSClassFromString(@"TAVPlayer");
    SEL epSel = NSSelectorFromString(@"setVideoQualityEndpoint:");
    Method epM = player ? class_getInstanceMethod(player, epSel) : NULL;
    if (epM) {
        gEPOrig = method_getImplementation(epM);
        IMP newImp = imp_implementationWithBlock(^void(id self_, id endpoint) {
            XVM_Alert(@"XVM endpoint", [NSString stringWithFormat:@"%@\n%@", NSStringFromClass([endpoint class]), endpoint]);
            ((void (*)(id, SEL, id))gEPOrig)(self_, epSel, endpoint);
        });
        method_setImplementation(epM, newImp);
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSMutableString *msg = [NSMutableString string];
        [msg appendString:XVM_Methods(@"TAVPlayer", NO, @[@"quality", @"bitrate", @"resolution"], 10)];
        [msg appendString:@"\n---\n"];
        [msg appendString:XVM_Methods(@"TAVVideoQualityEndpoint", NO, @[], 10)];
        [msg appendString:@"\n---\n"];
        [msg appendString:XVM_Props(@"TAVVideoQualityEndpoint", 8)];
        [msg appendString:@"\n---\n"];
        [msg appendString:epM ? @"EP hook: on" : @"EP hook: missing"];
        XVM_Alert(@"XVM api", msg);
    });
}
