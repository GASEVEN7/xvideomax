// XVideoMax v15 — 抓取 X 保存“视频画质”偏好的键值（不改变播放行为）
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>

static void XVM_Alert(NSString *title, NSString *msg) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        UIViewController *top = [UIApplication sharedApplication].keyWindow.rootViewController;
        while (top.presentedViewController) top = top.presentedViewController;
        [top presentViewController:a animated:YES completion:nil];
    });
}

static BOOL XVM_WantKey(NSString *k) {
    if (![k isKindOfClass:[NSString class]]) return NO;
    NSString *l = [k lowercaseString];
    return [l containsString:@"quality"] || [l containsString:@"t1video"] || [l containsString:@"playback"];
}

static NSString *XVM_Desc(id v) {
    if (!v) return @"nil";
    NSString *s = [v description];
    if (s.length > 60) s = [s substringToIndex:60];
    return s;
}

static void XVM_DumpDefaults(void) {
    NSDictionary *d = [[NSUserDefaults standardUserDefaults] dictionaryRepresentation];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *k in [d allKeys]) {
        if (XVM_WantKey(k)) [lines addObject:[NSString stringWithFormat:@"%@=%@", k, XVM_Desc(d[k])]];
        if (lines.count >= 10) break;
    }
    if (lines.count == 0) [lines addObject:@"(no quality keys found)"];
    XVM_Alert(@"XVM defaults", [lines componentsJoinedByString:@"\n"]);
}

@interface NSUserDefaults (XVM)
@end
@implementation NSUserDefaults (XVM)
- (void)xvm_setObject:(id)value forKey:(NSString *)key {
    [self xvm_setObject:value forKey:key];
    if (XVM_WantKey(key)) XVM_Alert(@"XVM write", [NSString stringWithFormat:@"%@=%@", key, XVM_Desc(value)]);
}
- (void)xvm_setInteger:(NSInteger)value forKey:(NSString *)key {
    [self xvm_setInteger:value forKey:key];
    if (XVM_WantKey(key)) XVM_Alert(@"XVM write", [NSString stringWithFormat:@"%@=%ld", key, (long)value]);
}
- (void)xvm_setBool:(BOOL)value forKey:(NSString *)key {
    [self xvm_setBool:value forKey:key];
    if (XVM_WantKey(key)) XVM_Alert(@"XVM write", [NSString stringWithFormat:@"%@=%d", key, value]);
}
- (void)xvm_setDouble:(double)value forKey:(NSString *)key {
    [self xvm_setDouble:value forKey:key];
    if (XVM_WantKey(key)) XVM_Alert(@"XVM write", [NSString stringWithFormat:@"%@=%f", key, value]);
}
@end

__attribute__((constructor))
static void XVideoMaxInit(void) {
    Class d = NSClassFromString(@"NSUserDefaults");
    method_exchangeImplementations(class_getInstanceMethod(d, @selector(setObject:forKey:)),
                                   class_getInstanceMethod(d, @selector(xvm_setObject:forKey:)));
    method_exchangeImplementations(class_getInstanceMethod(d, @selector(setInteger:forKey:)),
                                   class_getInstanceMethod(d, @selector(xvm_setInteger:forKey:)));
    method_exchangeImplementations(class_getInstanceMethod(d, @selector(setBool:forKey:)),
                                   class_getInstanceMethod(d, @selector(xvm_setBool:forKey:)));
    method_exchangeImplementations(class_getInstanceMethod(d, @selector(setDouble:forKey:)),
                                   class_getInstanceMethod(d, @selector(xvm_setDouble:forKey:)));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        XVM_DumpDefaults();
    });
}
