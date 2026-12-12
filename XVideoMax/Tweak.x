// XVideoMax v19 — 同 v18 思路，弹窗改为主线程安全（修复点开视频闪退）
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static UIViewController *XVM_HostOnMain(void) {
    UIApplication *app = [UIApplication sharedApplication];
    if (app.applicationState != UIApplicationStateActive) return nil;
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
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            UIViewController *host = XVM_HostOnMain();
            if (!host) return;
            UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
            [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [host presentViewController:a animated:YES completion:nil];
        } @catch (__unused NSException *e) {}
    });
}

static id gMaxEndpoint = nil;
static BOOL gLearned = NO;
static BOOL gForcedAlerted = NO;

static BOOL XVM_IsMaxQualityObject(id q) {
    if (!q) return NO;
    @try {
        NSString *d = [q description] ?: @"";
        NSString *l = [d lowercaseString];
        if ([l containsString:@"1080"] || [l containsString:@"2160"] || [l containsString:@"hd"]) return YES;
        id v = [q valueForKey:@"enumValue"];
        if ([v respondsToSelector:@selector(longLongValue)] && [v longLongValue] >= 3) return YES;
    } @catch (__unused NSException *e) {}
    return NO;
}

static void XVM_LearnIfMax(id ep, NSString *tag) {
    @try {
        if (!ep || gLearned) return;
        if (!XVM_IsMaxQualityObject(ep)) return;
        id st = [ep valueForKey:@"isStatic"];
        if (st && ![st boolValue]) return;
        gMaxEndpoint = ep;
        gLearned = YES;
        XVM_Alert(@"XVM learned", [NSString stringWithFormat:@"%@\n%@", tag, [ep description] ?: @"?"]);
    } @catch (__unused NSException *e) {}
}

static IMP gAutoOrig = NULL;
static IMP gCacheOrig = NULL;
static IMP gStaticOrig = NULL;

__attribute__((constructor))
static void XVideoMaxInit(void) {
    @try {
        Class ep = NSClassFromString(@"TAVVideoQualityEndpoint");
        if (!ep) return;

        SEL autoSel = NSSelectorFromString(@"initAutoWithQuality:");
        SEL cacheSel = NSSelectorFromString(@"initCacheWithQuality:");
        SEL staticSel = NSSelectorFromString(@"initStaticQuality:");

        Method autoM = class_getInstanceMethod(ep, autoSel);
        Method cacheM = class_getInstanceMethod(ep, cacheSel);
        Method staticM = class_getInstanceMethod(ep, staticSel);

        if (staticM) {
            gStaticOrig = method_getImplementation(staticM);
            method_setImplementation(staticM, imp_implementationWithBlock(^id(id self_, id q) {
                id obj = ((id (*)(id, SEL, id))gStaticOrig)(self_, staticSel, q);
                XVM_LearnIfMax(obj, @"static");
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
        if (autoM) {
            gAutoOrig = method_getImplementation(autoM);
            method_setImplementation(autoM, imp_implementationWithBlock(^id(id self_, id q) {
                id obj = ((id (*)(id, SEL, id))gAutoOrig)(self_, autoSel, q);
                if (gLearned) {
                    if (!gForcedAlerted) {
                        gForcedAlerted = YES;
                        XVM_Alert(@"XVM forced", @"auto replaced with highest");
                    }
                    return [gMaxEndpoint copy];
                }
                return obj;
            }));
        }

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
                if (!ms) continue;
                for (unsigned j = 0; j < n; j++) {
                    if (method_getName(ms[j]) == setSel) {
                        IMP orig = method_getImplementation(ms[j]);
                        method_setImplementation(ms[j], imp_implementationWithBlock(^void(id self_, id ep2) {
                            ((void (*)(id, SEL, id))orig)(self_, setSel, ep2);
                            XVM_LearnIfMax(ep2, @"setter");
                        }));
                        break;
                    }
                }
                free(ms);
            }
            free(classes);
        }
    } @catch (__unused NSException *e) {}
}
