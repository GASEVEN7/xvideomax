#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

static BOOL gInstalled = NO;

static long long xvm_currentValue(id self, SEL _cmd) { return 2; }
static BOOL xvm_highQuality(id self, SEL _cmd, long long q, BOOL wifi) { return YES; }
static long long xvm_bitrate(id self, SEL _cmd, BOOL autoplaying) { return 20000000; }
static long long xvm_peak(id self, SEL _cmd, BOOL autoplaying) { return 20000000; }

static void XVM_Swizzle(const char *cls, const char *sel, IMP imp) {
    Class c = objc_getClass(cls);
    if (!c) return;
    Method m = class_getInstanceMethod(c, sel_getUid(sel));
    if (!m) return;
    method_setImplementation(m, imp);
}

static BOOL XVM_Install(void) {
    if (gInstalled) return YES;
    Class q = objc_getClass("T1VideoQualitySettings");
    Class b = objc_getClass("T1VideoBitRateManager");
    if (!q && !b) return NO;
    if (q) {
        XVM_Swizzle("T1VideoQualitySettings", "currentValue", (IMP)xvm_currentValue);
        XVM_Swizzle("T1VideoQualitySettings", "isHighQualityEnabledForVideoQuality:wifiOn:", (IMP)xvm_highQuality);
    }
    if (b) {
        XVM_Swizzle("T1VideoBitRateManager", "currentBitrateForMp4VariantSelectionWithAutoplaying:", (IMP)xvm_bitrate);
        XVM_Swizzle("T1VideoBitRateManager", "currentPreferredPeakBitRateWithAutoplaying:", (IMP)xvm_peak);
    }
    gInstalled = YES;
    return YES;
}

__attribute__((constructor)) static void XVM_Init(void) {
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        for (int i = 0; i < 120; i++) {
            if (XVM_Install()) return;
            [NSThread sleepForTimeInterval:0.5];
        }
    });
}
