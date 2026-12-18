#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Declaration only. The implementation lives in AppKit.
@interface NSWindow (FullscreenTileFrame)
- (NSRect)_visibleTileFrameForFullScreen NS_SWIFT_NAME(visibleFullscreenTileFrame());
@end

BOOL LFSHasTileFrameAPI(void);
/// Only for this process's own fullscreen window.
BOOL LFSRevealWindowControls(NSWindow *window, BOOL reveal);

NS_ASSUME_NONNULL_END
