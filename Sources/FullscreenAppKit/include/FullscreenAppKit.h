#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Declaration only. The implementation lives in AppKit.
@interface NSWindow (FullscreenTileFrame)
- (NSRect)_visibleTileFrameForFullScreen NS_SWIFT_NAME(visibleFullscreenTileFrame());
@end

BOOL LFSHasTileFrameAPI(void);

NS_ASSUME_NONNULL_END
