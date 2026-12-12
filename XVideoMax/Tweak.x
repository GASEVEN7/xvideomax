#import <Foundation/Foundation.h>
#import <objc/runtime.h>

__attribute__((constructor)) static void XVM_Init(void) {
    NSLog(@"[XVM] loaded, no hooks installed");
}
