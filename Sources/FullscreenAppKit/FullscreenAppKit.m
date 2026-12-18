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

@protocol LFSFullscreenContent <NSObject>
- (id)menuBarCompanionController;
@end

@protocol LFSCompanion <NSObject>
- (void)setMenuBarRevealTarget:(double)menu toolbarRevealTarget:(double)toolbar duration:(double)duration;
@end

@interface NSWindow (LFSFullscreenContent)
- (id<LFSFullscreenContent>)_fullScreenContentController;
@end

static BOOL LFSHasObjectGetter(id object, SEL selector) {
    if (![object respondsToSelector:selector]) return NO;
    Method method = class_getInstanceMethod([object class], selector);
    if (!method || method_getNumberOfArguments(method) != 2) return NO;
    char type[64] = {0};
    method_getReturnType(method, type, sizeof(type));
    return type[0] == '@';
}

BOOL LFSRevealWindowControls(NSWindow *window, BOOL reveal) {
    if (!(window.styleMask & NSWindowStyleMaskFullScreen) ||
        !LFSHasObjectGetter(window, @selector(_fullScreenContentController))) return NO;
    id<LFSFullscreenContent> content = [window _fullScreenContentController];
    if (!LFSHasObjectGetter(content, @selector(menuBarCompanionController))) return NO;
    id<LFSCompanion> companion = [content menuBarCompanionController];
    SEL action = @selector(setMenuBarRevealTarget:toolbarRevealTarget:duration:);
    if (![companion respondsToSelector:action]) return NO;
    Method method = class_getInstanceMethod([companion class], action);
    if (!method || method_getNumberOfArguments(method) != 5) return NO;
    char result[32] = {0};
    method_getReturnType(method, result, sizeof(result));
    if (strcmp(result, @encode(void))) return NO;
    for (unsigned i = 2; i < 5; i++) {
        char type[32] = {0};
        method_getArgumentType(method, i, type, sizeof(type));
        if (strcmp(type, @encode(double))) return NO;
    }
    double target = reveal ? 1 : 0;
    double duration = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? 0 : 0.16;
    [companion setMenuBarRevealTarget:target toolbarRevealTarget:target duration:duration];
    return YES;
}
