//
//  PreviewWindow.mm
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

#include "PreviewWindow.hpp"
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include <algorithm>

@interface MiragePreviewView : NSView <NSWindowDelegate> {
@public
    viewer::Input input;
    CAMetalLayer* surface;
    NSTrackingArea* tracking;
}
@end

@implementation MiragePreviewView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)windowWillClose:(NSNotification*)notification { viewer::Window::stop(); }
- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    self.needsLayout = YES;
}
- (void)layout {
    [super layout];
    if (!surface || !self.window) return;
    const auto size = [self convertRectToBacking:self.bounds].size;
    if (size.width < 1 || size.height < 1) return;
    const bool changed = !CGSizeEqualToSize(surface.drawableSize, size);
    surface.contentsScale = self.window.backingScaleFactor;
    surface.drawableSize = size;
    if (changed && input.resize) input.resize(uint32_t(size.width), uint32_t(size.height));
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (tracking) [self removeTrackingArea:tracking];
    tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingActiveAlways |
        NSTrackingInVisibleRect | NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved
        owner:self userInfo:nil];
    [self addTrackingArea:tracking];
}
- (void)mouseMoved:(NSEvent*)event {
    auto p = [self convertPoint:event.locationInWindow fromView:nil];
    if (input.move && self.bounds.size.width > 0 && self.bounds.size.height > 0)
        input.move(std::clamp(p.x / self.bounds.size.width, 0., 1.),
                   std::clamp(p.y / self.bounds.size.height, 0., 1.));
}
- (void)mouseEntered:(NSEvent*)event { if (input.enter) input.enter(true); [self mouseMoved:event]; }
- (void)mouseExited:(NSEvent*)event { if (input.enter) input.enter(false); }
- (void)mouseDragged:(NSEvent*)event { [self mouseMoved:event]; }
- (void)rightMouseDragged:(NSEvent*)event { [self mouseMoved:event]; }
- (void)otherMouseDragged:(NSEvent*)event { [self mouseMoved:event]; }
- (void)mouseDown:(NSEvent*)event {
    [self mouseMoved:event];
    if (input.button) input.button(int(event.buttonNumber), true);
}
- (void)mouseUp:(NSEvent*)event {
    [self mouseMoved:event];
    if (input.button) input.button(int(event.buttonNumber), false);
}
- (void)rightMouseDown:(NSEvent*)event { [self mouseDown:event]; }
- (void)rightMouseUp:(NSEvent*)event { [self mouseUp:event]; }
- (void)otherMouseDown:(NSEvent*)event { [self mouseDown:event]; }
- (void)otherMouseUp:(NSEvent*)event { [self mouseUp:event]; }
- (void)keyDown:(NSEvent*)event {
    if (event.keyCode == 53) [self.window performClose:nil];
    else [super keyDown:event];
}
@end

namespace viewer {
struct Window::Impl {
    NSWindow* window;
    MiragePreviewView* view;
};

Window::Window(uint32_t width, uint32_t height, Input handlers): impl(std::make_unique<Impl>()) {
    @autoreleasepool {
        auto app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        [app finishLaunching];
        auto bounds = NSMakeRect(0, 0, width, height);
        auto window = [[NSWindow alloc] initWithContentRect:bounds
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable |
                      NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
        auto view = [[MiragePreviewView alloc] initWithFrame:bounds];
        view->input = std::move(handlers);
        view->surface = [CAMetalLayer layer];
        view->surface.device = MTLCreateSystemDefaultDevice();
        view->surface.pixelFormat = MTLPixelFormatBGRA8Unorm;
        view->surface.framebufferOnly = YES;
        view.wantsLayer = YES;
        view.layer = view->surface;
        window.contentView = view;
        window.delegate = view;
        window.acceptsMouseMovedEvents = YES;
        window.releasedWhenClosed = NO;
        window.title = @"SceneViewer";
        [window center];
        [window makeFirstResponder:view];
        [window makeKeyAndOrderFront:nil];
        [view layoutSubtreeIfNeeded];
        auto size = [view convertRectToBacking:view.bounds].size;
        view->surface.drawableSize = size;
        view->input.resize(uint32_t(size.width), uint32_t(size.height));
        impl->window = window;
        impl->view = view;
    }
}

Window::~Window() {
    impl->view->input = {};
    impl->window.delegate = nil;
    [impl->window orderOut:nil];
}

std::shared_ptr<void> Window::layer() const {
    return { (__bridge_retained void*)impl->view->surface, [](void* p) { CFRelease(p); } };
}

void Window::run() {
    @autoreleasepool {
        [NSApp activate];
        [NSApp run];
    }
}

void Window::stop() {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp stop:nil];
        [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined
            location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil
            subtype:0 data1:0 data2:0] atStart:NO];
    });
}
}
