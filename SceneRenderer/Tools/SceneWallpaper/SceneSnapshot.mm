#include "SceneSnapshot.h"

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <memory>
#include <mutex>
#include <vector>

namespace mirage {

namespace {

struct FrameSink {
    std::mutex              mutex;
    std::condition_variable ready;
    std::vector<uint8_t>    pixels;
    uint32_t                width { 0 };
    uint32_t                height { 0 };
    bool                    filled { false };
};

void Capture(const std::shared_ptr<FrameSink>& sink, const uint8_t* rgba, uint32_t width, uint32_t height) {
    if (!sink || !rgba || !width || !height) return;
    std::scoped_lock lock(sink->mutex);
    if (sink->filled) return; // one-shot: ignore every frame after the first
    const std::size_t bytes = static_cast<std::size_t>(width) * height * 4;
    sink->pixels.assign(rgba, rgba + bytes);
    sink->width  = width;
    sink->height = height;
    sink->filled = true;
    sink->ready.notify_all();
}

bool WriteImage(CGImageRef image, NSString* path, CFStringRef type) {
    NSURL* url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef dest =
        CGImageDestinationCreateWithURL((__bridge CFURLRef)url, type, 1, nullptr);
    if (dest == nullptr) return false;
    NSDictionary* options = @{ (id)kCGImageDestinationLossyCompressionQuality: @0.9 };
    CGImageDestinationAddImage(dest, image, (__bridge CFDictionaryRef)options);
    const bool ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    return ok;
}

/// HEIC keeps a 5K still in the low hundreds of KB; Macs with no HEVC encoder
/// return a null destination, so fall back to JPEG rather than writing nothing.
bool EncodeRGBA(const std::vector<uint8_t>& pixels, uint32_t width, uint32_t height,
                const std::string& path) {
    const std::size_t expected = static_cast<std::size_t>(width) * height * 4;
    if (pixels.size() < expected) return false;

    CFDataRef data = CFDataCreate(nullptr, pixels.data(), static_cast<CFIndex>(expected));
    if (data == nullptr) return false;
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
    if (provider == nullptr) {
        CFRelease(data);
        return false;
    }

    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    // The scene composite is opaque, so alpha is skipped rather than trusted —
    // a premultiplied read of a stale alpha channel would darken the still.
    const uint32_t bitmap_info =
        static_cast<uint32_t>(kCGImageAlphaNoneSkipLast) |
        static_cast<uint32_t>(kCGBitmapByteOrderDefault);
    CGImageRef image = CGImageCreate(
        width, height, 8, 32, static_cast<std::size_t>(width) * 4, space,
        static_cast<CGBitmapInfo>(bitmap_info),
        provider, nullptr, false, kCGRenderingIntentDefault);

    bool ok = false;
    if (image != nullptr) {
        NSString* ns_path = [NSString stringWithUTF8String:path.c_str()];
        if (ns_path != nil) {
            ok = WriteImage(image, ns_path, (__bridge CFStringRef)UTTypeHEIC.identifier);
            if (! ok) {
                ok = WriteImage(image, ns_path, (__bridge CFStringRef)UTTypeJPEG.identifier);
            }
        }
        CGImageRelease(image);
    }
    if (space != nullptr) CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    CFRelease(data);
    return ok;
}

} // namespace

bool WriteSceneSnapshot(const std::string& path, double timeout_seconds,
                        std::function<void(SnapshotCallback)> request) {
    if (path.empty() || !request) return false;
    auto sink = std::make_shared<FrameSink>();
    request([weak = std::weak_ptr(sink)](const uint8_t* bytes, uint32_t width, uint32_t height) {
        Capture(weak.lock(), bytes, width, height);
    });
    std::unique_lock lock(sink->mutex);
    if (!sink->ready.wait_for(lock, std::chrono::duration<double>(timeout_seconds),
                              [&] { return sink->filled; })) return false;
    lock.unlock();
    return EncodeRGBA(sink->pixels, sink->width, sink->height, path);
}

}
