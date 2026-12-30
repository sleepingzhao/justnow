#pragma once
#import <AppKit/AppKit.h>

// Older SDKs lack the declaration of this public macOS 27 NSView method.
// AppKit provides the implementation. Swift guards the call at runtime.
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 270000
NS_ASSUME_NONNULL_BEGIN
@interface NSView (JustNowGestureDragging)
- (nullable NSDraggingSession *)beginDraggingSessionWithItems:(NSArray<NSDraggingItem *> *)items
                                                     gesture:(NSGestureRecognizer *)gesture
                                                      source:(id<NSDraggingSource>)source
    NS_SWIFT_NAME(beginDraggingSession(items:gesture:source:)) API_AVAILABLE(macos(27.0));
@end
NS_ASSUME_NONNULL_END
#endif
