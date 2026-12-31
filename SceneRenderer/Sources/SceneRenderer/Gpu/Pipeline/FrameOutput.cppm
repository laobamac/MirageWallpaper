//
//  FrameOutput.cppm
//  Mirage Wallpaper
//
//  Created on 2026/12/31.
//  Copyright © 2026 王孝慈. All rights reserved.
//

export module sr.render:output;
import rstd.cppstd;

export namespace sr
{
using FramePixels = std::function<void(const uint8_t*, uint32_t, uint32_t)>;

struct RenderOutput {
    std::shared_ptr<void> layer;
    bool metalfx {};
    std::function<void()> prepared;
    std::function<void()> presented;
};

struct RenderInitInfo {
    bool manual_frames {};
    uint32_t random_seed { 1 };
    uint32_t width { 1920 };
    uint32_t height { 1080 };
    std::string video_hwdec { "auto" };
    std::string cache_dir;
    size_t scene_key {};
    uint32_t msaa_samples { 1 };
    bool allow_on_demand {};
    std::function<void(bool running)> frame_activity_callback;
    std::function<void(std::string)> failure_callback;
    std::function<void(std::vector<RenderOutput>&)> outputs;
    std::function<FramePixels()> readback;
};
}
