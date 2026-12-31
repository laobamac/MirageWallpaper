//
//  SceneBaker.cpp
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

#include "BakeSupport.h"
#include <chrono>
#include <condition_variable>
#include <mutex>
#include <deque>
#include <memory>
#include <vector>
#include <string>
#include <cmath>
import rstd.cppstd;
import rstd.log;
import sr.json;
import sr.scene_wallpaper;

namespace {
struct Completion {
    std::mutex mutex;
    std::condition_variable ready;
    bool done {};
    int status { 1 };
    uint32_t samples {};
    std::shared_ptr<void> buffer;
    std::vector<float> audio;
};
}

int MBRunScene(const MBBakeSceneOptions* o, void* writer) {
    rstd::log::EnvLogger logger;
    rstd::log::set_logger(logger);
    rstd::log::set_max_level(logger.filter());
    sr::SceneWallpaperConfig config;
    config.source_pkg_path = o->source; config.assets_dir = o->assets; config.cache_dir = o->cache;
    config.offline = true; config.random_seed = o->seed; config.fps = o->fps;
    config.speed = o->speed; config.volume = o->volume;
    config.spectrum_enabled = false; config.script_storage_snapshot = o->storage;
    config.position.x = o->position_x; config.position.y = o->position_y;
    config.fill_mode = std::string(o->fill) == "contain" ? sr::FillMode::ASPECTFIT :
        std::string(o->fill) == "stretch" ? sr::FillMode::STRETCH : sr::FillMode::ASPECTCROP;
    auto props = sr::ParseJson(o->properties, {.allow_comments = false});
    if (props.is_err()) return 1;
    auto value = props.unwrap();
    if (!value.is_object()) return 1;
    (*value.as_object())->iter().for_each([&](auto entry) {
        auto [key, property] = entry;
        config.user_properties.insert(::alloc::string::String::make(key->as_str()), property->clone());
    });
    sr::SceneWallpaper wallpaper;
    if (!wallpaper.init()) return 1;
    sr::RenderInitInfo info;
    info.scene_key = std::hash<std::string> {}(config.source_pkg_path);
    info.cache_dir = config.cache_dir; info.manual_frames = true; info.random_seed = o->seed;
    info.width = o->width; info.height = o->height; info.video_hwdec = "none";
    wallpaper.configure(std::move(config));
    wallpaper.initRenderer(std::move(info));
    if (!wallpaper.waitSceneReady(90000)) return MBShouldStop() ? 4 : 5;
    int result = 0;
    int64_t audio_offset = 0;
    if (o->warmup) MBWarmup(0, o->warmup);
    std::deque<std::shared_ptr<Completion>> pending;
    const uint32_t total = o->frames + o->warmup;
    for (uint32_t i = 0, submitted = 0; i < total; ++i) {
        if (MBShouldStop()) return 4;
        while (pending.size() < 2 && submitted < total) {
            auto job = std::make_shared<Completion>();
            if (submitted >= o->warmup) {
                job->buffer.reset(MBCreatePixelBuffer(writer), MBReleasePixelBuffer);
                if (!job->buffer) return 3;
            }
            auto tick = [&](uint32_t frame) { return std::llround(frame * 48000.0 * o->speed / o->fps); };
            job->samples = static_cast<uint32_t>(tick(submitted + 1) - tick(submitted));
            wallpaper.renderOfflineFrame(submitted * o->speed / o->fps, o->speed / o->fps, job->samples,
                [job](int status, std::vector<float> audio) {
                    std::lock_guard lock(job->mutex);
                    job->status = status;
                    job->audio = std::move(audio);
                    job->done = true;
                    job->ready.notify_one();
                }, job->buffer);
            pending.push_back(std::move(job));
            ++submitted;
        }
        auto completion = std::move(pending.front());
        pending.pop_front();
        const auto samples = completion->samples;
        std::unique_lock lock(completion->mutex);
        if (!completion->ready.wait_for(lock, std::chrono::seconds(60), [&]{ return completion->done; })) {
            result = 5; break;
        }
        if (completion->status) { result = completion->status; break; }
        lock.unlock();
        if (i < o->warmup) {
            if (i == 0 || (i + 1) % std::max(1u, o->fps / 4) == 0 || i + 1 == o->warmup)
                MBWarmup(i + 1, o->warmup);
            continue;
        }
        uint32_t frame = i - o->warmup;
        if (!MBWritePixelBuffer(writer, completion->buffer.get(), frame)) { result = 3; break; }
        uint32_t output_samples = 48000 / o->fps;
        std::vector<float> resampled(static_cast<size_t>(output_samples) * 2, 0.0f);
        if (samples && completion->audio.size() == samples * 2) {
            for (uint32_t s = 0; s < output_samples; ++s) {
                double pos = s * static_cast<double>(samples) / output_samples;
                uint32_t a = std::min(static_cast<uint32_t>(pos), samples - 1), b = std::min(a + 1, samples - 1);
                float mix = pos - a;
                for (uint32_t channel = 0; channel < 2; ++channel)
                    resampled[s * 2 + channel] = completion->audio[a * 2 + channel] * (1 - mix) + completion->audio[b * 2 + channel] * mix;
            }
        }
        if (!MBWriteAudio(writer, resampled.data(), output_samples, audio_offset)) { result = 3; break; }
        audio_offset += output_samples;
        if (frame == 0 || (frame + 1) % std::max(1u, o->fps / 4) == 0 || frame + 1 == o->frames)
            MBProgress(frame + 1, o->frames);
    }
    return result;
}
