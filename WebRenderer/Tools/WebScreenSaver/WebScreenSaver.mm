//
//  WebScreenSaver.mm
//  Mirage Wallpaper
//
//  Created by 王孝慈 on 2026/12/5.
//  Copyright © 2026 王孝慈. All rights reserved.
//

#import "WebRendererEngine.h"
#import "WallpaperManifest.h"

typedef void (*MirageWebSaverCallback)(void *, int32_t);

@interface MirageWebSaverSession : NSObject
@property (nonatomic, strong) WebRendererEngine *engine;
@property (nonatomic, strong) NSTimer *deadline;
@property (nonatomic, strong) NSTimer *spectrumTimer;
@property (nonatomic, assign) MirageWebSaverCallback callback;
@property (nonatomic, assign) void *context;
@property (nonatomic, assign) BOOL stopped;
@property (nonatomic, assign) BOOL ready;
@property (nonatomic, assign) NSUInteger propertyRevision;
- (void)report:(int32_t)status;
- (void)stop;
- (void)applyConfiguration:(NSDictionary *)configuration;
@end

@implementation MirageWebSaverSession
- (void)report:(int32_t)status {
    if (_stopped || (status == 1 && _ready)) return;
    [_deadline invalidate];
    _deadline = nil;
    _ready = status == 1;
    MirageWebSaverCallback callback = _callback;
    void *context = _context;
    if (status < 0) [self stop];
    if (callback) callback(context, status);
}

- (void)stop {
    if (_stopped) return;
    _stopped = YES;
    _callback = NULL;
    _context = NULL;
    [_deadline invalidate];
    _deadline = nil;
    [_spectrumTimer invalidate];
    _spectrumTimer = nil;
    _engine.contentReadyHandler = nil;
    _engine.loadFailureHandler = nil;
    _engine.audioSpectrumDemandHandler = nil;
    [_engine setPaused:YES];
    [_engine stopAudioSpectrum];
    [_engine.webView setAllMediaPlaybackSuspended:YES completionHandler:nil];
    [_engine.webView stopLoading];
    _engine.webView.navigationDelegate = nil;
    _engine.webView.UIDelegate = nil;
    [_engine.webView removeFromSuperview];
    _engine = nil;
}

- (void)applyConfiguration:(NSDictionary *)configuration {
    NSDictionary *color = configuration[@"colorAdjustment"];
    if ([color isKindOfClass:NSDictionary.class]) [self.engine setColorAdjustment:color];
    [self.engine setFrameRate:[configuration[@"fps"] intValue]];
    NSDictionary *properties = configuration[@"rawProperties"];
    if ([properties isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *mutedProperties = [properties mutableCopy];
        mutedProperties[@"audio"] = @{@"value": @0};
        NSString *generation = [NSString stringWithFormat:@"screensaver-%lu", (unsigned long)++_propertyRevision];
        [self.engine applyUserProperties:mutedProperties generation:generation];
    }
}
@end

extern "C" __attribute__((visibility("default")))
void *MirageWebSaverCreate(void *viewPointer, const char *configurationJSON,
                          MirageWebSaverCallback callback, void *context) {
    if (!NSThread.isMainThread || !viewPointer || !configurationJSON) return NULL;
    NSView *view = (__bridge NSView *)viewPointer;
    NSData *data = [[NSString stringWithUTF8String:configurationJSON] dataUsingEncoding:NSUTF8StringEncoding];
    id decoded = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![decoded isKindOfClass:NSDictionary.class]) return NULL;
    NSDictionary *configuration = decoded;
    NSString *directory = configuration[@"renderDirectory"];
    NSString *entry = configuration[@"entryPath"];
    if (![directory isKindOfClass:NSString.class] || ![entry isKindOfClass:NSString.class]) return NULL;
    NSString *root = directory.stringByStandardizingPath.stringByResolvingSymlinksInPath;
    NSString *entryPath = entry.stringByStandardizingPath.stringByResolvingSymlinksInPath;
    if (![entryPath hasPrefix:[root stringByAppendingString:@"/"]]) return NULL;
    if (![NSFileManager.defaultManager isReadableFileAtPath:entryPath]) return NULL;
    WRManifest *manifest = [WRManifest loadFromDirectory:root error:nil];
    if (!manifest || ![manifest.entryURL.path.stringByStandardizingPath.stringByResolvingSymlinksInPath
                          isEqualToString:entryPath]) return NULL;
    if (![WKWebView instancesRespondToSelector:NSSelectorFromString(@"_setPageMuted:")] ||
        ![WKWebView instancesRespondToSelector:NSSelectorFromString(@"_setWindowOcclusionDetectionEnabled:")]) return NULL;

    WREngineConfig config = [WebRendererEngine defaultConfig];
    config.screenSaverMode = YES;
    config.enableInspector = NO;
    config.enableAudioSpectrum = NO;
    config.initialVolume = 0;
    config.frameRate = [configuration[@"fps"] intValue];
    config.loadFromMemory = [configuration[@"loadFromMemory"] boolValue];
    NSArray *overlays = configuration[@"assetOverlayDirectories"];
    if ([overlays isKindOfClass:NSArray.class]) {
        for (id overlay in overlays) if (![overlay isKindOfClass:NSString.class]) return NULL;
        config.assetOverlayDirectories = overlays;
    }
    MirageWebSaverSession *session = [MirageWebSaverSession new];
    session.callback = callback;
    session.context = context;
    session.engine = [[WebRendererEngine alloc] initWithFrame:view.bounds config:config];
    session.engine.webView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [view addSubview:session.engine.webView];
    __weak MirageWebSaverSession *weakSession = session;
    session.engine.contentReadyHandler = ^{ [weakSession report:1]; };
    session.engine.loadFailureHandler = ^(NSError *error) {
        fprintf(stderr, "MirageWebSaver: %s\n", error.localizedDescription.UTF8String ?: "load failed");
        [weakSession report:-1];
    };
    session.engine.audioSpectrumDemandHandler = ^(BOOL needed) {
        MirageWebSaverSession *current = weakSession;
        if (!current) return;
        [current.spectrumTimer invalidate];
        current.spectrumTimer = nil;
        if (!needed || current.stopped) return;
        NSMutableArray *zeros = [NSMutableArray arrayWithCapacity:128];
        for (NSUInteger i = 0; i < 128; i++) [zeros addObject:@0];
        current.spectrumTimer = [NSTimer timerWithTimeInterval:1.0 / 30.0 repeats:YES block:^(NSTimer *timer) {
            [weakSession.engine pushAudioSpectrum:zeros];
        }];
        [NSRunLoop.mainRunLoop addTimer:current.spectrumTimer forMode:NSRunLoopCommonModes];
    };
    session.deadline = [NSTimer timerWithTimeInterval:20 repeats:NO block:^(NSTimer *timer) {
        [weakSession report:-1];
    }];
    [NSRunLoop.mainRunLoop addTimer:session.deadline forMode:NSRunLoopCommonModes];
    [session.engine openWallpaper:manifest];
    [session applyConfiguration:configuration];
    return (__bridge_retained void *)session;
}

extern "C" __attribute__((visibility("default")))
int32_t MirageWebSaverUpdate(void *pointer, const char *configurationJSON) {
    if (!pointer || !configurationJSON || !NSThread.isMainThread) return 0;
    MirageWebSaverSession *session = (__bridge MirageWebSaverSession *)pointer;
    if (session.stopped) return 0;
    NSData *data = [[NSString stringWithUTF8String:configurationJSON] dataUsingEncoding:NSUTF8StringEncoding];
    id configuration = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![configuration isKindOfClass:NSDictionary.class]) return 0;
    [session applyConfiguration:configuration];
    return 1;
}

extern "C" __attribute__((visibility("default")))
void MirageWebSaverSetPaused(void *pointer, int32_t paused) {
    if (!pointer || !NSThread.isMainThread) return;
    MirageWebSaverSession *session = (__bridge MirageWebSaverSession *)pointer;
    if (!session.stopped) {
        [session.engine setPaused:paused != 0];
        [session.engine setHostMediaPlaybackSuspended:paused != 0 completion:nil];
    }
}

extern "C" __attribute__((visibility("default")))
void MirageWebSaverDestroy(void *pointer) {
    if (!pointer || !NSThread.isMainThread) return;
    MirageWebSaverSession *session = (__bridge_transfer MirageWebSaverSession *)pointer;
    [session stop];
}
