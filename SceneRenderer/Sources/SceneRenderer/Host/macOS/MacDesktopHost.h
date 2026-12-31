#pragma once

#include <cstdint>
#include <functional>
#include <memory>

extern "C" {

struct SceneRendererMacDesktopConfig {
    const char* title;
    std::uint32_t input_hz;
    std::uint32_t screen_index;
    std::uint32_t display_id;
    // Keep the window in the compositor, but fully transparent, until
    // SceneRendererMacDesktopActivate(). This allows CAMetalLayer to produce
    // drawables while the previous wallpaper remains visible.
    bool deferred_show;
};

struct SceneRendererMacDesktopCallbacks {
    void (*mouse_move)(double x, double y, void* userdata);
    void (*mouse_button)(int button, int down, void* userdata);
    void (*mouse_enter)(int entered, void* userdata);
    void (*closed)(void* userdata);
    void (*redraw_requested)(void* userdata);
    void (*resized)(uint32_t width, uint32_t height, void* userdata);
    void (*prepared)(void* userdata);
    // Fired once, from Metal's drawable-presented callback, after the first
    // real scene frame has reached the presentation path.
    void (*first_frame_presented)(std::uint32_t window_id, void* userdata);
    void (*presented)(std::uint32_t window_id, void* userdata);
    void (*activated)(std::uint32_t window_id, void* userdata);
    // Fired only after a failed activation has been hidden again and that
    // hidden state is confirmed by AppKit and WindowServer.
    void (*activation_failed)(void* userdata);
    // Fired after AppKit and WindowServer both report the wallpaper window hidden.
    void (*deactivated)(void* userdata);
    void* userdata;
};

void* SceneRendererMacDesktopCreate(const SceneRendererMacDesktopConfig* config,
                                    SceneRendererMacDesktopCallbacks callbacks);
void  SceneRendererMacDesktopDestroy(void* handle);
int   SceneRendererMacDesktopRun(void* handle);
void  SceneRendererMacDesktopStop(void* handle);
void  SceneRendererMacDesktopActivate(void* handle, bool defer_playback);
void  SceneRendererMacDesktopCommitActivation(void* handle);
void  SceneRendererMacDesktopDeactivate(void* handle, bool keep_visible);
void  SceneRendererMacDesktopSetPaused(void* handle, bool paused);
std::uint32_t SceneRendererMacDesktopPixelWidth(void* handle);
std::uint32_t SceneRendererMacDesktopPixelHeight(void* handle);

// NOTE: media-status routing is not exposed through this C host API. The
// runtime entry point is `sr::SceneWallpaper::setMediaStatus(sr::MediaStatus)`,
// which the app layer (owner of the SceneWallpaper) should call from a
// now-playing observer.

} // extern "C"

std::shared_ptr<void> SceneRendererMacDesktopLayer(void* handle);
std::function<void()> SceneRendererMacDesktopNotification(void* handle, bool presented);
