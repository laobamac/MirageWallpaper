#pragma once

#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

@class WRManifest;
@class WRAudioTap;

// Egress policy for the untrusted wallpaper page. The navigation delegate only
typedef NS_ENUM(NSInteger, WRNetworkPolicy) {
    // Default. Does not block — logs every remote request to stderr so the
    // wallpaper corpus can be audited before the default is tightened.
    WRNetworkPolicyObserve = 0,
    // WKContentRuleList denying everything but we-wallpaper:/about:/data:/blob:.
    WRNetworkPolicyBlock,
    // Legacy behaviour: unrestricted, and silent about it.
    WRNetworkPolicyAllow,
};

typedef struct {
    BOOL enableInspector;            // webView.inspectable — Safari Web Inspector
    BOOL enableAudioSpectrum;        // start WRAudioTap for wallpaperRegisterAudioListener
    BOOL enableAudioPlayback;        // allow media autoplay with sound
    BOOL initiallySuspendsMediaPlayback; // host barrier completed before first navigation
    BOOL screenSaverMode;
    float brightness;
    float contrast;
    float saturation;
    float initialVolume;             // master volume 0..1 (applied via "audio" property)
    int  frameRate;                  // target fps (0 or ≥60 ⇒ no throttle)
    BOOL loadFromMemory;             // cache wallpaper resource bytes for process lifetime
    WRNetworkPolicy networkPolicy;   // egress control for untrusted page script
    NSString *_Nullable userAgent;   // nil ⇒ Chrome-on-mac default
    NSArray<NSString *> *_Nullable assetOverlayDirectories;
} WREngineConfig;

// Owns a WKWebView and implements the Wallpaper Engine web-wallpaper host
@interface WebRendererEngine : NSObject <WKNavigationDelegate>

+ (WREngineConfig)defaultConfig;

- (instancetype)initWithFrame:(NSRect)frame config:(WREngineConfig)config;

@property (nonatomic, strong, readonly) WKWebView *webView;
/// Called when page listener demand changes. The value is false while paused.
@property (nonatomic, copy, nullable) void (^audioSpectrumDemandHandler)(BOOL needed);
/// Called once after navigation has finished and WebKit has produced a composited
/// snapshot. Desktop hosts use this to keep replacement windows hidden until the
/// page can actually be presented.
@property (nonatomic, copy, nullable) void (^contentReadyHandler)(void);
@property (nonatomic, copy, nullable) void (^loadFailureHandler)(NSError *error);

// Load via we-wallpaper://wallpaper/<entry> (served by WRURLSchemeHandler).
- (void)openWallpaper:(WRManifest *)manifest;

// wallpaperPropertyListener.applyUserProperties({key: {value: ...}}).
- (void)applyUserProperty:(NSString *)key value:(id)value;
- (void)applyUserProperties:(NSDictionary<NSString *, id> *)properties generation:(NSString *)generation;

// Freezes page animation clocks, timers, CSS animations and playing media, then
// calls wallpaperPropertyListener.setPaused (the Wallpaper Engine contract).
- (void)setPaused:(BOOL)paused;

// Master volume: applies the "audio" property + mutes/unmutes registered streams.
- (void)setVolume:(float)volume;
- (void)setMuted:(BOOL)muted;
- (void)setPlaybackVolume:(float)volume muted:(BOOL)muted paused:(BOOL)paused;

// Host-level media barrier. Unlike JavaScript muting, WebKit guarantees that a
// suspended page cannot resume HTML media or WebAudio until the paired NO call
// completes. Desktop lifecycle events must wait for this completion.
- (void)setHostMediaPlaybackSuspended:(BOOL)suspended
                            completion:(void (^ _Nullable)(void))completion;

// Injects a requestAnimationFrame throttle shim when fps < 60 (no native
// equivalent of CEF's SetWindowlessFrameRate).
- (void)setFrameRate:(int)fps;
- (void)setColorAdjustment:(NSDictionary *)adjustment;

- (void)startAudioSpectrum;
- (void)stopAudioSpectrum;
- (void)pushAudioSpectrum:(NSArray<NSNumber *> *)spectrum;

// Writes a still of what the page currently shows to `path` (HEIC, falling back
- (void)takeSnapshotToPath:(NSString *)path
                completion:(void (^)(BOOL ok))completion;

@end

NS_ASSUME_NONNULL_END
