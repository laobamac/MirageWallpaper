#pragma once

#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

// WRDesktopInputForwarder — feeds real desktop mouse events to a wallpaper
@interface WRDesktopInputForwarder : NSObject

- (instancetype)initWithWebView:(WKWebView *)webView screen:(NSScreen *)screen NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)start;
- (void)stop;
- (void)setPaused:(BOOL)paused;

// All forwarded coordinates are normalized against this screen's frame, so it
// has to be re-resolved whenever the display configuration changes.
- (void)updateScreen:(NSScreen *)screen;

@end

NS_ASSUME_NONNULL_END
