// XVideoMax v18 — 学习并强制最高画质 endpoint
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

static id gMaxEndpoint = nil;   // learned endpoint object for the highest quality
static BOOL gLearned = NO;
static BOOL gForcedOnce = NO;
static BOOL gAutoReplaced = NO;

static BOOL XVM_IsMaxQualityObject(id q) {
    if (!q) return NO;
    NSString *d = [q description] ?: @"";
    NSString *l = [d lowercaseString];
    if ([l containsString:@"1080"] || [l containsString:@"2160"] || [l containsString:@"hd"]) return YES;
    @try {
        id v = [q valueForKey:@"enumValue"];
        if ([v respondsToSelector:@selector(longLongValue)] && [v longLongValue] >= 3) return YES;
    } @catch (__unused NSException *e) {}
    return NO;
}

static id XVM_CopyEndpoint(id ep) {
    if ([ep respondsToSelector:@selector(copy)]) return [ep copy];
    return ep;
}

static void XVM_LearnIfMax(id ep, NSString *tag) {
    if (!ep || gLearned) return;
    if (!XVM_IsMaxQualityObject(ep)) return;
    @try {
        if (![[ep valueForKey:@"isStatic"] boolValue]) return;
    } @catch (__unused NSException *e) {}
    gMaxEndpoint = ep;
    gLearned = YES;
    XVM_Alert(@"XVM learned", [NSString stringWithFormat:@"%@\n%@", tag, ep]);
}

static IMP gAutoOrig = NULL;
static IMP gCacheOrig = NULL;
static IMP gStaticOrig = NULL;

__attribute__((constructor))
static void XVideoMaxInit(void) {
    Class ep = NSClassFromString(@"TAVVideoQualityEndpoint");
    if (!ep) return;

    SEL autoSel = NSSelectorFromString(@"initAutoWithQuality:");
    SEL cacheSel = NSSelectorFromString(@"initCacheWithQuality:");
    SEL staticSel = NSSelectorFromString(@"initStaticQuality:");

    Method autoM = class_getInstanceMethod(ep, autoSel);
    Method cacheM = class_getInstanceMethod(ep, cacheSel);
    Method staticM = class_getInstanceMethod(ep, staticSel);

    if (autoM) {
        gAutoOrig = method_getImplementation(autoM);
        method_setImplementation(autoM, imp_implementationWithBlock(^id(id self_, id q) {
            id obj = ((id (*)(id, SEL, id))gAutoOrig)(self_, autoSel, q);
            if (gLearned && !gAutoReplaced) {
                gAutoReplaced = YES;
                XVM_Alert(@"XVM forced", [NSString stringWithFormat:@"auto -> %@", gMaxEndpoint]);
                return XVM_CopyEndpoint(gMaxEndpoint);
            }
            return obj;
        }));
    }
    if (cacheM) {
        gCacheOrig = method_getImplementation(cacheM);
        method_setImplementation(cacheM, imp_implementationWithBlock(^id(id self_, id q) {
            id obj = ((id (*)(id, SEL, id))gCacheOrig)(self_, cacheSel, q);
            XVM_LearnIfMax(obj, @"cache");
            return obj;
        }));
    }
    if (staticM) {
        gStaticOrig = method_getImplementation(staticM);
        method_setImplementation(staticM, imp_implementationWithBlock(^id(id self_, id q) {
            id obj = ((id (*)(id, SEL, id))gStaticOrig)(self_, staticSel, q);
            XVM_LearnIfMax(obj, @"static");
            return obj;
        }));
    }

    // 动态找到真正拥有 setVideoQualityEndpoint: 的类并 hook 记录
    static SEL setSel = NULL;
    setSel = NSSelectorFromString(@"setVideoQualityEndpoint:");
    int count = objc_getClassList(NULL, 0);
    if (count > 0) {
        Class *classes = (Class *)malloc(sizeof(Class) * count);
        count = objc_getClassList(classes, count);
        for (int i = 0; i < count; i++) {
            Class c = classes[i];
            if (class_isMetaClass(c)) continue;
            unsigned n = 0;
            Method *ms = class_copyMethodList(c, &n);
            for (unsigned j = 0; j < n; j++) {
                if (method_getName(ms[j]) == setSel) {
                    IMP orig = method_getImplementation(ms[j]);
                    NSString *cn = NSStringFromClass(c);
                    method_setImplementation(ms[j], imp_implementationWithBlock(^void(id self_, id ep2) {
                        ((void (*)(id, SEL, id))orig)(self_, setSel, ep2);
                        XVM_LearnIfMax(ep2, cn);
                    }));
                    break;
                }
            }
            free(ms);
        }
        free(classes);
    }
}
