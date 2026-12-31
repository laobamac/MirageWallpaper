#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <os/log.h>

#include <cmath>
#include <cstdint>
#include <memory>
#include <functional>
#include <mutex>

namespace {
struct SaverHost {
    __weak NSView* view {};
    __weak CALayer* root_layer {};
    CAMetalLayer* layer {};
    CGSize fixed_drawable_size {};
    CGSize logged_corrected_bounds_size {};
    NSMutableArray* observers {};
    bool resizing {};
    std::mutex resize_mutex;
    std::function<void()> redraw;
    std::shared_ptr<bool> attached { std::make_shared<bool>(true) };
};

bool IsValidSize(CGSize size) {
    return std::isfinite(size.width) && std::isfinite(size.height) &&
           size.width > 0.0 && size.height > 0.0;
}

bool UpdateDrawableSize(SaverHost* display) {
    if (display == nullptr || display->layer == nil) return false;
    NSView* view = display->view;
    if (view == nil) {
        CALayer* root = display->root_layer;
        if (root == nil) return false;
        const CGSize bounds = root.bounds.size;
        const CGSize drawable = display->fixed_drawable_size;
        if (!IsValidSize(bounds) || !IsValidSize(drawable)) return false;
        if (!std::isfinite(drawable.width / bounds.width)) return false;
        display->layer.contentsScale = drawable.width / bounds.width;
        display->layer.frame = root.bounds;
        display->layer.drawableSize = drawable;
        return true;
    }

    const bool has_fixed_drawable = display->fixed_drawable_size.width > 0.0 &&
                                    display->fixed_drawable_size.height > 0.0;
    if (has_fixed_drawable) {
        NSScreen* screen = view.window.screen ?: NSScreen.mainScreen;
        const CGFloat backing_scale = screen.backingScaleFactor;
        if (std::isfinite(backing_scale) && backing_scale > 0.0) {
            const CGSize expected_bounds = CGSizeMake(
                display->fixed_drawable_size.width / backing_scale,
                display->fixed_drawable_size.height / backing_scale);
            NSRect normalized_bounds = view.bounds;
            const CGSize reported_bounds = normalized_bounds.size;
            if (IsValidSize(expected_bounds) &&
                (std::fabs(reported_bounds.width - expected_bounds.width) > 0.5 ||
                 std::fabs(reported_bounds.height - expected_bounds.height) > 0.5)) {
                normalized_bounds.size = expected_bounds;
                view.bounds = normalized_bounds;
                if (! CGSizeEqualToSize(reported_bounds,
                                        display->logged_corrected_bounds_size)) {
                    display->logged_corrected_bounds_size = reported_bounds;
                    static os_log_t logger =
                        os_log_create("cn.laobamac.Mirage.ScreenSaver", "MetalDisplay");
                    os_log_info(logger,
                                "Corrected host bounds %{public}.0fx%{public}.0f to "
                                "%{public}.0fx%{public}.0f (drawable "
                                "%{public}.0fx%{public}.0f, scale %{public}.2f)",
                                reported_bounds.width, reported_bounds.height,
                                expected_bounds.width, expected_bounds.height,
                                display->fixed_drawable_size.width,
                                display->fixed_drawable_size.height, backing_scale);
                }
            }
        }
    }

    const CGSize bounds = view.bounds.size;
    const CGSize backing = [view convertRectToBacking:view.bounds].size;
    const CGSize drawable = has_fixed_drawable ? display->fixed_drawable_size : backing;
    if (!IsValidSize(bounds) || !IsValidSize(drawable)) return false;
    const CGFloat scale = drawable.width / bounds.width;
    if (!std::isfinite(scale)) return false;
    display->layer.contentsScale = scale;
    display->layer.frame = view.bounds;
    display->layer.drawableSize = drawable;
    return true;
}


void* Create(void* target, bool view, uint32_t width, uint32_t height) {
    if (!target) return nullptr;
    auto create = ^void* {
        auto* host = new SaverHost();
        host->layer = [CAMetalLayer layer];
        host->layer.device = MTLCreateSystemDefaultDevice();
        if (!host->layer.device) { delete host; return nullptr; }
        host->layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        host->layer.framebufferOnly = YES;
        host->layer.contentsGravity = kCAGravityResizeAspect;
        host->layer.opaque = YES;
        host->fixed_drawable_size = CGSizeMake(width, height);
        if (view) {
            NSView* parent = (__bridge NSView*)target;
            host->view = parent;
            parent.wantsLayer = YES;
            parent.layer = host->layer;
            host->observers = [NSMutableArray array];
            auto attached = host->attached;
            auto update = ^(NSNotification*) {
                if (!*attached || host->resizing) return;
                host->resizing = true;
                const auto previous = host->layer.drawableSize;
                const bool valid = UpdateDrawableSize(host);
                host->resizing = false;
                if (valid && !CGSizeEqualToSize(previous, host->layer.drawableSize)) {
                    std::scoped_lock lock(host->resize_mutex);
                    if (host->redraw) host->redraw();
                }
            };
            parent.postsBoundsChangedNotifications = YES;
            parent.postsFrameChangedNotifications = YES;
            for (NSString* name in @[NSViewBoundsDidChangeNotification, NSViewFrameDidChangeNotification,
                                     NSWindowDidChangeBackingPropertiesNotification, NSWindowDidChangeScreenNotification]) {
                id object = [name hasPrefix:@"NSWindow"] ? (id)parent.window : (id)parent;
                [host->observers addObject:[NSNotificationCenter.defaultCenter
                    addObserverForName:name object:object queue:NSOperationQueue.mainQueue usingBlock:update]];
            }
        } else {
            CALayer* parent = (__bridge CALayer*)target;
            host->root_layer = parent;
            host->layer.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
            [parent addSublayer:host->layer];
        }
        if (width && height) host->layer.drawableSize = host->fixed_drawable_size;
        UpdateDrawableSize(host);
        return host;
    };
    if (NSThread.isMainThread) return create();
    __block void* result = nullptr;
    dispatch_sync(dispatch_get_main_queue(), ^{ result = create(); });
    return result;
}
}

extern "C" void* MirageSceneSaverHostCreate(void* view, uint32_t width, uint32_t height) {
    return Create(view, true, width, height);
}

extern "C" void* MirageSceneDesktopHostCreate(void* layer, uint32_t width, uint32_t height) {
    return Create(layer, false, width, height);
}

std::shared_ptr<void> MirageSceneSaverHostLayer(void* handle) {
    auto* host = static_cast<SaverHost*>(handle);
    return { (__bridge_retained void*)host->layer, [](void* layer) { CFRelease(layer); } };
}

uint64_t MirageSceneSaverDevice(void* handle) {
    return static_cast<SaverHost*>(handle)->layer.device.registryID;
}

void MirageSceneSaverOnMain(std::function<void()> callback) {
    dispatch_async(dispatch_get_main_queue(), ^{ callback(); });
}

void MirageSceneSaverOnResize(void* handle, std::function<void()> callback) {
    auto* host = static_cast<SaverHost*>(handle);
    std::scoped_lock lock(host->resize_mutex);
    host->redraw = std::move(callback);
}

extern "C" void MirageSceneSaverHostDestroy(void* handle) {
    auto* host = static_cast<SaverHost*>(handle);
    if (!host) return;
    auto detach = ^{
        *host->attached = false;
        for (id observer in host->observers) [NSNotificationCenter.defaultCenter removeObserver:observer];
        if (host->view.layer == host->layer) host->view.layer = nil;
        [host->layer removeFromSuperlayer];
        delete host;
    };
    if (NSThread.isMainThread) detach();
    else dispatch_async(dispatch_get_main_queue(), detach);
}
