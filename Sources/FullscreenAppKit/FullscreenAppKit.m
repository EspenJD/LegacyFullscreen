#import "FullscreenAppKit.h"
#import <objc/runtime.h>
#include <string.h>

BOOL LFSHasTileFrameAPI(void) {
    Method method = class_getInstanceMethod(NSWindow.class, @selector(_visibleTileFrameForFullScreen));
    if (!method || method_getNumberOfArguments(method) != 2) return NO;
    char result[128] = {0};
    method_getReturnType(method, result, sizeof(result));
    return strcmp(result, @encode(NSRect)) == 0;
}
