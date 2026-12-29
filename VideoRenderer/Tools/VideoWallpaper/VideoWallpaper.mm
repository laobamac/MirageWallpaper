// VideoWallpaper — desktop wallpaper host for Wallpaper Engine video wallpapers.
//
// Usage:
//   VideoWallpaper <wallpaper-dir> [--screen N] [--volume 0..1] [--muted]
//                  [--fill cover|contain|stretch] [--run-seconds N]

#import <AppKit/AppKit.h>
#import <CoreGraphics/CGWindowLevel.h>

#import "ControlChannel.h"
#import "VideoManifest.h"
#import "VideoRendererEngine.h"

#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <pthread.h>
#include <sys/event.h>
#include <sys/syslimits.h>
#include <sys/types.h>
#include <unistd.h>

struct WallpaperArgs {
    const char *workshop = nullptr;
    int screen = 0;
    CGDirectDisplayID displayID = 0;
    float volume = 1.0f;
    BOOL muted = NO;
    int runSeconds = 0;
    VRVideoFillMode fillMode = VRVideoFillModeCover;
    VRColorAdjustment colorAdjustment { 1, 1, 1 };
    double positionX = 0.5;
    double positionY = 0.5;
    BOOL controlStdin = NO;
    BOOL deferredShow = NO;
    BOOL loadFromMemory = NO;
    BOOL hdrEnabled = NO;
    BOOL sharedHost = NO;
    BOOL image = NO;
    BOOL blurPortrait = NO;
};

// Orphan guard: if Mirage.app crashes or is force-quit, a renderer left behind
// keeps drawing a full-screen desktop-level window the user cannot close.
// EVFILT_PROC/NOTE_EXIT on the parent is the reliable macOS signal; the
// getppid() poll afterwards covers the case where kqueue registration fails
// (e.g. the parent already exited) and doubles as the fallback.
static void *MirageParentWatchdogMain(void *context) {
    pid_t parent = (pid_t)(intptr_t)context;
    int kq = kqueue();
    if (kq >= 0) {
        struct kevent change;
        EV_SET(&change, (uintptr_t)parent, EVFILT_PROC, EV_ADD | EV_ENABLE, NOTE_EXIT, 0, NULL);
        if (kevent(kq, &change, 1, NULL, 0, NULL) == 0) {
            struct kevent event;
            for (;;) {
                int n = kevent(kq, NULL, 0, &event, 1, NULL);
                if (n > 0) break;                    // parent exited
                if (n < 0 && errno != EINTR) break;  // fall through to polling
            }
        }
        close(kq);
    }
    while (getppid() == parent) {
        sleep(1);
    }
    fprintf(stderr, "VideoWallpaper: parent process %d exited; shutting down\n", (int)parent);
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp terminate:nil];
    });
    // If the main thread is wedged, do not leave an undismissable window up.
    sleep(2);
    _exit(0);
    return NULL;
}

static void MirageStartParentWatchdog(void) {
    pid_t parent = getppid();
    if (parent <= 1) return; // already orphaned / no parent to watch
    pthread_t thread;
    if (pthread_create(&thread, NULL, MirageParentWatchdogMain,
                       (void *)(intptr_t)parent) == 0) {
        pthread_detach(thread);
    }
}

// Events are emitted from the main thread. With a blocking stdout a parent that
// stops draining the pipe fills the 64 KiB buffer and freezes playback, so the
// descriptor is switched to non-blocking and events are DROPPED rather than
// allowed to stall the renderer. The all-or-nothing guarantee for such a write
// only holds up to PIPE_BUF — 512 bytes on Darwin, NOT the 64 KiB pipe
// capacity. A longer line (video-error carries AVFoundation's error text, which
// runs past 400 bytes once an NSOSStatusErrorDomain string is folded in) can
// come back SHORT, and a truncated JSON line desyncs the parent's line parser
// for every event after it. Payloads are therefore clamped below PIPE_BUF.
static const size_t kMirageMaxEventLine = PIPE_BUF; // 512 on Darwin
static const NSUInteger kMirageMaxEventStringBytes = 256;

static void MirageMakeStdoutNonBlocking(void) {
    int flags = fcntl(STDOUT_FILENO, F_GETFL, 0);
    if (flags != -1) fcntl(STDOUT_FILENO, F_SETFL, flags | O_NONBLOCK);
}

// Cuts on a composed-character boundary: slicing UTF-16 units blindly can split
// a surrogate pair and yield a string NSJSONSerialization refuses to encode.
static NSString *MirageClampEventString(NSString *value) {
    if ([value lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= kMirageMaxEventStringBytes) {
        return value;
    }
    NSUInteger cut = MIN(value.length, kMirageMaxEventStringBytes);
    while (cut > 0) {
        cut = [value rangeOfComposedCharacterSequenceAtIndex:cut - 1].location;
        NSString *head = [value substringToIndex:cut];
        if ([head lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= kMirageMaxEventStringBytes - 3) {
            return [head stringByAppendingString:@"..."];
        }
    }
    return @"...";
}

static void MirageEmitEvent(NSDictionary *event) {
    // Error text is attacker-influenced and unbounded, so every string value is
    // clamped before serialising; that also bounds the line itself.
    NSMutableDictionary *clamped = [event mutableCopy];
    for (id key in event) {
        NSString *value = event[key];
        if (![value isKindOfClass:[NSString class]]) continue;
        clamped[key] = MirageClampEventString(value);
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:clamped options:0 error:nil];
    if (data == nil) return;
    if (data.length + 1 > kMirageMaxEventLine) {
        // JSON escaping can still expand a clamped payload past PIPE_BUF.
        // Dropping the event whole is the only outcome that cannot corrupt the
        // stream for the events that follow it.
        fprintf(stderr, "VideoWallpaper: dropping oversized event line (%lu bytes)\n",
                (unsigned long)data.length);
        return;
    }
    NSMutableData *line = [data mutableCopy];
    [line appendBytes:"\n" length:1];
    const uint8_t *cursor = (const uint8_t *)line.bytes;
    size_t remaining = line.length;
    while (remaining > 0) {
        ssize_t written = write(STDOUT_FILENO, cursor, remaining);
        if (written > 0) {
            cursor += written;
            remaining -= (size_t)written;
            continue;
        }
        if (written < 0 && errno == EINTR) continue;
        break; // EAGAIN at offset 0 (parent not draining) or error: drop it
    }
    if (remaining > 0 && remaining < line.length) {
        // Unreachable for a line <= PIPE_BUF, but a half-written line would
        // corrupt every event after it: terminate it so the parent resyncs.
        ssize_t ignored = write(STDOUT_FILENO, "\n", 1);
        (void)ignored;
    }
}

static void PrintUsage(const char *argv0) {
    fprintf(stderr,
        "Usage: %s <wallpaper-dir> [options]\n\n"
        "Options:\n"
        "  --screen N             screen index to cover (default 0 = main)\n"
        "  --display-id N         Core Graphics display ID to cover\n"
        "  --volume 0..1          audio volume (default 1.0)\n"
        "  --muted                start muted\n"
        "  --fill MODE            cover | contain | stretch (default cover)\n"
        "  --blur-portrait        blur side gaps of fitted portrait images\n"
        "  --position-x N         horizontal crop position 0..1 (default 0.5)\n"
        "  --position-y N         vertical crop position 0..1 (default 0.5)\n"
        "  --control-stdin        accept live JSON control commands on stdin\n"
        "  --deferred-show        keep the window hidden until an activate command\n"
        "  --load-from-memory     keep the video bytes in memory\n"
        "  --hdr                  enable HDR output on EDR-capable displays\n"
        "  --run-seconds N        exit after N seconds (test helper)\n"
        "  -h, --help             show this help\n",
        argv0);
}

static BOOL ParseFillMode(const char *value, VRVideoFillMode &out) {
    if (strcmp(value, "cover") == 0) {
        out = VRVideoFillModeCover;
        return YES;
    }
    if (strcmp(value, "contain") == 0 || strcmp(value, "fit") == 0) {
        out = VRVideoFillModeContain;
        return YES;
    }
    if (strcmp(value, "stretch") == 0) {
        out = VRVideoFillModeStretch;
        return YES;
    }
    return NO;
}

static BOOL ParseArgs(int argc, char **argv, WallpaperArgs &out) {
    for (int i = 1; i < argc; ++i) {
        const char *arg = argv[i];
        auto take = [&](int &i, const char *opt) -> const char * {
            if (i + 1 >= argc) {
                fprintf(stderr, "%s requires a value\n", opt);
                return nullptr;
            }
            return argv[++i];
        };
        if (strcmp(arg, "-h") == 0 || strcmp(arg, "--help") == 0) {
            PrintUsage(argv[0]);
            exit(0);
        } else if (strcmp(arg, "--screen") == 0) {
            const char *v = take(i, arg); if (!v) return NO; out.screen = atoi(v);
        } else if (strcmp(arg, "--display-id") == 0) {
            const char *v = take(i, arg); if (!v) return NO;
            char *end = nullptr;
            unsigned long value = strtoul(v, &end, 10);
            if (end == v || *end != '\0' || value == 0 || value > UINT32_MAX) return NO;
            out.displayID = (CGDirectDisplayID)value;
        } else if (strcmp(arg, "--volume") == 0) {
            const char *v = take(i, arg); if (!v) return NO; out.volume = strtof(v, nullptr);
        } else if (strcmp(arg, "--brightness") == 0 || strcmp(arg, "--contrast") == 0 || strcmp(arg, "--saturation") == 0) {
            const char *v = take(i, arg); if (!v) return NO;
            char *end = nullptr;
            float value = strtof(v, &end);
            if (end == v || *end != '\0' || !std::isfinite(value)) return NO;
            value = fminf(2, fmaxf(0, value));
            if (strcmp(arg, "--brightness") == 0) out.colorAdjustment.brightness = value;
            else if (strcmp(arg, "--contrast") == 0) out.colorAdjustment.contrast = value;
            else out.colorAdjustment.saturation = value;
        } else if (strcmp(arg, "--image") == 0) {
            out.image = YES;
        } else if (strcmp(arg, "--shared-host") == 0) {
            out.sharedHost = YES;
        } else if (strcmp(arg, "--muted") == 0) {
            out.muted = YES;
        } else if (strcmp(arg, "--blur-portrait") == 0) {
            out.blurPortrait = YES;
        } else if (strcmp(arg, "--fill") == 0) {
            const char *v = take(i, arg); if (!v || !ParseFillMode(v, out.fillMode)) return NO;
        } else if (strcmp(arg, "--position-x") == 0 || strcmp(arg, "--position-y") == 0) {
            const char *v = take(i, arg); if (!v) return NO;
            char *end = nullptr;
            double value = strtod(v, &end);
            if (end == v || *end != '\0' || !std::isfinite(value)) return NO;
            (strcmp(arg, "--position-x") == 0 ? out.positionX : out.positionY) = fmin(fmax(value, 0.0), 1.0);
        } else if (strcmp(arg, "--run-seconds") == 0) {
            const char *v = take(i, arg); if (!v) return NO; out.runSeconds = atoi(v);
        } else if (strcmp(arg, "--control-stdin") == 0) {
            out.controlStdin = YES;
        } else if (strcmp(arg, "--deferred-show") == 0) {
            out.deferredShow = YES;
        } else if (strcmp(arg, "--load-from-memory") == 0) {
            out.loadFromMemory = YES;
        } else if (strcmp(arg, "--hdr") == 0) {
            out.hdrEnabled = YES;
        } else if (arg[0] == '-') {
            fprintf(stderr, "unknown option: %s\n", arg);
            return NO;
        } else {
            if (out.workshop == nullptr) out.workshop = arg;
            else {
                fprintf(stderr, "unexpected positional argument: %s\n", arg);
                return NO;
            }
        }
    }
    if (out.workshop == nullptr) {
        PrintUsage(argv[0]);
        return NO;
    }
    if (out.screen < 0) out.screen = 0;
    if (out.volume < 0.0f) out.volume = 0.0f;
    if (out.volume > 1.0f) out.volume = 1.0f;
    if (out.runSeconds < 0) out.runSeconds = 0;
    return YES;
}

@interface VideoWallpaperWindow : NSWindow
@end

@implementation VideoWallpaperWindow
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
- (NSRect)constrainFrameRect:(NSRect)frameRect toScreen:(NSScreen *)screen { return frameRect; }
@end

@interface VideoWallpaperAppDelegate : NSObject <NSApplicationDelegate>
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) VRPictureView *picture;
@property (nonatomic, strong) VRVideoRendererEngine *engine;
@property (nonatomic, strong) MirageControlChannel *control;
@property (nonatomic, assign) CGDirectDisplayID displayID;
@property (nonatomic, assign) BOOL deferredShow;
@property (nonatomic, assign) BOOL prepared;
@property (nonatomic, assign) BOOL playbackDeferred;
@property (nonatomic, assign) NSUInteger visibilityEpoch;
@property (nonatomic, assign) BOOL sharedPresentation;
@property (nonatomic, copy) void (^eventHandler)(NSDictionary *);
@property (nonatomic, copy) void (^disconnectHandler)(void);
- (void)emitEvent:(NSDictionary *)event;
- (void)observeScreenParameterChanges;
- (void)contentDidBecomeReady;
- (void)activateWindowDeferringPlayback:(BOOL)deferPlayback;
- (void)commitActivation;
- (void)deactivateWindowKeepingVisible:(BOOL)keepVisible;
- (void)prepareActivationForEpoch:(NSUInteger)epoch attempts:(NSInteger)attempts;
- (void)beginActivationFailureForEpoch:(NSUInteger)epoch;
- (void)confirmActivationFailureForEpoch:(NSUInteger)epoch attempts:(NSInteger)attempts;
@end

@implementation VideoWallpaperAppDelegate

- (void)emitEvent:(NSDictionary *)event {
    if (self.eventHandler) self.eventHandler(event);
    else MirageEmitEvent(event);
}

static NSScreen *MirageScreenForDisplayID(CGDirectDisplayID displayID) {
    for (NSScreen *screen in NSScreen.screens) {
        NSNumber *number = screen.deviceDescription[@"NSScreenNumber"];
        if (number != nil && number.unsignedIntValue == displayID) return screen;
    }
    return nil;
}

static BOOL MirageNearlyEqual(CGFloat lhs, CGFloat rhs) {
    return std::abs(lhs - rhs) <= 0.5;
}

static BOOL MirageRectMatches(CGRect lhs, CGRect rhs) {
    return MirageNearlyEqual(CGRectGetMinX(lhs), CGRectGetMinX(rhs)) &&
           MirageNearlyEqual(CGRectGetMinY(lhs), CGRectGetMinY(rhs)) &&
           MirageNearlyEqual(CGRectGetWidth(lhs), CGRectGetWidth(rhs)) &&
           MirageNearlyEqual(CGRectGetHeight(lhs), CGRectGetHeight(rhs));
}

static BOOL MirageNSRectMatches(NSRect lhs, NSRect rhs) {
    return MirageNearlyEqual(NSMinX(lhs), NSMinX(rhs)) &&
           MirageNearlyEqual(NSMinY(lhs), NSMinY(rhs)) &&
           MirageNearlyEqual(NSWidth(lhs), NSWidth(rhs)) &&
           MirageNearlyEqual(NSHeight(lhs), NSHeight(rhs));
}

static BOOL MirageSizeMatches(NSSize lhs, NSSize rhs) {
    return MirageNearlyEqual(lhs.width, rhs.width) &&
           MirageNearlyEqual(lhs.height, rhs.height);
}

static BOOL MirageWindowServerState(NSWindow *window, CGRect *bounds,
                                    BOOL *onscreen, double *alpha) {
    if (window == nil || window.windowNumber <= 0) return NO;
    CFArrayRef windows = CGWindowListCopyWindowInfo(
        kCGWindowListOptionIncludingWindow, (CGWindowID)window.windowNumber);
    if (windows == NULL || CFArrayGetCount(windows) != 1) {
        if (windows != NULL) CFRelease(windows);
        return NO;
    }
    CFDictionaryRef info = (CFDictionaryRef)CFArrayGetValueAtIndex(windows, 0);
    CFDictionaryRef encoded = (CFDictionaryRef)CFDictionaryGetValue(info, kCGWindowBounds);
    BOOL hasBounds = encoded != NULL && CGRectMakeWithDictionaryRepresentation(encoded, bounds);
    CFBooleanRef visible = (CFBooleanRef)CFDictionaryGetValue(info, kCGWindowIsOnscreen);
    *onscreen = visible != NULL && CFBooleanGetValue(visible);
    CFNumberRef opacity = (CFNumberRef)CFDictionaryGetValue(info, kCGWindowAlpha);
    *alpha = 0.0;
    if (opacity != NULL) CFNumberGetValue(opacity, kCFNumberDoubleType, alpha);
    CFRelease(windows);
    return hasBounds;
}

- (BOOL)normalizeGeometry {
    NSScreen *screen = MirageScreenForDisplayID(self.displayID);
    if (screen == nil || NSWidth(screen.frame) <= 0 || NSHeight(screen.frame) <= 0) return NO;
    [self.engine updateDynamicRangeForScreen:screen];
    if (!MirageNSRectMatches(self.window.frame, screen.frame)) {
        [self.window setFrame:screen.frame display:YES];
    }
    NSView *content = self.window.contentView;
    if (content == nil) return NO;
    content.frame = NSMakeRect(0, 0, NSWidth(screen.frame), NSHeight(screen.frame));
    [content layoutSubtreeIfNeeded];
    CGRect bounds = CGRectZero;
    BOOL onscreen = NO;
    double alpha = 0.0;
    return MirageNSRectMatches(self.window.frame, screen.frame) &&
           MirageSizeMatches(content.bounds.size, screen.frame.size) &&
           MirageWindowServerState(self.window, &bounds, &onscreen, &alpha) &&
           MirageRectMatches(bounds, CGDisplayBounds(self.displayID));
}

- (BOOL)visibleStateMatches:(BOOL)visible {
    if (visible && (![self normalizeGeometry] || !(self.picture || self.engine.presentationReady))) return NO;
    if (!visible && (self.window.isVisible || self.window.alphaValue > 0.001)) return NO;
    CGRect bounds = CGRectZero;
    BOOL onscreen = NO;
    double alpha = 0.0;
    if (!MirageWindowServerState(self.window, &bounds, &onscreen, &alpha)) return !visible;
    if (visible) {
        return self.window.isVisible && onscreen && self.window.alphaValue >= 0.999 && alpha >= 0.999;
    }
    return !self.window.isVisible && !onscreen && self.window.alphaValue <= 0.001 && alpha <= 0.001;
}

- (void)confirmVisible:(BOOL)visible epoch:(NSUInteger)epoch attempts:(NSInteger)attempts {
    if (epoch != self.visibilityEpoch) return;
    if ([self visibleStateMatches:visible]) {
        if (visible) {
            [self emitEvent:@{ @"event": self.playbackDeferred ? @"presented" : @"activated",
                               @"window_id": @(self.window.windowNumber) }];
        } else {
            [self emitEvent:@{ @"event": @"deactivated" }];
        }
        return;
    }
    if (attempts <= 0) {
        if (visible) {
            [self beginActivationFailureForEpoch:epoch];
        }
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        [self confirmVisible:visible epoch:epoch attempts:attempts - 1];
    });
}

- (void)beginActivationFailureForEpoch:(NSUInteger)epoch {
    if (epoch != self.visibilityEpoch) return;
    self.playbackDeferred = NO;
    if (!self.sharedPresentation) {
        [self.engine setMuted:YES];
        [self.engine pause];
    }
    self.window.alphaValue = 0.0;
    [self.window orderOut:nil];
    [self confirmActivationFailureForEpoch:epoch attempts:200];
}

- (void)confirmActivationFailureForEpoch:(NSUInteger)epoch attempts:(NSInteger)attempts {
    if (epoch != self.visibilityEpoch) return;
    if ([self visibleStateMatches:NO]) {
        [self emitEvent:@{ @"event": @"activation-failed" }];
        return;
    }
    if (attempts <= 0) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        [self confirmActivationFailureForEpoch:epoch attempts:attempts - 1];
    });
}

- (void)contentDidBecomeReady {
    if (self.prepared) return;
    self.prepared = YES;
    [self emitEvent:@{ @"event": @"prepared", @"window_id": @(self.window.windowNumber) }];
}

- (void)activateWindowDeferringPlayback:(BOOL)deferPlayback {
    if (!self.prepared) {
        self.visibilityEpoch += 1;
        [self beginActivationFailureForEpoch:self.visibilityEpoch];
        return;
    }
    self.visibilityEpoch += 1;
    self.playbackDeferred = deferPlayback;
    NSUInteger epoch = self.visibilityEpoch;
    self.window.alphaValue = 0.0;
    [self.window orderFrontRegardless];
    [self prepareActivationForEpoch:epoch attempts:200];
}

- (void)commitActivation {
    if (!self.playbackDeferred) return;
    self.playbackDeferred = NO;
    self.visibilityEpoch += 1;
    [self confirmVisible:YES epoch:self.visibilityEpoch attempts:200];
}

- (void)prepareActivationForEpoch:(NSUInteger)epoch attempts:(NSInteger)attempts {
    if (epoch != self.visibilityEpoch) return;
    if ([self normalizeGeometry] && (self.picture || self.engine.presentationReady)) {
        self.window.alphaValue = 1.0;
        [self.window displayIfNeeded];
        [self confirmVisible:YES epoch:epoch attempts:200];
        return;
    }
    if (attempts <= 0) {
        [self beginActivationFailureForEpoch:epoch];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        [self prepareActivationForEpoch:epoch attempts:attempts - 1];
    });
}

- (void)deactivateWindowKeepingVisible:(BOOL)keepVisible {
    self.visibilityEpoch += 1;
    self.playbackDeferred = keepVisible;
    NSUInteger epoch = self.visibilityEpoch;
    if (!self.sharedPresentation) {
        [self.engine setMuted:YES];
        [self.engine pause];
    }
    if (keepVisible) {
        [self emitEvent:@{ @"event": @"quiesced" }];
        return;
    }
    self.window.alphaValue = 0.0;
    [self.window orderOut:nil];
    [self confirmVisible:NO epoch:epoch attempts:200];
}
- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [self.engine pause];
}

// The window frame was captured once at launch, so a resolution change,
// display rearrangement or unplug/replug left it stale.
- (void)observeScreenParameterChanges {
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(screenParametersDidChange:)
                                               name:NSApplicationDidChangeScreenParametersNotification
                                             object:nil];
}

- (void)screenParametersDidChange:(NSNotification *)note {
    (void)note;
    NSScreen *screen = MirageScreenForDisplayID(self.displayID);
    if (screen == nil) {
        [self.window orderOut:nil];
        if (self.disconnectHandler) self.disconnectHandler();
        else [NSApp terminate:nil];
        return;
    }
    [self.engine updateDynamicRangeForScreen:screen];
    NSRect frame = screen.frame;
    if (NSWidth(frame) <= 0 || NSHeight(frame) <= 0) return;
    if (NSEqualRects(self.window.frame, frame)) return;
    fprintf(stderr, "VideoWallpaper: screen parameters changed; resizing to %.0fx%.0f at (%.0f,%.0f)\n",
            NSWidth(frame), NSHeight(frame), NSMinX(frame), NSMinY(frame));
    [self.window setFrame:frame display:YES];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
@end

// Shared video hosts keep transport/process ownership separate from each
// desktop endpoint. All state below is confined to the AppKit main thread.
@interface MirageSharedVideoSession : NSObject
@property (nonatomic, strong) VRVideoRendererEngine *engine;
@property (nonatomic, copy) NSString *key;
@property (nonatomic, assign) VRVideoEngineConfig config;
@property (nonatomic, assign) float speed;
@property (nonatomic, assign) BOOL paused;
@property (nonatomic, assign) BOOL ready;
@property (nonatomic, assign) BOOL decoded;
@property (nonatomic, assign) BOOL seekComplete;
@property (nonatomic, assign) BOOL failed;
@property (nonatomic, assign) double progress;
@property (nonatomic, assign) BOOL transcoding;
@end
@implementation MirageSharedVideoSession
@end

@interface MirageSharedVideoEndpoint : NSObject
@property (nonatomic, copy) NSString *token;
@property (nonatomic, strong) VideoWallpaperAppDelegate *presentation;
@property (nonatomic, strong) MirageSharedVideoSession *session;
@property (nonatomic, strong) MirageSharedVideoSession *displayedSession;
@property (nonatomic, strong) VRVideoRendererEngine *pendingView;
@property (nonatomic, assign) VRVideoEngineConfig config;
@property (nonatomic, assign) float speed;
@property (nonatomic, assign) BOOL paused;
@property (nonatomic, assign) BOOL active;
@property (nonatomic, assign) BOOL visible;
@property (nonatomic, assign) BOOL detaching;
@property (nonatomic, assign) BOOL waitingForActivation;
@property (nonatomic, assign) BOOL deferPlayback;
@property (nonatomic, assign) NSUInteger revision;
@end
@implementation MirageSharedVideoEndpoint
@end

static BOOL IsPlaybackPolicyCommand(NSString *command) {
    return [command isEqual:@"power"] || [command isEqual:@"pause"] ||
           [command isEqual:@"resume"] || [command isEqual:@"play"] ||
           [command isEqual:@"volume"] || [command isEqual:@"muted"];
}

@interface MirageSharedVideoHost : NSObject <NSApplicationDelegate>
@property (nonatomic, strong) NSMutableDictionary<NSString *, MirageSharedVideoEndpoint *> *endpoints;
@property (nonatomic, strong) NSMutableArray<MirageSharedVideoSession *> *sessions;
@property (nonatomic, strong) MirageControlChannel *control;
@property (nonatomic, strong) VRVideoManifest *manifest;
@property (nonatomic, assign) BOOL reconcileScheduled;
- (void)handleCommand:(NSDictionary *)command;
@end

@implementation MirageSharedVideoHost
- (instancetype)init {
    if ((self = [super init])) {
        _endpoints = [NSMutableDictionary dictionary];
        _sessions = [NSMutableArray array];
    }
    return self;
}
- (void)emit:(NSDictionary *)event token:(NSString *)token {
    NSMutableDictionary *message = [event mutableCopy];
    message[@"endpoint"] = token;
    MirageEmitEvent(message);
}
- (void)broadcast:(NSDictionary *)event session:(MirageSharedVideoSession *)session activeOnly:(BOOL)activeOnly {
    for (MirageSharedVideoEndpoint *endpoint in self.endpoints.allValues) {
        if (endpoint.session == session && !endpoint.detaching && (!activeOnly || (endpoint.active && endpoint.visible && endpoint.displayedSession == session))) {
            [self emit:event token:endpoint.token];
        }
    }
}
- (NSString *)keyForEndpoint:(MirageSharedVideoEndpoint *)endpoint {
    VRVideoEngineConfig c = endpoint.config;
    return [NSString stringWithFormat:@"%d/%a/%d/%a/%d/%a/%a/%a", c.loadFromMemory,
        (double)endpoint.speed, endpoint.paused, (double)c.initialVolume, c.muted,
        (double)c.colorAdjustment.brightness, (double)c.colorAdjustment.contrast, (double)c.colorAdjustment.saturation];
}
- (void)refreshSessions {
    for (MirageSharedVideoSession *session in self.sessions.copy) {
        BOOL used = NO, playing = NO, preparing = NO, requested = NO;
        for (MirageSharedVideoEndpoint *endpoint in self.endpoints.allValues) {
            if (endpoint.session == session || endpoint.displayedSession == session) used = YES;
            if (endpoint.session == session && !endpoint.detaching) {
                requested = YES;
                if (!endpoint.presentation.prepared || endpoint.pendingView) preparing = YES;
            }
            if (endpoint.displayedSession == session && endpoint.active && endpoint.visible && !endpoint.detaching) playing = YES;
        }
        if (!used) {
            [session.engine setMuted:YES];
            [session.engine pause];
            [self.sessions removeObjectIdenticalTo:session];
            continue;
        }
        if (!requested) {
            [session.engine setMuted:YES];
            [session.engine pause];
            continue;
        }
        // Session policy is immutable. A queued endpoint edit must not briefly
        // change the player still serving its siblings before regrouping.
        [session.engine setVolume:session.config.initialVolume];
        [session.engine setMuted:!playing || session.config.muted || session.paused];
        [session.engine setPlaybackRate:session.speed];
        if ((!session.ready && preparing) || (playing && !session.paused)) [session.engine play];
        else [session.engine pause];
    }
}
- (void)pollEndpoint:(MirageSharedVideoEndpoint *)endpoint revision:(NSUInteger)revision attempts:(NSInteger)attempts {
    if (self.endpoints[endpoint.token] != endpoint || endpoint.detaching || endpoint.revision != revision) return;
    MirageSharedVideoSession *session = endpoint.session;
    if (session.failed) return;
    VRVideoRendererEngine *view = endpoint.pendingView;
    if (session.ready && view.presentationReady) {
        [endpoint.presentation.engine removeFromSuperview];
        view.hidden = NO;
        endpoint.presentation.window.contentView = view;
        endpoint.presentation.engine = view;
        endpoint.pendingView = nil;
        endpoint.displayedSession = session;
        [endpoint.presentation normalizeGeometry];
        [endpoint.presentation contentDidBecomeReady];
        if (endpoint.waitingForActivation) {
            endpoint.waitingForActivation = NO;
            endpoint.active = YES;
            [endpoint.presentation activateWindowDeferringPlayback:endpoint.deferPlayback];
        }
        [self refreshSessions];
        return;
    }
    if (attempts <= 0) {
        [self emit:@{ @"event": @"video-error", @"message": @"shared video presentation produced no frame" }
              token:endpoint.token];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [self pollEndpoint:endpoint revision:revision attempts:attempts - 1];
    });
}
- (MirageSharedVideoSession *)newSessionForEndpoint:(MirageSharedVideoEndpoint *)endpoint {
    MirageSharedVideoSession *session = [MirageSharedVideoSession new];
    session.key = [self keyForEndpoint:endpoint];
    session.config = endpoint.config;
    session.speed = endpoint.speed;
    session.paused = endpoint.paused;
    CMTime previousTime = endpoint.displayedSession.engine.player.currentTime;
    session.seekComplete = !CMTIME_IS_NUMERIC(previousTime) || CMTimeGetSeconds(previousTime) <= 0;
    VRVideoEngineConfig config = endpoint.config;
    config.muted = YES;
    config.autoplay = YES;
    session.engine = [[VRVideoRendererEngine alloc] initWithFrame:NSMakeRect(0, 0, 16, 16) config:config];
    [self.sessions addObject:session];
    __weak MirageSharedVideoHost *weakSelf = self;
    __weak MirageSharedVideoSession *weakSession = session;
    session.engine.firstFrameReadyBlock = ^{
        MirageSharedVideoSession *s = weakSession;
        s.decoded = YES;
        s.ready = s.seekComplete;
        if (!s.seekComplete) {
            [s.engine.player seekToTime:previousTime toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero
                completionHandler:^(BOOL finished) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        MirageSharedVideoSession *current = weakSession;
                        current.seekComplete = YES;
                        current.ready = current.decoded;
                    });
                }];
        }
    };
    session.engine.videoDidEndBlock = ^{
        [weakSelf broadcast:@{ @"event": @"video-did-end" } session:weakSession activeOnly:YES];
    };
    session.engine.videoDidFailBlock = ^(NSString *message) {
        MirageSharedVideoSession *s = weakSession;
        s.failed = YES;
        [weakSelf broadcast:@{ @"event": @"video-error", @"message": message ?: @"video playback failed" }
                    session:s activeOnly:NO];
    };
    session.engine.videoTranscodeProgressBlock = ^(double fraction, BOOL done) {
        MirageSharedVideoSession *s = weakSession;
        s.progress = fraction;
        s.transcoding = !done;
        [weakSelf broadcast:@{ @"event": @"video-transcoding", @"progress": @(fraction), @"done": @(done) }
                    session:s activeOnly:NO];
    };
    NSError *error = nil;
    // Register the endpoint before open: failures can be delivered synchronously.
    endpoint.session = session;
    if (![session.engine openWallpaper:self.manifest error:&error]) {
        session.failed = YES;
        [self emit:@{ @"event": @"video-error", @"message": error.localizedDescription ?: @"video could not be opened" }
              token:endpoint.token];
    }
    return session;
}
- (void)reconcileEndpoint:(MirageSharedVideoEndpoint *)endpoint {
    if (endpoint.detaching) return;
    NSString *key = [self keyForEndpoint:endpoint];
    if ([endpoint.session.key isEqualToString:key]) return;
    MirageSharedVideoSession *session = nil;
    for (MirageSharedVideoSession *candidate in self.sessions) {
        if (!candidate.failed && [candidate.key isEqualToString:key]) { session = candidate; break; }
    }
    if (!session) session = [self newSessionForEndpoint:endpoint];
    endpoint.session = session;
    [endpoint.pendingView removeFromSuperview];
    NSView *content = endpoint.presentation.window.contentView;
    VRVideoRendererEngine *view = [[VRVideoRendererEngine alloc] initWithFrame:content.bounds
        config:endpoint.config playbackOwner:session.engine];
    endpoint.pendingView = view;
    [content addSubview:view];
    // Keep the old presentation visible until the replacement has its own frame.
    view.hidden = endpoint.presentation.prepared;
    __weak MirageSharedVideoHost *weakSelf = self;
    NSString *token = endpoint.token;
    view.positionAvailabilityBlock = ^(BOOL x, BOOL y) {
        [weakSelf emit:@{ @"event": @"position-availability", @"x": @(x), @"y": @(y) } token:token];
    };
    endpoint.revision += 1;
    [self pollEndpoint:endpoint revision:endpoint.revision attempts:15000];
    if (session.transcoding) [self emit:@{ @"event": @"video-transcoding", @"progress": @(session.progress), @"done": @NO } token:token];
}
- (void)scheduleReconcile {
    if (self.reconcileScheduled) return;
    self.reconcileScheduled = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.reconcileScheduled = NO;
        for (MirageSharedVideoEndpoint *endpoint in self.endpoints.allValues) [self reconcileEndpoint:endpoint];
        [self refreshSessions];
    });
}
- (void)finishDetach:(MirageSharedVideoEndpoint *)endpoint {
    if (self.endpoints[endpoint.token] != endpoint) return;
    endpoint.presentation.eventHandler = nil;
    endpoint.presentation.disconnectHandler = nil;
    [endpoint.presentation.window close];
    [self.endpoints removeObjectForKey:endpoint.token];
    [self emit:@{ @"event": @"detached" } token:endpoint.token];
    [self refreshSessions];
}
- (void)attach:(NSDictionary *)command token:(NSString *)token {
    if (self.endpoints[token]) return;
    NSScreen *screen = MirageScreenForDisplayID([command[@"display"] unsignedIntValue]);
    NSError *error = nil;
    NSString *directory = [command[@"directory"] isKindOfClass:NSString.class] ? command[@"directory"] : nil;
    VRVideoManifest *manifest = directory ? [VRVideoManifest loadFromDirectory:directory error:&error] : nil;
    if (!screen || !manifest || (self.manifest && ![self.manifest.videoURL isEqual:manifest.videoURL])) {
        [self emit:@{ @"event": @"video-error", @"message": error.localizedDescription ?: @"shared video target is unavailable" } token:token];
        [self emit:@{ @"event": @"detached" } token:token];
        return;
    }
    self.manifest = manifest;
    MirageSharedVideoEndpoint *endpoint = [MirageSharedVideoEndpoint new];
    endpoint.token = token;
    endpoint.speed = fminf(2, fmaxf(0, [command[@"speed"] floatValue]));
    endpoint.paused = [command[@"paused"] boolValue];
    VRVideoEngineConfig config = [VRVideoRendererEngine defaultConfig];
    config.initialVolume = [command[@"volume"] floatValue];
    config.muted = [command[@"muted"] boolValue];
    config.loadFromMemory = [command[@"memory"] boolValue];
    config.colorAdjustment = VRColorAdjustmentFromDictionary(command[@"colorAdjustment"]);
    config.hdrEnabled = [command[@"hdr"] boolValue];
    if ([command[@"fill"] isKindOfClass:NSString.class]) ParseFillMode([command[@"fill"] UTF8String], config.fillMode);
    config.positionX = [command[@"x"] doubleValue];
    config.positionY = [command[@"y"] doubleValue];
    endpoint.config = config;
    VideoWallpaperAppDelegate *presentation = [VideoWallpaperAppDelegate new];
    presentation.sharedPresentation = YES;
    presentation.displayID = [command[@"display"] unsignedIntValue];
    presentation.window = [[VideoWallpaperWindow alloc] initWithContentRect:screen.frame
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO screen:screen];
    NSWindow *window = presentation.window;
    window.title = manifest.title;
    window.level = CGWindowLevelForKey(kCGDesktopIconWindowLevelKey) - 1;
    window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
    window.opaque = YES; window.backgroundColor = NSColor.blackColor;
    window.alphaValue = 0; window.hasShadow = NO; window.ignoresMouseEvents = YES;
    window.releasedWhenClosed = NO; window.canHide = NO;
    endpoint.presentation = presentation;
    self.endpoints[token] = endpoint;
    __weak MirageSharedVideoHost *weakSelf = self;
    __weak MirageSharedVideoEndpoint *weakEndpoint = endpoint;
    presentation.eventHandler = ^(NSDictionary *event) {
        MirageSharedVideoEndpoint *e = weakEndpoint;
        if (!e) return;
        if ([event[@"event"] isEqual:@"activated"]) {
            e.visible = YES;
            [weakSelf refreshSessions];
        }
        if ([event[@"event"] isEqual:@"activation-failed"]) {
            e.visible = NO;
            e.active = NO;
            [weakSelf refreshSessions];
        }
        [weakSelf emit:event token:token];
        if (e.detaching && [event[@"event"] isEqual:@"deactivated"]) [weakSelf finishDetach:e];
    };
    presentation.disconnectHandler = ^{
        MirageSharedVideoEndpoint *e = weakEndpoint;
        if (e) { e.detaching = YES; e.active = NO; [weakSelf finishDetach:e]; }
    };
    [presentation observeScreenParameterChanges];
    [window orderFrontRegardless];
    [self reconcileEndpoint:endpoint];
    [self refreshSessions];
}
- (void)handleCommand:(NSDictionary *)command {
    NSString *token = [command[@"endpoint"] isKindOfClass:NSString.class] ? command[@"endpoint"] : nil;
    NSString *name = command[@"cmd"];
    if (!token) return;
    if ([name isEqual:@"attach"]) { [self attach:command token:token]; return; }
    MirageSharedVideoEndpoint *endpoint = self.endpoints[token];
    if (!endpoint) {
        if ([name isEqual:@"detach"]) [self emit:@{ @"event": @"detached" } token:token];
        return;
    }
    id value = command[@"value"];
    VRVideoEngineConfig config = endpoint.config;
    if ([name isEqual:@"detach"]) {
        endpoint.detaching = YES; endpoint.active = NO; endpoint.visible = NO; endpoint.waitingForActivation = NO;
        [self refreshSessions];
        [endpoint.presentation deactivateWindowKeepingVisible:NO];
        return;
    }
    if (endpoint.detaching) return;
    if ([name isEqual:@"activate"]) {
        endpoint.deferPlayback = [command[@"deferPlayback"] isKindOfClass:NSNumber.class] &&
                                 [command[@"deferPlayback"] boolValue];
        [self reconcileEndpoint:endpoint];
        if (endpoint.pendingView || !endpoint.presentation.prepared) endpoint.waitingForActivation = YES;
        else {
            endpoint.active = YES;
            [self refreshSessions];
            [endpoint.presentation activateWindowDeferringPlayback:endpoint.deferPlayback];
        }
        return;
    }
    if ([name isEqual:@"commit-activation"]) {
        [endpoint.presentation commitActivation];
        return;
    }
    if ([name isEqual:@"deactivate"] || [name isEqual:@"quiesce"]) {
        BOOL keepVisible = [name isEqual:@"quiesce"];
        if (!keepVisible) endpoint.active = NO;
        endpoint.visible = NO;
        endpoint.waitingForActivation = NO;
        [self refreshSessions];
        [endpoint.presentation deactivateWindowKeepingVisible:keepVisible];
        return;
    }
    if (endpoint.presentation.playbackDeferred && IsPlaybackPolicyCommand(name)) return;
    if ([name isEqual:@"power"]) endpoint.paused = [command[@"state"] isEqual:@"pause"];
    else if ([name isEqual:@"pause"]) endpoint.paused = YES;
    else if ([name isEqual:@"resume"] || [name isEqual:@"play"]) endpoint.paused = NO;
    else if ([name isEqual:@"speed"] && [value isKindOfClass:NSNumber.class]) endpoint.speed = fminf(2, fmaxf(0, [value floatValue]));
    else if ([name isEqual:@"volume"] && [value isKindOfClass:NSNumber.class]) config.initialVolume = fminf(1, fmaxf(0, [value floatValue]));
    else if ([name isEqual:@"muted"] && [value isKindOfClass:NSNumber.class]) config.muted = [value boolValue];
    else if ([name isEqual:@"fillmode"] && [value isKindOfClass:NSString.class]) ParseFillMode([value UTF8String], config.fillMode);
    else if ([name isEqual:@"position"]) { config.positionX = [command[@"x"] doubleValue]; config.positionY = [command[@"y"] doubleValue]; }
    else if ([name isEqual:@"colorAdjustment"]) config.colorAdjustment = VRColorAdjustmentFromDictionary(value);
    else if ([name isEqual:@"hdr"] && [value isKindOfClass:NSNumber.class]) config.hdrEnabled = [value boolValue];
    else if ([name isEqual:@"snapshot"]) {
        NSString *path = command[@"path"], *request = command[@"token"];
        if (![path isKindOfClass:NSString.class] || ![request isKindOfClass:NSString.class]) return;
        [endpoint.presentation.engine takeSnapshotToPath:path completion:^(BOOL ok) {
            [self emit:@{ @"event": @"snapshot-done", @"token": request, @"ok": @(ok) } token:token];
        }];
        return;
    } else if ([name isEqual:@"shared-status"]) {
        double time = CMTimeGetSeconds(endpoint.session.engine.player.currentTime);
        if (!std::isfinite(time)) time = 0;
        [self emit:@{ @"event": @"shared-status", @"sessions": @(self.sessions.count),
            @"endpoints": @(self.endpoints.count), @"ready": @(endpoint.presentation.engine.presentationReady),
            @"pending": @(self.reconcileScheduled || endpoint.pendingView != nil),
            @"time": @(time), @"muted": @(endpoint.session.engine.player.muted),
            @"paused": @(endpoint.session.engine.player.rate == 0) } token:token];
        return;
    }
    endpoint.config = config;
    if ([name isEqual:@"colorAdjustment"] && endpoint.session) {
        BOOL exclusive = YES;
        for (MirageSharedVideoEndpoint *other in self.endpoints.allValues)
            if (other != endpoint && (other.session == endpoint.session || other.displayedSession == endpoint.session)) exclusive = NO;
        NSString *desiredKey = [self keyForEndpoint:endpoint];
        for (MirageSharedVideoSession *other in self.sessions)
            if (other != endpoint.session && !other.failed && [other.key isEqualToString:desiredKey]) exclusive = NO;
        if (exclusive) {
            endpoint.session.config = config;
            endpoint.session.key = [self keyForEndpoint:endpoint];
            [endpoint.session.engine setColorAdjustment:config.colorAdjustment];
        }
    }
    VRVideoRendererEngine *views[] = { endpoint.presentation.engine, endpoint.pendingView };
    for (VRVideoRendererEngine *view : views) {
        if (!view) continue;
        [view setFillMode:config.fillMode]; [view setPositionX:config.positionX y:config.positionY];
        [view setHDREnabled:config.hdrEnabled];
    }
    [self scheduleReconcile];
}
- (void)applicationWillTerminate:(NSNotification *)notification {
    for (MirageSharedVideoSession *session in self.sessions) { [session.engine setMuted:YES]; [session.engine pause]; }
}
@end

static int MirageRunSharedVideoHost(void) {
    NSApplication *app = NSApplication.sharedApplication;
    [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
    MirageSharedVideoHost *host = [MirageSharedVideoHost new];
    app.delegate = host;
    [app finishLaunching];
    host.control = [[MirageControlChannel alloc] initWithHandler:^(NSDictionary *command) {
        [host handleCommand:command];
    } onEOF:^{ [NSApp terminate:nil]; }];
    [host.control start];
    [app run];
    return 0;
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        WallpaperArgs args;
        if (!ParseArgs(argc, argv, args)) return 1;

        MirageStartParentWatchdog();
        MirageMakeStdoutNonBlocking();
        if (args.sharedHost) return MirageRunSharedVideoHost();

        NSError *manifestError = nil;
        VRVideoManifest *manifest = args.image ? nil : [VRVideoManifest loadFromDirectory:@(args.workshop)
                                                                  error:&manifestError];
        if (!args.image && manifest == nil) {
            fprintf(stderr, "VideoWallpaper: %s\n",
                    manifestError.localizedDescription.UTF8String ?: "failed to load project.json");
            return 2;
        }

        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];

        VideoWallpaperAppDelegate *delegate = [VideoWallpaperAppDelegate new];
        app.delegate = delegate;
        [app finishLaunching];

        NSArray<NSScreen *> *screens = NSScreen.screens;
        NSScreen *screen = args.displayID != 0
            ? MirageScreenForDisplayID(args.displayID)
            : ((args.screen >= 0 && args.screen < (int)screens.count) ? screens[args.screen] : nil);
        if (screen == nil) {
            fprintf(stderr, "VideoWallpaper: no screen available\n");
            return 1;
        }
        NSNumber *screenNumber = screen.deviceDescription[@"NSScreenNumber"];
        if (screenNumber == nil) return 1;
        CGDirectDisplayID displayID = screenNumber.unsignedIntValue;

        VRVideoEngineConfig config = [VRVideoRendererEngine defaultConfig];
        config.fillMode = args.fillMode;
        config.colorAdjustment = args.colorAdjustment;
        config.positionX = args.positionX;
        config.positionY = args.positionY;
        config.initialVolume = args.volume;
        // A deferred candidate must decode while remaining inaudible. Mirage
        // replays the user's actual mute/volume policy only after activation.
        config.muted = args.deferredShow ? YES : args.muted;
        config.autoplay = YES;
        config.loadFromMemory = args.loadFromMemory;
        config.hdrEnabled = args.hdrEnabled;

        NSRect screenFrame = screen.frame;
        NSRect contentFrame = NSMakeRect(0, 0, NSWidth(screenFrame), NSHeight(screenFrame));
        VRPictureView *picture = args.image
            ? [[VRPictureView alloc] initWithFrame:contentFrame path:@(args.workshop) config:config] : nil;
        if (args.image && !picture) return 3;
        picture.blurPortrait = args.blurPortrait;
        delegate.picture = picture;
        VRVideoRendererEngine *engine = args.image ? nil : [[VRVideoRendererEngine alloc] initWithFrame:contentFrame
                                                                              config:config];
        // Queueing succeeds for undecodable files, so failures are reported
        // asynchronously; install the handlers before opening the wallpaper.
        engine.videoDidEndBlock = ^{
            MirageEmitEvent(@{ @"event": @"video-did-end" });
        };
        void (^availability)(BOOL, BOOL) = ^(BOOL x, BOOL y) {
            MirageEmitEvent(@{ @"event": @"position-availability", @"x": @(x), @"y": @(y) });
        };
        engine.positionAvailabilityBlock = availability;
        picture.positionAvailabilityBlock = availability;
        engine.videoDidFailBlock = ^(NSString *message) {
            MirageEmitEvent(@{ @"event": @"video-error",
                               @"message": message.length > 0 ? message : @"unknown error" });
        };
        engine.videoTranscodeProgressBlock = ^(double fraction, BOOL done) {
            MirageEmitEvent(@{ @"event": @"video-transcoding",
                               @"progress": @(fraction),
                               @"done": @(done) });
        };
        delegate.engine = engine;
        delegate.displayID = displayID;
        delegate.deferredShow = args.deferredShow;
        __weak VideoWallpaperAppDelegate *weakDelegate = delegate;
        engine.firstFrameReadyBlock = ^{
            [weakDelegate contentDidBecomeReady];
        };

        VideoWallpaperWindow *window = [[VideoWallpaperWindow alloc]
            initWithContentRect:screenFrame
                      styleMask:NSWindowStyleMaskBorderless
                        backing:NSBackingStoreBuffered
                          defer:NO
                         screen:screen];
        window.title = manifest.title.length ? manifest.title : @"VideoWallpaper";
        window.level = CGWindowLevelForKey(kCGDesktopIconWindowLevelKey) - 1;
        window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                    NSWindowCollectionBehaviorStationary |
                                    NSWindowCollectionBehaviorIgnoresCycle;
        window.opaque = YES;
        window.backgroundColor = NSColor.blackColor;
        window.alphaValue = args.deferredShow ? 0.0 : 1.0;
        window.hasShadow = NO;
        window.ignoresMouseEvents = YES;
        window.acceptsMouseMovedEvents = NO;
        window.releasedWhenClosed = NO;
        window.canHide = NO;
        window.contentView = picture ? (NSView *)picture : engine;
        [engine updateDynamicRangeForScreen:screen];
        delegate.window = window;

        // Install every lifecycle callback and the window target before
        // playback starts. A very short local video can otherwise yield its
        // first decoded frame before the delegate is able to validate it.
        NSError *openError = nil;
        if (engine && ![engine openWallpaper:manifest error:&openError]) {
            fprintf(stderr, "VideoWallpaper: %s\n",
                    openError.localizedDescription.UTF8String ?: "failed to open video");
            return 3;
        }
        [window orderFrontRegardless];
        [delegate observeScreenParameterChanges];
        if (picture) {
            picture.needsLayout = YES;
            [picture layoutSubtreeIfNeeded];
            [delegate contentDidBecomeReady];
        }

        // Live control channel: Mirage.app pipes JSON commands on stdin.
        if (args.controlStdin) {
            VRVideoRendererEngine *eng = engine;
            delegate.control = [[MirageControlChannel alloc]
                initWithHandler:^(NSDictionary *cmd) {
                    NSString *name = cmd[@"cmd"];
                    id value = cmd[@"value"];
                    if ([name isEqualToString:@"activate"]) {
                        NSNumber *deferPlayback = [cmd[@"deferPlayback"] isKindOfClass:NSNumber.class] ? cmd[@"deferPlayback"] : nil;
                        [delegate activateWindowDeferringPlayback:deferPlayback.boolValue];
                    } else if ([name isEqualToString:@"commit-activation"]) {
                        [delegate commitActivation];
                    } else if ([name isEqualToString:@"deactivate"] || [name isEqualToString:@"quiesce"]) {
                        [delegate deactivateWindowKeepingVisible:[name isEqualToString:@"quiesce"]];
                    } else if (delegate.playbackDeferred && IsPlaybackPolicyCommand(name)) {
                        return;
                    } else if ([name isEqualToString:@"pause"]) {
                        [eng pause];
                    } else if ([name isEqualToString:@"resume"] || [name isEqualToString:@"play"]) {
                        [eng play];
                    } else if ([name isEqualToString:@"speed"]) {
                        if ([value isKindOfClass:[NSNumber class]]) {
                            [eng setPlaybackRate:[value floatValue]];
                        }
                    } else if ([name isEqualToString:@"power"]) {
                        NSString *state = [cmd[@"state"] isKindOfClass:[NSString class]]
                            ? cmd[@"state"] : nil;
                        if ([state isEqualToString:@"pause"]) {
                            [eng pause];
                        } else if ([state isEqualToString:@"run"]
                                   || [state isEqualToString:@"throttle"]) {
                            [eng play];
                        }
                    } else if ([name isEqualToString:@"volume"]) {
                        if ([value isKindOfClass:[NSNumber class]]) [eng setVolume:[value floatValue]];
                    } else if ([name isEqualToString:@"muted"]) {
                        if ([value isKindOfClass:[NSNumber class]]) [eng setMuted:[value boolValue]];
                    } else if ([name isEqualToString:@"position"]) {
                        NSNumber *x = cmd[@"x"];
                        NSNumber *y = cmd[@"y"];
                        if ([x isKindOfClass:NSNumber.class] && [y isKindOfClass:NSNumber.class]) {
                            [eng setPositionX:x.doubleValue y:y.doubleValue];
                            [picture setPositionX:x.doubleValue y:y.doubleValue];
                        }
                    } else if ([name isEqualToString:@"fillmode"]) {
                        if ([value isKindOfClass:[NSString class]]) {
                            VRVideoFillMode mode;
                            if (ParseFillMode([value UTF8String], mode)) {
                                [eng setFillMode:mode];
                                if ([cmd[@"blurPortrait"] isKindOfClass:NSNumber.class]) {
                                    picture.blurPortrait = [cmd[@"blurPortrait"] boolValue];
                                }
                                [picture setFillMode:mode];
                            }
                        }
                    } else if ([name isEqualToString:@"colorAdjustment"]) {
                        [eng setColorAdjustment:VRColorAdjustmentFromDictionary(value)];
                        [picture setColorAdjustment:VRColorAdjustmentFromDictionary(value)];
                    } else if ([name isEqualToString:@"hdr"]) {
                        if ([value isKindOfClass:[NSNumber class]]) [eng setHDREnabled:[value boolValue]];
                    } else if ([name isEqualToString:@"snapshot"]) {
                        // Mirage.app wants a still of the live frame for the
                        // system desktop picture. Always answer, success or
                        // not, or the requester waits out its whole timeout.
                        NSString *path = [cmd[@"path"] isKindOfClass:[NSString class]]
                            ? cmd[@"path"] : nil;
                        NSString *token = [cmd[@"token"] isKindOfClass:[NSString class]]
                            ? cmd[@"token"] : @"";
                        if (path == nil) {
                            MirageEmitEvent(@{ @"event": @"snapshot-done",
                                               @"token": token, @"ok": @NO });
                        } else {
                            void (^finish)(BOOL) = ^(BOOL ok) {
                                MirageEmitEvent(@{ @"event": @"snapshot-done",
                                                   @"token": token, @"ok": @(ok) });
                            };
                            if (picture) [picture takeSnapshotToPath:path completion:finish];
                            else [eng takeSnapshotToPath:path completion:finish];
                        }
                    }
                    // setProperty: video wallpapers have no live shader props; ignored.
                }
                onEOF:^{
                    [NSApp terminate:nil];
                }];
            [delegate.control start];
        }

        if (args.runSeconds > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)args.runSeconds * NSEC_PER_SEC),
                           dispatch_get_main_queue(), ^{
                             [NSApp terminate:nil];
                           });
        }

        [app run];
    }
    return 0;
}
