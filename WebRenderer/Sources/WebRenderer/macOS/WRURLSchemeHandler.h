#pragma once

#import <Foundation/Foundation.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

// Serves the wallpaper directory over a custom URL scheme (we-wallpaper://)
@interface WRURLSchemeHandler : NSObject <WKURLSchemeHandler>

// Set before the first request (before -[WKWebView loadRequest:]). The handler
// is registered on the WKWebViewConfiguration at init time, before the workshop
// directory is known, so this is updated in openWallpaper.
@property (nonatomic, copy) NSString *baseDirectory;
@property (nonatomic, copy) NSArray<NSString *> *overlayDirectories;
@property (nonatomic, assign) BOOL loadFromMemory;

// Drops all bytes retained by memory mode. Called before opening a new wallpaper.
- (void)clearMemoryCache;

- (instancetype)init;
- (instancetype)initWithBaseDirectory:(NSString *)baseDirectory;

@end

NS_ASSUME_NONNULL_END
