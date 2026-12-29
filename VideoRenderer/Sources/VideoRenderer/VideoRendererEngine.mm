#import "VideoRendererEngine.h"
#import "VRMemoryAssetLoader.h"
#import "VRTranscoder.h"
#import "VRVideoLayout.h"

#import <QuartzCore/QuartzCore.h>
#import <CoreImage/CoreImage.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

NSString *const VRVideoEngineErrorDomain = @"VideoRenderer.Engine";

enum {
    VRVideoEngineErrorInvalidManifest = 1,
    VRVideoEngineErrorCannotQueueItem,
};

// KVO contexts. -canInsertItem:afterItem: only validates queue constraints, so
// a truncated/garbage/unsupported file queues fine and then never produces a
// frame — the wallpaper reports success and the user gets a permanently black
// desktop with nothing on stderr or the control channel. These are the two
// signals that actually report decode failure: AVPlayerLooper fails when it
// cannot load the template asset (the common case for a bad file), and the
// current AVPlayerItem fails for anything that survives to enqueue. Note the
// looper plays COPIES of the template item, so observing the template's own
// status would never fire.
static void *kVRLooperStatusContext = &kVRLooperStatusContext;
static void *kVRCurrentItemStatusContext = &kVRCurrentItemStatusContext;
static void *kVRPresentationSizeContext = &kVRPresentationSizeContext;

// AVPlayerLooper restarts the media continuously, so end-of-item fires once per
// loop. The consumer writes a line to stdout for each one; rate-limit so a
// short clip cannot spin the control channel.
static const CFTimeInterval kVRMinItemEndInterval = 0.5;

// Neither status probe above catches a track with no decoder on this Mac: the
// container parses, the looper reports Ready and the play head advances, yet
// not one frame is ever produced. Undecodable files are normally rewritten
// before playback starts, so reaching this watchdog means something the probe
// passed still renders nothing — report it instead of showing black forever.
static const NSTimeInterval kVRFirstFrameTimeout = 10.0;

// A snapshot attempt fails benignly until the decoder starts vending into the
// output that the first attempt attaches. Bounded well inside the app-side
// 8 s snapshot timeout.
static const NSInteger kVRSnapshotAttempts = 6;
static const NSTimeInterval kVRSnapshotRetryDelay = 0.2;

static const NSInteger kVRMaxRecoveryAttempts = 5;
static const NSTimeInterval kVRRecoveryBaseDelay = 0.75;
static const NSTimeInterval kVRWakeVerifyDelay = 1.5;
static const NSInteger kVRErrorMediaServicesWereReset = -11819;
static const NSTimeInterval kVRPlaybackHealthInterval = 1.0;
static const NSInteger kVRPlaybackStallSamples = 5;
static const NSInteger kVRStablePlaybackSamples = 30;

static NSError *VRVideoEngineError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:VRVideoEngineErrorDomain
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: description }];
}

static AVLayerVideoGravity VRLayerGravityForFillMode(VRVideoFillMode mode) {
    switch (mode) {
    case VRVideoFillModeContain: return AVLayerVideoGravityResizeAspect;
    case VRVideoFillModeStretch: return AVLayerVideoGravityResize;
    case VRVideoFillModeCover:
    default: return AVLayerVideoGravityResizeAspectFill;
    }
}

static float VRClampVolume(float value) {
    if (!isfinite(value)) return 1.0f;
    if (value < 0.0f) return 0.0f;
    if (value > 1.0f) return 1.0f;
    return value;
}

static float VRClampPlaybackRate(float value) {
    if (!isfinite(value)) return 1.0f;
    if (value < 0.0f) return 0.0f;
    if (value > 2.0f) return 2.0f;
    return value;
}

// HEIC keeps a 5K still in the low hundreds of KB. Macs without an HEVC encoder
// return a null destination, so fall back to JPEG rather than writing nothing.
static BOOL VRWriteImage(CGImageRef image, NSString *path, CFStringRef type) {
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef dest =
        CGImageDestinationCreateWithURL((__bridge CFURLRef)url, type, 1, NULL);
    if (dest == NULL) return NO;
    NSDictionary *options = @{ (id)kCGImageDestinationLossyCompressionQuality: @0.9 };
    CGImageDestinationAddImage(dest, image, (__bridge CFDictionaryRef)options);
    const BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    return ok;
}

static BOOL VREncodeSnapshot(CGImageRef image, NSString *path) {
    if (image == NULL) return NO;
    if (VRWriteImage(image, path, (__bridge CFStringRef)UTTypeHEIC.identifier)) return YES;
    return VRWriteImage(image, path, (__bridge CFStringRef)UTTypeJPEG.identifier);
}

static float VRColorValue(id raw) {
    float value = [raw isKindOfClass:NSNumber.class] ? [raw floatValue] : 1.0f;
    return isfinite(value) ? fminf(2, fmaxf(0, value)) : 1.0f;
}

VRColorAdjustment VRColorAdjustmentFromDictionary(NSDictionary *dictionary) {
    if (![dictionary isKindOfClass:NSDictionary.class]) return { 1, 1, 1 };
    return { VRColorValue(dictionary[@"brightness"]), VRColorValue(dictionary[@"contrast"]), VRColorValue(dictionary[@"saturation"]) };
}

static BOOL VRColorIdentity(VRColorAdjustment value) {
    return value.brightness == 1 && value.contrast == 1 && value.saturation == 1;
}

@interface VRColorState : NSObject
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, assign) VRColorAdjustment value;
@property (nonatomic, assign) BOOL hdr;
- (void)update:(VRColorAdjustment)value;
- (VRColorAdjustment)read;
@end
@implementation VRColorState
- (instancetype)init { if ((self=[super init])) { _lock=[NSLock new]; _value={1,1,1}; } return self; }
- (void)update:(VRColorAdjustment)value { [self.lock lock]; _value=value; [self.lock unlock]; }
- (VRColorAdjustment)read { [self.lock lock]; VRColorAdjustment result=_value; [self.lock unlock]; return result; }
@end

static CIImage *VRColorClamp(CIImage *image) {
    return [image imageByApplyingFilter:@"CIColorClamp" withInputParameters:@{
        @"inputMinComponents": [CIVector vectorWithX:0 Y:0 Z:0 W:0],
        @"inputMaxComponents": [CIVector vectorWithX:1 Y:1 Z:1 W:1]
    }];
}

static CIImage *VRColorImage(CIImage *image, VRColorAdjustment value, BOOL hdr) {
    CGFloat s=value.saturation;
    image=[image imageByApplyingFilter:@"CIColorMatrix" withInputParameters:@{
        @"inputRVector": [CIVector vectorWithX:0.213+0.787*s Y:0.715-0.715*s Z:0.072-0.072*s W:0],
        @"inputGVector": [CIVector vectorWithX:0.213-0.213*s Y:0.715+0.285*s Z:0.072-0.072*s W:0],
        @"inputBVector": [CIVector vectorWithX:0.213-0.213*s Y:0.715-0.715*s Z:0.072+0.928*s W:0]
    }];
    if (!hdr) image=VRColorClamp(image);
    CGFloat c=value.contrast;
    image=[image imageByApplyingFilter:@"CIColorMatrix" withInputParameters:@{
        @"inputRVector": [CIVector vectorWithX:c Y:0 Z:0 W:0],
        @"inputGVector": [CIVector vectorWithX:0 Y:c Z:0 W:0],
        @"inputBVector": [CIVector vectorWithX:0 Y:0 Z:c W:0],
        @"inputBiasVector": [CIVector vectorWithX:0.5*(1-c) Y:0.5*(1-c) Z:0.5*(1-c) W:0]
    }];
    if (!hdr) image=VRColorClamp(image);
    CGFloat b=value.brightness;
    image=[image imageByApplyingFilter:@"CIColorMatrix" withInputParameters:@{
        @"inputRVector": [CIVector vectorWithX:b Y:0 Z:0 W:0],
        @"inputGVector": [CIVector vectorWithX:0 Y:b Z:0 W:0],
        @"inputBVector": [CIVector vectorWithX:0 Y:0 Z:b W:0]
    }];
    return hdr ? image : VRColorClamp(image);
}

static CIContext *VRColorContext() {
    static CIContext *context;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGColorSpaceRef space=CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB);
        context=[CIContext contextWithOptions:@{ kCIContextWorkingColorSpace: (__bridge id)space,
            kCIContextWorkingFormat: @(kCIFormatRGBAh), kCIContextCacheIntermediates: @NO }];
        CGColorSpaceRelease(space);
    });
    return context;
}

@implementation VRPictureView {
    VRVideoEngineConfig _config;
    CALayer *_picture;
    CALayer *_backdrop;
    CGImageRef _source;
}

- (instancetype)initWithFrame:(NSRect)frame path:(NSString *)path config:(VRVideoEngineConfig)config {
    if (!(self = [super initWithFrame:frame])) return nil;
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return nil;
    NSDictionary *options = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @8192
    };
    if (CGImageSourceGetCount(source)) {
        _source = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source),
                                                       (__bridge CFDictionaryRef)options);
    }
    CFRelease(source);
    if (!_source) return nil;
    self.wantsLayer = YES;
    self.layer.masksToBounds = YES;
    self.layer.backgroundColor = NSColor.blackColor.CGColor;
    _config = config;
    _backdrop = [CALayer layer];
    [self.layer addSublayer:_backdrop];
    _picture = [CALayer layer];
    _picture.backgroundColor = NSColor.blackColor.CGColor;
    [self.layer addSublayer:_picture];
    [self refreshColor];
    return self;
}

- (void)dealloc { if (_source) CGImageRelease(_source); }

- (void)refreshColor {
    CGImageRef image = _source;
    if (!VRColorIdentity(_config.colorAdjustment)) {
        CIImage *adjusted = VRColorImage([CIImage imageWithCGImage:_source], _config.colorAdjustment, NO);
        image = [VRColorContext() createCGImage:adjusted fromRect:adjusted.extent];
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _picture.contents = (__bridge id)(image ?: _source);
    _backdrop.contents = nil;
    self.needsLayout = YES;
    [CATransaction commit];
    if (image && image != _source) CGImageRelease(image);
}

- (void)setColorAdjustment:(VRColorAdjustment)value {
    if (_config.colorAdjustment.brightness == value.brightness &&
        _config.colorAdjustment.contrast == value.contrast &&
        _config.colorAdjustment.saturation == value.saturation) return;
    _config.colorAdjustment = value;
    [self refreshColor];
}

- (void)setFillMode:(VRVideoFillMode)mode {
    _config.fillMode = mode;
    self.needsLayout = YES;
}

- (void)setPositionX:(double)x y:(double)y {
    _config.positionX = x;
    _config.positionY = y;
    self.needsLayout = YES;
}

- (void)setBlurPortrait:(BOOL)enabled {
    if (_blurPortrait == enabled) return;
    _blurPortrait = enabled;
    self.needsLayout = YES;
}

- (void)updateBackdrop:(CGRect)foreground {
    if (!_blurPortrait || _config.fillMode != VRVideoFillModeContain ||
        CGImageGetWidth(_source) >= CGImageGetHeight(_source) ||
        CGRectGetWidth(foreground) >= CGRectGetWidth(self.bounds) - 0.5) {
        _backdrop.contents = nil;
        return;
    }
    if (!_backdrop.contents) {
        CGImageRef input = (__bridge CGImageRef)_picture.contents;
        CGFloat scale = MIN(1.0, 640.0 / CGImageGetHeight(input));
        CIImage *small = [[CIImage imageWithCGImage:input]
            imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];
        CIImage *blur = [[small imageByClampingToExtent] imageByApplyingGaussianBlurWithSigma:
            MAX(1.0, CGRectGetWidth(small.extent) * 0.055)];
        CGImageRef background = [VRColorContext() createCGImage:blur fromRect:small.extent];
        if (background) {
            _backdrop.contents = (__bridge id)background;
            CGImageRelease(background);
        }
    }
    _backdrop.frame = VRCalculateVideoLayout(CGSizeMake(CGImageGetWidth(_source), CGImageGetHeight(_source)),
        self.bounds, VRVideoFillModeCover, 0.5, 0.5, false).frame;
}

- (VRVideoLayout)placement:(CGRect)bounds flipped:(BOOL)flipped {
    return VRCalculateVideoLayout(CGSizeMake(CGImageGetWidth(_source), CGImageGetHeight(_source)),
                                  bounds, (int)_config.fillMode, _config.positionX, _config.positionY, flipped);
}

- (void)layout {
    [super layout];
    if (!_source) return;
    VRVideoLayout layout = [self placement:self.bounds flipped:self.layer.geometryFlipped];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self updateBackdrop:layout.frame];
    _picture.frame = layout.frame;
    [CATransaction commit];
    if (self.positionAvailabilityBlock) self.positionAvailabilityBlock(layout.canMoveX, layout.canMoveY);
}

- (void)takeSnapshotToPath:(NSString *)path completion:(void (^)(BOOL))completion {
    CGRect bounds = [self convertRectToBacking:self.bounds];
    CGRect frame = [self placement:bounds flipped:NO].frame;
    [self layoutSubtreeIfNeeded];
    id contents = _picture.contents;
    id backdrop = _backdrop.contents;
    CGRect backgroundFrame = VRCalculateVideoLayout(CGSizeMake(CGImageGetWidth(_source), CGImageGetHeight(_source)),
        bounds, VRVideoFillModeCover, 0.5, 0.5, false).frame;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef context = CGBitmapContextCreate(NULL, bounds.size.width, bounds.size.height, 8, 0,
                                                      space, kCGImageAlphaNoneSkipLast);
        CGColorSpaceRelease(space);
        BOOL ok = NO;
        if (context) {
            CGContextSetRGBFillColor(context, 0, 0, 0, 1);
            CGContextFillRect(context, bounds);
            if (backdrop) {
                CGContextDrawImage(context, backgroundFrame, (__bridge CGImageRef)backdrop);
                CGContextFillRect(context, frame);
            }
            CGContextDrawImage(context, frame, (__bridge CGImageRef)contents);
            CGImageRef image = CGBitmapContextCreateImage(context);
            CGContextRelease(context);
            ok = VREncodeSnapshot(image, path);
            if (image) CGImageRelease(image);
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(ok); });
    });
}
@end

@interface VRVideoRendererEngine ()
@property (nonatomic, strong) VRVideoRendererEngine *playbackOwner;
@property (nonatomic, strong) AVQueuePlayer *player;
@property (nonatomic, strong) AVPlayerLayer *playerLayer;
@property (nonatomic, strong) AVPlayerLooper *looper;
@property (nonatomic, assign) BOOL loaded;
@property (nonatomic, assign) float playbackRate;
@property (nonatomic, assign) float volume;
@property (nonatomic, assign) BOOL muted;
@property (nonatomic, assign) VRVideoFillMode fillMode;
@property (nonatomic, assign) double positionX;
@property (nonatomic, assign) double positionY;
@property (nonatomic, assign) CGSize videoPresentationSize;
@property (nonatomic, assign) BOOL positionAvailabilityReported;
@property (nonatomic, assign) BOOL canMoveX;
@property (nonatomic, assign) BOOL canMoveY;
@property (nonatomic, assign) BOOL autoplay;
@property (nonatomic, assign) BOOL loadFromMemory;
@property (nonatomic, assign) BOOL hdrEnabled;
@property (nonatomic, assign) VRColorAdjustment colorAdjustment;
@property (nonatomic, strong) VRColorState *colorState;
@property (nonatomic, strong) AVVideoComposition *colorComposition;
@property (nonatomic, strong) AVPlayerItem *colorTemplateItem;
@property (nonatomic, assign) BOOL colorPreparing;
@property (nonatomic, strong) VRMemoryAssetLoader *memoryAssetLoader;
@property (nonatomic, strong) NSMutableArray<id> *itemEndObservers;
@property (nonatomic, strong) id itemFailedObserver;
@property (nonatomic, assign) BOOL looperObserved;
@property (nonatomic, assign) BOOL failureReported;
@property (nonatomic, assign) BOOL firstFrameReported;
@property (nonatomic, assign) BOOL hostPaused;
@property (nonatomic, assign) CFTimeInterval lastItemEndReport;
@property (nonatomic, strong) AVPlayerItemVideoOutput *frameProbe;
/// Kept alive across snapshots: attaching an output makes the decoder start
/// vending pixel buffers, which does not take effect until a frame or two later.
/// A per-call output would therefore fail the first time every time.
@property (nonatomic, strong) AVPlayerItemVideoOutput *snapshotOutput;
@property (nonatomic, assign) uint64_t openGeneration;
@property (nonatomic, strong) dispatch_queue_t transcodeQueue;
@property (nonatomic, strong, nullable) NSURL *playingURL;
@property (nonatomic, assign) BOOL everProducedFrame;
@property (nonatomic, assign) NSInteger recoveryAttempts;
@property (nonatomic, assign) BOOL recoveryScheduled;
@property (nonatomic, assign) BOOL systemSleeping;
// Keep the target until its frame is decoded, including across interrupted recovery.
@property (nonatomic, assign) CMTime resumeTime;
@property (nonatomic, assign) BOOL resumeSeekStarted;
@property (nonatomic, assign) BOOL resumeSeekCompleted;
@property (nonatomic, strong) NSMutableArray<id> *systemPowerObservers;
@property (nonatomic, strong) dispatch_source_t playbackHealthTimer;
@property (nonatomic, assign) double lastPlaybackTime;
@property (nonatomic, assign) NSInteger lastLoopCount;
@property (nonatomic, assign) NSInteger stalledPlaybackSamples;
@property (nonatomic, assign) NSInteger stablePlaybackSamples;
- (void)detachLooperObserver;
- (void)removeItemEndObservers;
- (void)installItemEndObserversForLooper:(AVPlayerLooper *)looper;
- (void)handleItemDidPlayToEnd;
- (void)reportPlaybackFailure:(NSError *)error fallback:(NSString *)fallback;
- (BOOL)startPlaybackOfURL:(NSURL *)url error:(NSError **)error;
- (void)armFirstFrameWatchdogForGeneration:(uint64_t)generation deadline:(NSDate *)deadline;
- (void)applyPlaybackState;
- (void)applyAudioState;
- (void)restorePlaybackTimeIfNeeded;
- (void)scheduleRecovery;
- (void)teardownPlaybackForRestart;
- (BOOL)canRecoverFromError:(nullable NSError *)error;
- (void)observeSystemPowerTransitions;
- (void)handleSystemWillSleep;
- (void)handleSystemDidWake;
- (void)verifyPlaybackAfterWakeForGeneration:(uint64_t)generation
                                attemptsLeft:(NSInteger)attemptsLeft;
- (void)checkPlaybackHealth;
- (void)clearSnapshotOutput;
- (void)updateVideoLayout;
@end

@implementation VRVideoRendererEngine

+ (VRVideoEngineConfig)defaultConfig {
    VRVideoEngineConfig config;
    config.fillMode = VRVideoFillModeCover;
    config.colorAdjustment = { 1, 1, 1 };
    config.positionX = 0.5;
    config.positionY = 0.5;
    config.initialVolume = 1.0f;
    config.muted = NO;
    config.autoplay = YES;
    config.loadFromMemory = NO;
    config.hdrEnabled = NO;
    return config;
}

- (instancetype)initWithFrame:(NSRect)frameRect config:(VRVideoEngineConfig)config {
    return [self initWithFrame:frameRect config:config playbackOwner:nil];
}

- (instancetype)initWithFrame:(NSRect)frameRect config:(VRVideoEngineConfig)config
                playbackOwner:(VRVideoRendererEngine *)owner {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.wantsLayer = YES;
        self.layer = [CALayer layer];
        self.layer.backgroundColor = NSColor.blackColor.CGColor;
        self.layer.masksToBounds = YES;
        self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawNever;

        _playbackOwner = owner;
        _player = owner ? owner.player : [AVQueuePlayer queuePlayerWithItems:@[]];
        if (!owner) {
            _player.actionAtItemEnd = AVPlayerActionAtItemEndNone;
            _player.automaticallyWaitsToMinimizeStalling = YES;
            _player.volume = VRClampVolume(config.initialVolume);
            _player.muted = config.muted;
        }

        _playerLayer = [AVPlayerLayer playerLayerWithPlayer:_player];
        _playerLayer.frame = self.bounds;
        _playerLayer.autoresizingMask = 0;
        _playerLayer.backgroundColor = NSColor.blackColor.CGColor;
        _playerLayer.needsDisplayOnBoundsChange = NO;
        [self.layer addSublayer:_playerLayer];

        _volume = _player.volume;
        _muted = config.muted;
        _playbackRate = 1.0f;
        _autoplay = config.autoplay;
        _hostPaused = !config.autoplay;
        _loadFromMemory = config.loadFromMemory;
        _hdrEnabled = config.hdrEnabled;
        _colorAdjustment = config.colorAdjustment;
        _colorState = [VRColorState new];
        [_colorState update:config.colorAdjustment];
        _itemEndObservers = [NSMutableArray array];
        _systemPowerObservers = [NSMutableArray array];
        _resumeTime = kCMTimeInvalid;
        _lastPlaybackTime = NAN;
        _lastLoopCount = NSNotFound;
        _transcodeQueue = dispatch_queue_create("VideoRenderer.transcode",
                                                DISPATCH_QUEUE_SERIAL);
        dispatch_set_target_queue(_transcodeQueue,
            dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        _positionX = VRClampPosition(config.positionX);
        _positionY = VRClampPosition(config.positionY);
        [self setFillMode:config.fillMode];
        [_player addObserver:self forKeyPath:@"currentItem.presentationSize"
                     options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew
                     context:kVRPresentationSizeContext];
        [self updateDynamicRangeForScreen:NSScreen.mainScreen];

        if (owner) return self;

        // The player outlives every wallpaper this engine opens, so these two
        // registrations are made once here and torn down once in -dealloc.
        [_player addObserver:self
                  forKeyPath:@"currentItem.status"
                     options:NSKeyValueObservingOptionNew
                     context:kVRCurrentItemStatusContext];
        __weak __typeof__(self) weakSelf = self;
        _itemFailedObserver = [NSNotificationCenter.defaultCenter
            addObserverForName:AVPlayerItemFailedToPlayToEndTimeNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification * _Nonnull note) {
            __strong __typeof__(weakSelf) strongSelf = weakSelf;
            if (strongSelf == nil || note.object == nil) return;
            if (![strongSelf.player.items containsObject:note.object]) return;
            [strongSelf reportPlaybackFailure:note.userInfo[AVPlayerItemFailedToPlayToEndTimeErrorKey]
                                     fallback:@"video stopped: failed to play to end"];
        }];
        _playbackHealthTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                                       dispatch_get_main_queue());
        dispatch_source_set_timer(_playbackHealthTimer,
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kVRPlaybackHealthInterval * NSEC_PER_SEC)),
            (uint64_t)(kVRPlaybackHealthInterval * NSEC_PER_SEC),
            (uint64_t)(0.1 * NSEC_PER_SEC));
        dispatch_source_set_event_handler(_playbackHealthTimer, ^{
            [weakSelf checkPlaybackHealth];
        });
        dispatch_resume(_playbackHealthTimer);
        [self observeSystemPowerTransitions];
    }
    return self;
}

- (BOOL)presentationReady { return self.playerLayer.readyForDisplay; }

- (BOOL)isFlipped {
    return YES;
}

- (void)layout {
    [super layout];
    [self updateVideoLayout];
}

- (void)updateVideoLayout {
    CGSize source = self.player.currentItem.presentationSize;
    if (source.width > 0 && source.height > 0) self.videoPresentationSize = source;
    source = self.videoPresentationSize;
    VRVideoLayout layout = VRCalculateVideoLayout(source, self.bounds, (int)self.fillMode,
                                                   self.positionX, self.positionY,
                                                   self.layer.geometryFlipped);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.playerLayer.videoGravity = self.fillMode == VRVideoFillModeStretch
        ? AVLayerVideoGravityResize : AVLayerVideoGravityResizeAspect;
    self.playerLayer.frame = layout.frame;
    [CATransaction commit];
    if (source.width <= 0 || source.height <= 0) return;
    if (!self.positionAvailabilityReported || self.canMoveX != layout.canMoveX ||
        self.canMoveY != layout.canMoveY) {
        self.canMoveX = layout.canMoveX;
        self.canMoveY = layout.canMoveY;
        self.positionAvailabilityReported = self.positionAvailabilityBlock != nil;
        if (self.positionAvailabilityBlock) self.positionAvailabilityBlock(layout.canMoveX, layout.canMoveY);
    }
}

// KVO and NSNotification registrations that survive -dealloc crash the process,
// so every one of them is undone here. Ivars only, no property accessors.
- (void)dealloc {
    [_player removeObserver:self forKeyPath:@"currentItem.presentationSize"
                   context:kVRPresentationSizeContext];
    if (_playbackOwner) {
        for (AVPlayerItem *item in _player.items) {
            if (_snapshotOutput && [item.outputs containsObject:_snapshotOutput]) [item removeOutput:_snapshotOutput];
        }
        return;
    }
    [_player removeObserver:self
                 forKeyPath:@"currentItem.status"
                    context:kVRCurrentItemStatusContext];
    if (_looperObserved) {
        [_looper removeObserver:self forKeyPath:@"status" context:kVRLooperStatusContext];
        _looperObserved = NO;
    }
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if (_itemFailedObserver != nil) {
        [center removeObserver:_itemFailedObserver];
        _itemFailedObserver = nil;
    }
    if (_playbackHealthTimer != nil) {
        dispatch_source_cancel(_playbackHealthTimer);
        _playbackHealthTimer = nil;
    }
    for (id observer in _itemEndObservers) {
        [center removeObserver:observer];
    }
    [_itemEndObservers removeAllObjects];
    NSNotificationCenter *workspaceCenter = NSWorkspace.sharedWorkspace.notificationCenter;
    for (id observer in _systemPowerObservers) {
        [workspaceCenter removeObserver:observer];
    }
    [_systemPowerObservers removeAllObjects];
    [_player pause];
    [_player removeAllItems];
}

#pragma mark - Failure reporting

- (void)detachLooperObserver {
    if (!self.looperObserved) return;
    [self.looper removeObserver:self forKeyPath:@"status" context:kVRLooperStatusContext];
    self.looperObserved = NO;
}

- (BOOL)canRecoverFromError:(NSError *)error {
    if (self.playingURL == nil) return NO;
    if (self.recoveryAttempts >= kVRMaxRecoveryAttempts) return NO;
    if (self.everProducedFrame) return YES;
    return [error.domain isEqualToString:AVFoundationErrorDomain] &&
           error.code == kVRErrorMediaServicesWereReset;
}

- (void)reportPlaybackFailure:(NSError *)error fallback:(NSString *)fallback {
    if (self.systemSleeping && self.playingURL != nil) return;
    if (self.failureReported || self.recoveryScheduled) return;
    if ([self canRecoverFromError:error]) {
        NSString *reason = error.localizedDescription.length > 0
            ? error.localizedDescription : fallback;
        fprintf(stderr, "VideoRenderer: playback interrupted (%s); rebuilding\n",
                reason.UTF8String ?: "unknown");
        [self scheduleRecovery];
        return;
    }
    self.failureReported = YES;
    NSString *message = error.localizedDescription.length > 0 ? error.localizedDescription : fallback;
    fprintf(stderr, "VideoRenderer: playback failed: %s\n", message.UTF8String ?: "unknown error");
    if (self.videoDidFailBlock) self.videoDidFailBlock(message);
}

- (void)teardownPlaybackForRestart {
    CMTime currentTime = self.player.currentItem.currentTime;
    if (!CMTIME_IS_NUMERIC(self.resumeTime) && self.everProducedFrame &&
        CMTIME_IS_NUMERIC(currentTime) && CMTimeCompare(currentTime, kCMTimeZero) >= 0) {
        self.resumeTime = currentTime;
    }
    self.openGeneration += 1;
    [self.player pause];
    [self clearSnapshotOutput];
    [self.player removeAllItems];
    [self removeItemEndObservers];
    [self detachLooperObserver];
    self.looper = nil;
    self.memoryAssetLoader = nil;
    self.frameProbe = nil;
    self.snapshotOutput = nil;
    self.colorComposition = nil;
    self.colorTemplateItem = nil;
    self.colorPreparing = NO;
    self.loaded = NO;
    self.failureReported = NO;
    self.firstFrameReported = NO;
    self.resumeSeekStarted = NO;
    self.resumeSeekCompleted = NO;
    self.recoveryScheduled = NO;
    self.lastItemEndReport = 0;
    self.lastPlaybackTime = NAN;
    self.lastLoopCount = NSNotFound;
    self.stalledPlaybackSamples = 0;
    self.stablePlaybackSamples = 0;
}

- (void)scheduleRecovery {
    if (self.systemSleeping || self.playingURL == nil ||
        self.failureReported || self.recoveryScheduled) return;
    self.recoveryScheduled = YES;
    self.recoveryAttempts += 1;
    NSURL *url = self.playingURL;
    const uint64_t generation = self.openGeneration;
    const NSTimeInterval delay = kVRRecoveryBaseDelay * (NSTimeInterval)self.recoveryAttempts;
    __weak __typeof__(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong __typeof__(weakSelf) strongSelf = weakSelf;
        // An old task must not clear the flag belonging to a newer recovery.
        if (strongSelf == nil || strongSelf.openGeneration != generation) return;
        [strongSelf teardownPlaybackForRestart];
        NSError *playError = nil;
        if (![strongSelf startPlaybackOfURL:url error:&playError]) {
            [strongSelf reportPlaybackFailure:playError
                                     fallback:@"video could not be restarted"];
        }
    });
}

- (void)observeSystemPowerTransitions {
    NSNotificationCenter *center = NSWorkspace.sharedWorkspace.notificationCenter;
    __weak __typeof__(self) weakSelf = self;
    void (^wake)(NSNotification *) = ^(NSNotification *note) {
        (void)note;
        [weakSelf handleSystemDidWake];
    };
    for (NSNotificationName name in @[ NSWorkspaceDidWakeNotification,
                                       NSWorkspaceScreensDidWakeNotification ]) {
        [self.systemPowerObservers addObject:
            [center addObserverForName:name
                                object:nil
                                 queue:NSOperationQueue.mainQueue
                            usingBlock:wake]];
    }
    [self.systemPowerObservers addObject:
        [center addObserverForName:NSWorkspaceWillSleepNotification
                            object:nil
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(NSNotification *note) {
            (void)note;
            [weakSelf handleSystemWillSleep];
        }]];
}

- (void)handleSystemWillSleep {
    if (self.systemSleeping) return;
    self.systemSleeping = YES;
    // A transcode can finish in the background; defer its playback, not its work.
    if (self.playingURL == nil || self.failureReported) return;
    fprintf(stderr, "VideoRenderer: system sleeping, dropping playback until wake\n");
    [self teardownPlaybackForRestart];
    self.recoveryAttempts = 0;
}

- (void)handleSystemDidWake {
    self.systemSleeping = NO;
    [self updateDynamicRangeForScreen:self.window.screen ?: NSScreen.mainScreen];
    if (self.failureReported) return;
    if (self.playingURL != nil && !self.loaded) {
        if (!self.recoveryScheduled) {
            fprintf(stderr, "VideoRenderer: rebuilding playback after wake\n");
        }
        [self scheduleRecovery];
        return;
    }
    if (!self.loaded) return;
    AVPlayerItem *current = self.player.currentItem;
    if (current != nil && current.status == AVPlayerItemStatusFailed) {
        [self reportPlaybackFailure:current.error
                           fallback:@"video failed after the system woke"];
        return;
    }
    [self applyPlaybackState];
    const uint64_t generation = self.openGeneration;
    __weak __typeof__(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kVRWakeVerifyDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong __typeof__(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.openGeneration != generation) return;
        [strongSelf verifyPlaybackAfterWakeForGeneration:generation attemptsLeft:3];
    });
}

- (void)verifyPlaybackAfterWakeForGeneration:(uint64_t)generation
                                attemptsLeft:(NSInteger)attemptsLeft {
    if (self.openGeneration != generation) return;
    if (self.systemSleeping || !self.loaded || !self.firstFrameReported ||
        self.failureReported || self.recoveryScheduled) return;
    if (self.hostPaused || self.playbackRate <= 0.0f) return;
    AVPlayerItem *current = self.player.currentItem;
    if (current == nil) {
        [self reportPlaybackFailure:nil fallback:@"video lost its item after the system woke"];
        return;
    }
    if (current.status == AVPlayerItemStatusFailed) {
        [self reportPlaybackFailure:current.error
                           fallback:@"video failed after the system woke"];
        return;
    }
    if (self.player.timeControlStatus == AVPlayerTimeControlStatusPlaying) return;
    if (attemptsLeft <= 0) {
        [self reportPlaybackFailure:nil fallback:@"video stalled after the system woke"];
        return;
    }
    [self.player playImmediatelyAtRate:self.playbackRate];
    __weak __typeof__(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kVRWakeVerifyDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf verifyPlaybackAfterWakeForGeneration:generation
                                          attemptsLeft:attemptsLeft - 1];
    });
}

- (void)checkPlaybackHealth {
    if (self.systemSleeping || !self.loaded || !self.firstFrameReported || self.failureReported ||
        self.recoveryScheduled || self.hostPaused || self.playbackRate <= 0.0f) {
        self.lastPlaybackTime = NAN;
        self.lastLoopCount = NSNotFound;
        self.stalledPlaybackSamples = 0;
        self.stablePlaybackSamples = 0;
        return;
    }

    AVPlayerItem *item = self.player.currentItem;
    if (item == nil || item.status == AVPlayerItemStatusFailed) return;
    double currentTime = CMTimeGetSeconds(item.currentTime);
    if (!isfinite(currentTime)) return;

    NSInteger loopCount = self.looper.loopCount;
    BOOL progressed = !isfinite(self.lastPlaybackTime) ||
        loopCount != self.lastLoopCount ||
        fabs(currentTime - self.lastPlaybackTime) >= 0.01;
    self.lastPlaybackTime = currentTime;
    self.lastLoopCount = loopCount;

    if (progressed) {
        self.stalledPlaybackSamples = 0;
        self.stablePlaybackSamples += 1;
        if (self.stablePlaybackSamples >= kVRStablePlaybackSamples) {
            self.recoveryAttempts = 0;
            self.stablePlaybackSamples = kVRStablePlaybackSamples;
        }
        return;
    }

    self.stablePlaybackSamples = 0;
    self.stalledPlaybackSamples += 1;
    if (self.stalledPlaybackSamples < kVRPlaybackStallSamples) return;

    NSString *reason = self.player.reasonForWaitingToPlay ?: @"none";
    NSString *message = [NSString stringWithFormat:
        @"video playback stalled at %.3fs; status=%ld reason=%@ empty=%d likely=%d",
        currentTime, (long)self.player.timeControlStatus, reason,
        item.playbackBufferEmpty, item.playbackLikelyToKeepUp];
    [self reportPlaybackFailure:nil fallback:message];
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (context == kVRPresentationSizeContext) {
        __weak __typeof__(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf updateVideoLayout]; });
        return;
    }
    if (context == kVRCurrentItemStatusContext) {
        AVPlayerItem *current = self.player.currentItem;
        if (current != nil && current.status == AVPlayerItemStatusFailed) {
            [self reportPlaybackFailure:current.error fallback:@"video item failed to load"];
        }
        return;
    }
    if (context == kVRLooperStatusContext) {
        AVPlayerLooper *looper = (AVPlayerLooper *)object;
        if (looper.status == AVPlayerLooperStatusFailed) {
            [self reportPlaybackFailure:looper.error
                               fallback:@"video could not be decoded or looped"];
            return;
        }
        // Re-scope the end-of-item observers: the items the looper actually
        // plays only exist once it leaves the unknown state.
        [self installItemEndObserversForLooper:looper];
        return;
    }
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}

#pragma mark - End of item

- (void)removeItemEndObservers {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (id observer in self.itemEndObservers) {
        [center removeObserver:observer];
    }
    [self.itemEndObservers removeAllObjects];
}

- (void)installItemEndObserversForLooper:(AVPlayerLooper *)looper {
    [self removeItemEndObservers];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    __weak __typeof__(self) weakSelf = self;
    // AVPlayerLooper plays COPIES of the template item, so these are the only
    // items that ever post the notification for us. Scoping the observer to
    // each of them keeps it off every other AVPlayerItem in the process.
    for (AVPlayerItem *looped in looper.loopingPlayerItems) {
        [self.itemEndObservers addObject:
            [center addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                                object:looped
                                 queue:NSOperationQueue.mainQueue
                            usingBlock:^(NSNotification * _Nonnull note) {
                (void)note;
                [weakSelf handleItemDidPlayToEnd];
            }]];
    }
    if (self.itemEndObservers.count > 0) return;
    // The looper is not ready yet (or exposes no items): keep a filtered
    // process-wide observer so the event is never silently lost.
    [self.itemEndObservers addObject:
        [center addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                            object:nil
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(NSNotification * _Nonnull note) {
            __strong __typeof__(weakSelf) strongSelf = weakSelf;
            if (strongSelf == nil || note.object == nil) return;
            if (![strongSelf.player.items containsObject:note.object]) return;
            [strongSelf handleItemDidPlayToEnd];
        }]];
}

- (void)handleItemDidPlayToEnd {
    CFTimeInterval now = CACurrentMediaTime();
    if (self.lastItemEndReport > 0 && (now - self.lastItemEndReport) < kVRMinItemEndInterval) return;
    self.lastItemEndReport = now;
    if (self.videoDidEndBlock) self.videoDidEndBlock();
}

- (BOOL)openWallpaper:(VRVideoManifest *)manifest error:(NSError **)error {
    if (manifest == nil || manifest.videoURL == nil) {
        if (error != NULL) *error = VRVideoEngineError(VRVideoEngineErrorInvalidManifest,
                                                       @"invalid video wallpaper manifest");
        return NO;
    }

    [self.player pause];
    [self.player removeAllItems];
    [self removeItemEndObservers];
    [self detachLooperObserver];
    self.looper = nil;
    self.memoryAssetLoader = nil;
    self.frameProbe = nil;
    self.loaded = NO;
    self.failureReported = NO;
    self.firstFrameReported = NO;
    self.hostPaused = !self.autoplay;
    self.lastItemEndReport = 0;
    self.playingURL = nil;
    self.everProducedFrame = NO;
    self.recoveryAttempts = 0;
    self.recoveryScheduled = NO;
    self.resumeTime = kCMTimeInvalid;
    self.resumeSeekStarted = NO;
    self.resumeSeekCompleted = NO;
    self.lastPlaybackTime = NAN;
    self.lastLoopCount = NSNotFound;
    self.stalledPlaybackSamples = 0;
    self.stablePlaybackSamples = 0;
    self.openGeneration += 1;

    NSURL *source = manifest.videoURL;
    NSURL *rewritten = [VRTranscoder playableURLForSourceURL:source];
    NSDictionary *sourceAttributes = [NSFileManager.defaultManager attributesOfItemAtPath:source.path error:nil];
    NSDictionary *cacheAttributes = [NSFileManager.defaultManager attributesOfItemAtPath:rewritten.path error:nil];
    NSDate *sourceDate = sourceAttributes[NSFileModificationDate];
    NSDate *cacheDate = cacheAttributes[NSFileModificationDate];
    BOOL cacheIsCurrent = cacheDate != nil && sourceDate != nil &&
        [cacheDate compare:sourceDate] != NSOrderedAscending;

    if ([VRTranscoder fileIsDecodable:source]) {
        if (![rewritten isEqual:source] && !cacheIsCurrent) {
            [NSFileManager.defaultManager removeItemAtURL:rewritten error:nil];
        }
        return [self startPlaybackOfURL:source error:error];
    }

    if (![rewritten isEqual:source] &&
        [NSFileManager.defaultManager fileExistsAtPath:rewritten.path] &&
        cacheIsCurrent &&
        [VRTranscoder fileIsDecodable:rewritten]) {
        return [self startPlaybackOfURL:rewritten error:error];
    }

    // Undecodable: rewrite to H.264 off the main thread. -openWallpaper: runs
    // before [app run], so blocking here would stall the whole launch.
    fprintf(stderr, "VideoRenderer: %s cannot be decoded; converting to H.264\n",
            source.lastPathComponent.UTF8String ?: "video");
    uint64_t generation = self.openGeneration;
    __weak __typeof__(self) weakSelf = self;
    // Announce the rewrite before any of it happens: the first real progress
    // callback can be seconds away on a large file, and the UI needs something
    // to show for that gap other than a black wallpaper.
    if (self.videoTranscodeProgressBlock) self.videoTranscodeProgressBlock(0.0, NO);
    dispatch_async(self.transcodeQueue, ^{
        NSError *transcodeError = nil;
        BOOL ok = [VRTranscoder transcodeFileAtURL:source
                                             toURL:rewritten
                                          progress:^(double fraction) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong __typeof__(weakSelf) strongSelf = weakSelf;
                if (strongSelf == nil || strongSelf.openGeneration != generation) return;
                if (strongSelf.videoTranscodeProgressBlock) {
                    strongSelf.videoTranscodeProgressBlock(fraction, NO);
                }
            });
        }
                                             error:&transcodeError];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong __typeof__(weakSelf) strongSelf = weakSelf;
            if (strongSelf == nil || strongSelf.openGeneration != generation) return;
            if (strongSelf.videoTranscodeProgressBlock) {
                strongSelf.videoTranscodeProgressBlock(ok ? 1.0 : 0.0, YES);
            }
            if (!ok) {
                [strongSelf reportPlaybackFailure:transcodeError
                                        fallback:@"video format is not supported"];
                return;
            }
            NSError *playError = nil;
            if (![strongSelf startPlaybackOfURL:rewritten error:&playError]) {
                [strongSelf reportPlaybackFailure:playError
                                        fallback:@"converted video could not be played"];
            }
        });
    });
    return YES;
}

- (BOOL)startPlaybackOfURL:(NSURL *)url error:(NSError **)error {
    if (self.systemSleeping) {
        self.playingURL = url;
        return YES;
    }
    NSDictionary *assetOptions = @{
        AVURLAssetPreferPreciseDurationAndTimingKey: @NO,
    };
    NSURL *assetURL = url;
    if (self.loadFromMemory) {
        VRMemoryAssetLoader *loader = [VRMemoryAssetLoader loaderWithFileURL:url error:error];
        if (loader == nil) return NO;
        self.memoryAssetLoader = loader;
        assetURL = loader.assetURL;
    }
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:assetURL options:assetOptions];
    [self.memoryAssetLoader attachToAsset:asset];
    AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:asset];
    self.colorTemplateItem = item;
    if (!VRColorIdentity(self.colorAdjustment)) {
        self.playingURL = url;
        const uint64_t generation = self.openGeneration;
        __weak VRVideoRendererEngine *weakSelf = self;
        [self prepareColorCompositionForAsset:asset completion:^(AVVideoComposition *composition, NSError *failure) {
            VRVideoRendererEngine *engine = weakSelf;
            if (!engine || engine.openGeneration != generation || engine.systemSleeping) return;
            if (!composition) { [engine reportPlaybackFailure:failure fallback:@"video color composition failed"]; return; }
            engine.colorComposition = composition;
            item.videoComposition = VRColorIdentity(engine.colorAdjustment) ? nil : composition;
            NSError *startError = nil;
            if (![engine startPlayerItem:item URL:url error:&startError])
                [engine reportPlaybackFailure:startError fallback:@"video could not be queued"];
        }];
        return YES;
    }
    return [self startPlayerItem:item URL:url error:error];
}

- (BOOL)startPlayerItem:(AVPlayerItem *)item URL:(NSURL *)url error:(NSError **)error {
    if (![self.player canInsertItem:item afterItem:nil]) {
        if (error != NULL) {
            *error = VRVideoEngineError(VRVideoEngineErrorCannotQueueItem,
                                        [NSString stringWithFormat:@"cannot queue video: %@",
                                                                   url.path]);
        }
        return NO;
    }

    self.looper = [AVPlayerLooper playerLooperWithPlayer:self.player templateItem:item];
    self.player.volume = self.volume;
    [self applyAudioState];
    self.playingURL = url;
    self.loaded = YES;

    // Initial delivery arms the fallback end-of-item observer immediately and
    // reports a looper that has already failed; the Ready transition then
    // re-scopes the observers to the items the looper actually plays.
    // NSKeyValueObservingOptionInitial delivers SYNCHRONOUSLY from inside
    // -addObserver:, so the flag has to be set first: an already-failed looper
    // reports the failure from that call, and a handler that re-enters
    // -openWallpaper: would otherwise reach -detachLooperObserver with the flag
    // still NO, skip the removal, and leave the looper deallocating with a live
    // KVO registration.
    self.looperObserved = YES;
    [self.looper addObserver:self
                  forKeyPath:@"status"
                     options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew
                     context:kVRLooperStatusContext];

    [self armFirstFrameWatchdogForGeneration:self.openGeneration
                                    deadline:[NSDate dateWithTimeIntervalSinceNow:
                                                 kVRFirstFrameTimeout]];

    [self restorePlaybackTimeIfNeeded];
    [self applyPlaybackState];
    return YES;
}

- (void)restorePlaybackTimeIfNeeded {
    if (self.systemSleeping || !self.loaded || self.failureReported ||
        !CMTIME_IS_NUMERIC(self.resumeTime) || self.resumeSeekStarted) return;
    AVPlayerItem *current = self.player.currentItem;
    if (current.status != AVPlayerItemStatusReadyToPlay) return;

    // Attach before seeking so the output receives the target frame even when paused.
    if (self.frameProbe == nil || ![current.outputs containsObject:self.frameProbe]) {
        self.frameProbe = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:@{
            (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
        }];
        [current addOutput:self.frameProbe];
    }
    CMTime target = self.resumeTime;
    if (CMTIME_IS_NUMERIC(current.duration) &&
        CMTimeCompare(target, current.duration) >= 0) {
        target = kCMTimeZero;
    }
    self.resumeSeekStarted = YES;
    const uint64_t generation = self.openGeneration;
    __weak __typeof__(self) weakSelf = self;
    [self.player seekToTime:target toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero
         completionHandler:^(BOOL finished) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong __typeof__(weakSelf) strongSelf = weakSelf;
            if (strongSelf == nil || strongSelf.openGeneration != generation) return;
            if (!finished) {
                [strongSelf reportPlaybackFailure:strongSelf.player.currentItem.error
                                         fallback:@"video could not be restarted"];
                return;
            }
            strongSelf.resumeSeekCompleted = YES;
        });
    }];
}

// Polls rather than sampling once, and attaches the output to the item the looper
// is actually playing — a copy of the template, which is also why the probe
// cannot be installed up front. hasNewPixelBufferForItemTime: reads false for a
// moment after each loop restart too, so only an entire window without a single
// frame counts as failure.
- (void)armFirstFrameWatchdogForGeneration:(uint64_t)generation
                                  deadline:(NSDate *)deadline {
    __weak __typeof__(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong __typeof__(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.openGeneration != generation) return;
        if (strongSelf.systemSleeping || strongSelf.failureReported || !strongSelf.loaded) return;

        AVPlayerItem *current = strongSelf.player.currentItem;
        if (current == nil) {
            if (deadline.timeIntervalSinceNow <= 0) {
                [strongSelf reportPlaybackFailure:nil
                                        fallback:@"video produced no playable item"];
                return;
            }
            [strongSelf armFirstFrameWatchdogForGeneration:generation deadline:deadline];
            return;
        }
        [strongSelf restorePlaybackTimeIfNeeded];
        AVPlayerItemVideoOutput *probe = strongSelf.frameProbe;
        if (probe == nil || ![current.outputs containsObject:probe]) {
            probe = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:@{
                (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            }];
            strongSelf.frameProbe = probe;
            [current addOutput:probe];
            [strongSelf armFirstFrameWatchdogForGeneration:generation deadline:deadline];
            return;
        }
        BOOL positionReady = !CMTIME_IS_NUMERIC(strongSelf.resumeTime) || strongSelf.resumeSeekCompleted;
        if (positionReady && [probe hasNewPixelBufferForItemTime:current.currentTime]) {
            [current removeOutput:probe];
            strongSelf.frameProbe = nil;
            strongSelf.everProducedFrame = YES;
            if (!strongSelf.firstFrameReported) {
                strongSelf.firstFrameReported = YES;
                strongSelf.resumeTime = kCMTimeInvalid;
                strongSelf.resumeSeekStarted = NO;
                strongSelf.resumeSeekCompleted = NO;
                [strongSelf applyPlaybackState];
                if (strongSelf.firstFrameReadyBlock) strongSelf.firstFrameReadyBlock();
            }
            return;
        }
        if (deadline.timeIntervalSinceNow > 0) {
            [strongSelf armFirstFrameWatchdogForGeneration:generation deadline:deadline];
            return;
        }
        [current removeOutput:probe];
        strongSelf.frameProbe = nil;
        [strongSelf reportPlaybackFailure:nil
                                fallback:@"video produced no frames; format is unsupported"];
    });
}

// No NSProcessInfo activity assertion: this is background desktop decoration.
// Holding one for the whole playback lifetime raised the process to
// UserInitiated QoS and disabled App Nap, timer coalescing and automatic
// termination. AVPlayer already takes the assertions it actually needs while
// it has frames to present, and a wallpaper that gets throttled while it is
// fully occluded is the desired behaviour, not a bug.
- (void)play {
    self.hostPaused = NO;
    [self applyPlaybackState];
}

- (void)pause {
    self.hostPaused = YES;
    [self applyPlaybackState];
}

- (void)setPlaybackRate:(float)playbackRate {
    _playbackRate = VRClampPlaybackRate(playbackRate);
    [self applyPlaybackState];
}

- (void)applyPlaybackState {
    if (!self.loaded) return;
    if (self.systemSleeping || CMTIME_IS_NUMERIC(self.resumeTime)) {
        [self.player pause];
        [self applyAudioState];
        return;
    }
    if (!self.firstFrameReported) {
        [self applyAudioState];
        float startupRate = self.playbackRate > 0.0f ? self.playbackRate : 1.0f;
        [self.player playImmediatelyAtRate:startupRate];
        return;
    }
    if (self.hostPaused || self.playbackRate <= 0.0f) {
        [self.player pause];
        [self applyAudioState];
        return;
    }
    [self applyAudioState];
    [self.player playImmediatelyAtRate:self.playbackRate];
}

- (void)applyAudioState {
    // Desired mute state stays separate from the temporary decoder warm-up gate.
    self.player.muted = self.muted || self.systemSleeping || CMTIME_IS_NUMERIC(self.resumeTime) ||
        (!self.firstFrameReported && (self.hostPaused || self.playbackRate <= 0.0f));
}

- (void)setVolume:(float)volume {
    _volume = VRClampVolume(volume);
    self.player.volume = _volume;
}

- (void)setMuted:(BOOL)muted {
    _muted = muted;
    [self applyAudioState];
}

- (void)takeSnapshotToPath:(NSString *)path
                completion:(void (^)(BOOL ok))completion {
    if (path.length == 0) {
        if (completion) completion(NO);
        return;
    }
    [self attemptSnapshotToPath:path attemptsLeft:kVRSnapshotAttempts
                     completion:completion];
}

- (void)attemptSnapshotToPath:(NSString *)path
                 attemptsLeft:(NSInteger)attemptsLeft
                   completion:(void (^)(BOOL ok))completion {
    if ([self copySnapshotToPath:path]) {
        [self clearSnapshotOutput];
        if (completion) completion(YES);
        return;
    }
    if (attemptsLeft <= 1) {
        [self clearSnapshotOutput];
        if (completion) completion(NO);
        return;
    }
    __weak __typeof__(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(kVRSnapshotRetryDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong __typeof__(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil) {
            if (completion) completion(NO);
            return;
        }
        [strongSelf attemptSnapshotToPath:path
                            attemptsLeft:attemptsLeft - 1
                              completion:completion];
    });
}

/// One attempt. Attaching the output is itself an attempt that cannot succeed:
/// the decoder needs a frame or two before it vends into a new output.
- (BOOL)copySnapshotToPath:(NSString *)path {
    AVPlayerItem *item = self.player.currentItem;
    if (item == nil || item.status != AVPlayerItemStatusReadyToPlay) return NO;

    AVPlayerItemVideoOutput *output = self.snapshotOutput;
    if (output == nil || ![item.outputs containsObject:output]) {
        [self clearSnapshotOutput];
        output = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:@{
            (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
        }];
        self.snapshotOutput = output;
        [item addOutput:output];
        return NO;
    }

    const CMTime now = item.currentTime;
    if (!CMTIME_IS_VALID(now)) return NO;
    CVPixelBufferRef buffer =
        [output copyPixelBufferForItemTime:now itemTimeForDisplay:NULL];
    if (buffer == NULL) return NO;

    CIImage *ciImage = [CIImage imageWithCVPixelBuffer:buffer];
    AVAssetTrack *track = [item.asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    if (track != nil && item.videoComposition == nil) {
        const CGAffineTransform transform = track.preferredTransform;
        const CGAffineTransform imageTransform = CGAffineTransformMake(
            transform.a, -transform.b, -transform.c, transform.d, transform.tx, -transform.ty);
        ciImage = [ciImage imageByApplyingTransform:imageTransform];
    }
    CGRect extent = ciImage.extent;
    CGRect target = [self convertRectToBacking:self.bounds];
    target.origin = CGPointZero;
    target.size.width = round(target.size.width);
    target.size.height = round(target.size.height);
    CGSize source = item.presentationSize;
    if (extent.size.width <= 0 || extent.size.height <= 0 || source.width <= 0 ||
        source.height <= 0 || target.size.width <= 0 || target.size.height <= 0) {
        CVPixelBufferRelease(buffer);
        return NO;
    }
    VRVideoLayout layout = VRCalculateVideoLayout(source, target, (int)self.fillMode,
                                                   self.positionX, self.positionY, false);
    ciImage = [ciImage imageByApplyingTransform:CGAffineTransformMakeTranslation(-extent.origin.x, -extent.origin.y)];
    ciImage = [ciImage imageByApplyingTransform:CGAffineTransformMakeScale(
        layout.frame.size.width / extent.size.width, layout.frame.size.height / extent.size.height)];
    ciImage = [ciImage imageByApplyingTransform:CGAffineTransformMakeTranslation(
        layout.frame.origin.x, layout.frame.origin.y)];
    CIImage *background = [[CIImage imageWithColor:[CIColor colorWithRed:0 green:0 blue:0 alpha:1]]
        imageByCroppingToRect:target];
    ciImage = [[ciImage imageByCompositingOverImage:background] imageByCroppingToRect:target];
    CIContext *context = [CIContext contextWithOptions:nil];
    CGImageRef cgImage = [context createCGImage:ciImage fromRect:ciImage.extent];
    CVPixelBufferRelease(buffer);
    if (cgImage == NULL) return NO;

    const BOOL ok = VREncodeSnapshot(cgImage, path);
    CGImageRelease(cgImage);
    return ok;
}

- (void)clearSnapshotOutput {
    AVPlayerItemVideoOutput *output = self.snapshotOutput;
    if (output == nil) return;
    for (AVPlayerItem *item in self.player.items) {
        if ([item.outputs containsObject:output]) [item removeOutput:output];
    }
    self.snapshotOutput = nil;
}

- (void)setFillMode:(VRVideoFillMode)fillMode {
    _fillMode = fillMode;
    [self updateVideoLayout];
}

- (void)setPositionX:(double)x y:(double)y {
    _positionX = VRClampPosition(x);
    _positionY = VRClampPosition(y);
    [self updateVideoLayout];
}

- (void)prepareColorCompositionForAsset:(AVAsset *)asset
                            completion:(void (^)(AVVideoComposition *, NSError *))completion {
    VRColorState *state = self.colorState;
    [AVVideoComposition videoCompositionWithAsset:asset applyingCIFiltersWithHandler:^(AVAsynchronousCIImageFilteringRequest *request) {
        CIImage *image = VRColorImage(request.sourceImage, [state read], state.hdr);
        [request finishWithImage:[image imageByCroppingToRect:request.sourceImage.extent] context:VRColorContext()];
    } completionHandler:^(AVVideoComposition *composition, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            AVAssetTrack *track = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
            state.hdr = [track hasMediaCharacteristic:AVMediaCharacteristicContainsHDRVideo];
            AVMutableVideoComposition *result = [composition mutableCopy];
            CMFormatDescriptionRef format = (__bridge CMFormatDescriptionRef)track.formatDescriptions.firstObject;
            if (format) {
                NSDictionary *extensions = (__bridge NSDictionary *)CMFormatDescriptionGetExtensions(format);
                result.colorPrimaries = extensions[(__bridge NSString *)kCMFormatDescriptionExtension_ColorPrimaries];
                result.colorTransferFunction = extensions[(__bridge NSString *)kCMFormatDescriptionExtension_TransferFunction];
                result.colorYCbCrMatrix = extensions[(__bridge NSString *)kCMFormatDescriptionExtension_YCbCrMatrix];
            }
            completion(result, error);
        });
    }];
}

- (void)applyColorComposition {
    AVVideoComposition *composition = VRColorIdentity(self.colorAdjustment) ? nil : self.colorComposition;
    self.colorTemplateItem.videoComposition = composition;
    for (AVPlayerItem *item in self.looper.loopingPlayerItems) item.videoComposition = [composition copy];
    self.player.currentItem.videoComposition = [composition copy];
}

- (void)setColorAdjustment:(VRColorAdjustment)value {
    value = { VRColorValue(@(value.brightness)), VRColorValue(@(value.contrast)), VRColorValue(@(value.saturation)) };
    _colorAdjustment = value;
    if (self.playbackOwner) return;
    [self.colorState update:value];
    if (self.colorComposition || VRColorIdentity(value)) { [self applyColorComposition]; return; }
    AVPlayerItem *item = self.player.currentItem;
    if (!item || self.colorPreparing) return;
    self.colorPreparing = YES;
    const uint64_t generation = self.openGeneration;
    __weak VRVideoRendererEngine *weakSelf = self;
    [self prepareColorCompositionForAsset:item.asset completion:^(AVVideoComposition *composition, NSError *error) {
        VRVideoRendererEngine *engine = weakSelf;
        if (!engine || engine.openGeneration != generation) return;
        engine.colorPreparing = NO;
        if (!composition) { [engine reportPlaybackFailure:error fallback:@"video color composition failed"]; return; }
        engine.colorComposition = composition;
        [engine applyColorComposition];
    }];
}

- (void)setHDREnabled:(BOOL)enabled {
    _hdrEnabled = enabled;
    [self updateDynamicRangeForScreen:self.window.screen ?: NSScreen.mainScreen];
}

- (void)updateDynamicRangeForScreen:(NSScreen *)screen {
    BOOL enabled = self.hdrEnabled && screen != nil &&
        screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.0;
    if (@available(macOS 26.0, *)) {
        CADynamicRange range = enabled ? CADynamicRangeConstrainedHigh : CADynamicRangeStandard;
        self.layer.preferredDynamicRange = range;
        self.playerLayer.preferredDynamicRange = range;
    } else if (@available(macOS 14.0, *)) {
        self.layer.wantsExtendedDynamicRangeContent = enabled;
        self.playerLayer.wantsExtendedDynamicRangeContent = enabled;
    }
}

@end
