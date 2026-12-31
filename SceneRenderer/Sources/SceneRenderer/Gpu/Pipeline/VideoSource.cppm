//
//  VideoSource.cppm
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

module;

#include "MetalDevice.hpp"
#include <cmath>
#include <condition_variable>
#include <mutex>
#include <thread>
#include <rstd/macro.hpp>

export module sr.video_source;

import sr.core;
import sr.types;
import sr.fs;
import rstd.log;
import rstd.cppstd;
import wavsen.video;

namespace sr::media {

class PkgRangedInputStream final : public wavsen::video::IInputStream {
    std::shared_ptr<fs::IBinaryStream> base;
    int64_t offset {}, length {}, cursor {};

public:
    PkgRangedInputStream(const std::shared_ptr<fs::IBinaryStream>& stream, int64_t start, int64_t size)
        : base(stream), offset(start), length(size) {}

    int read(uint8_t* bytes, int count) override {
        if (count <= 0 || cursor >= length) return 0;
        if (!base->SeekSet(offset + cursor)) return -1;
        auto n = base->Read(bytes, static_cast<size_t>(std::min<int64_t>(count, length - cursor)));
        cursor += static_cast<int64_t>(n);
        return static_cast<int>(n);
    }

    int64_t seek(int64_t delta, int whence) override {
        whence &= ~0x20000;
        if (whence == 0x10000) return length;
        if (whence < 0 || whence > 2) return -1;
        const auto origin = whence == 0 ? 0 : whence == 1 ? cursor : length;
        if (delta < -origin || delta > length - origin) return -1;
        return cursor = origin + delta;
    }
};

export class VideoSource {
    using Decoder = wavsen::video::VideoDecoder;
    using Frame = wavsen::video::Frame;
    using Next = wavsen::video::NextFrame;

    struct Request {
        uint64_t version {}, seek {};
        double time {};
        bool fallback {};
    };

    std::shared_ptr<VideoPlaybackState> playback;
    wavsen::video::InputStreamFactory factory;
    uint32_t width, height;
    bool hardware;
    std::unique_ptr<Decoder> decoder;
    std::shared_ptr<Frame> next;
    double last_pts { -1.0 };
    uint64_t applied_seek {};
    bool ended {}, transfer {};
    double last_duration {};
    std::mutex mutex;
    std::condition_variable changed;
    Request request;
    uint64_t completed {};
    std::shared_ptr<Frame> ready;
    std::optional<double> duration;
    bool stopped {}, failed {};
    std::thread thread;

    bool open() {
        auto result = Decoder::open_from_stream(factory, width, height, hardware);
        if (result.is_err()) {
            rstd_error("scene video: {}", std::move(result).unwrap_err().message);
            return false;
        }
        decoder = std::move(result).unwrap();
        auto length = decoder->duration();
        if (length && std::isfinite(*length) && *length > 0) {
            std::lock_guard lock(mutex);
            duration = length;
        }
        return true;
    }

    static double wrappedTime(double seconds, double length) {
        if (seconds < length - 1e-8) return seconds;
        const double position = std::fmod(seconds, length);
        return length - position < 1e-8 ? 0.0 : position;
    }

    static double presentationTime(double pts, double step) {
        const double nominal = std::round(pts / step) * step;
        const double rounded = std::round(nominal * 1000.0) / 1000.0;
        return std::abs(pts - rounded) < 1e-9 ? nominal : pts;
    }

    bool select(const Request& target, std::shared_ptr<Frame>& selected) {
        const double step = decoder->frame_duration_seconds();
        if (applied_seek != target.seek || transfer != target.fallback ||
            (last_pts >= 0 && target.time - last_pts > 1.0)) {
            if (decoder->seek(target.time).is_err()) return false;
            next.reset();
            last_pts = -1;
            applied_seek = target.seek;
            transfer = target.fallback;
            ended = false;
        }
        for (unsigned i = 0; !ended; ++i) {
            if ((i & 15u) == 15u) {
                std::lock_guard lock(mutex);
                if (request.seek != target.seek || stopped) return true;
            }
            if (!next) {
                auto frame = std::make_shared<Frame>();
                auto status = decoder->next_frame(*frame, transfer);
                if (status.is_err()) {
                    rstd_warn("scene video: {}", std::move(status).unwrap_err().message);
                    return false;
                }
                if (status.unwrap() == Next::Eof) {
                    if (last_pts < 0) return false;
                    ended = true;
                    std::lock_guard lock(mutex);
                    if (!duration || *duration <= last_pts) duration = last_pts + last_duration;
                    break;
                }
                if (!std::isfinite(frame->pts_seconds) || frame->pts_seconds < 0 ||
                    frame->pts_seconds <= last_pts)
                    frame->pts_seconds = last_pts < 0 ? 0 : last_pts + last_duration;
                const bool initial = last_pts < 0;
                last_pts = frame->pts_seconds;
                last_duration = std::isfinite(frame->duration_seconds) && frame->duration_seconds > 0 ?
                                frame->duration_seconds : step;
                frame->pts_seconds = presentationTime(last_pts, step);
                if (initial && frame->pts_seconds > target.time + 1e-6) {
                    selected = std::move(frame);
                    break;
                }
                next = std::move(frame);
            }
            if (next->pts_seconds > target.time + 1e-6) break;
            selected = std::move(next);
            if (selected->pts_seconds + 1e-6 >= target.time) break;
        }
        return true;
    }

    void decode() {
        bool ok = open();
        while (ok) {
            std::unique_lock lock(mutex);
            changed.wait(lock, [&] { return stopped || completed != request.version; });
            if (stopped) return;
            if (duration) request.time = wrappedTime(request.time, *duration);
            const auto target = request;
            lock.unlock();
            std::shared_ptr<Frame> result;
            ok = select(target, result);
            if (!ok && hardware) {
                decoder.reset();
                hardware = false;
                applied_seek = target.seek - 1;
                result.reset();
                ok = open() && select(target, result);
            }
            lock.lock();
            if (ok && request.seek == target.seek && request.fallback == target.fallback && result) {
                ready = std::move(result);
            }
            completed = target.version;
            changed.notify_all();
        }
        std::lock_guard lock(mutex);
        failed = true;
        changed.notify_all();
    }

    uint64_t playback_seek {}, displayed_seek {};
    bool first { true };
public:
    VideoSource(const ImageData& data, std::shared_ptr<VideoPlaybackState> control, bool use_hw)
        : playback(std::move(control)), width(data.width), height(data.height), hardware(use_hw) {
        auto base = std::static_pointer_cast<fs::IBinaryStream>(data.videoStream);
        if (!base || data.videoOffset < 0 || data.videoSize <= 0 ||
            data.videoOffset > base->Size() || data.videoSize > base->Size() - data.videoOffset) {
            failed = true;
            return;
        }
        factory = [base, offset = data.videoOffset, size = data.videoSize] {
            return std::make_unique<PkgRangedInputStream>(base, offset, size);
        };
        request.version = 1;
        thread = std::thread([this] { decode(); });
    }

    ~VideoSource() {
        {
            std::lock_guard lock(mutex);
            stopped = true;
            changed.notify_all();
        }
        if (thread.joinable()) thread.join();
    }

    void schedule(double delta) {
        const auto state = playback ? playback->Snapshot() : VideoPlaybackSnapshot {};
        std::lock_guard lock(mutex);
        const bool seeking = state.seek_sequence != playback_seek;
        double time = request.time;
        if (seeking) {
            playback_seek = state.seek_sequence;
            time = state.seek_seconds;
        } else if (state.playing && !first && delta > 0) {
            time += delta * state.rate;
        }
        if (!std::isfinite(time)) time = 0;
        const double position = duration ? wrappedTime(time, *duration) : time;
        if (position != time || seeking) {
            ++request.seek;
            ready.reset();
        } else if (position == request.time) return;
        request.time = position;
        ++request.version;
        changed.notify_one();
    }

    bool receive(bool manual, std::shared_ptr<Frame>& result) {
        std::unique_lock lock(mutex);
        if (manual || first || request.seek != displayed_seek) {
            if (!changed.wait_for(lock, std::chrono::seconds(manual ? 20 : 3), [&] {
                return completed == request.version || failed;
            })) return false;
        }
        if (failed || ((first || request.seek != displayed_seek) && !ready)) return false;
        first = false;
        displayed_seek = request.seek;
        if (playback) playback->PublishTime(request.time, duration);
        result = std::move(ready);
        return true;
    }

    bool prepare(bool manual, const mirage::metal::Image& target,
                 std::vector<mirage::metal::Video>& videos,
                 std::vector<std::shared_ptr<Frame>>& frames) {
        auto& frame = frames.emplace_back();
        if (!receive(manual, frame)) return false;
        if (!frame) return true;
        auto& video = videos.emplace_back();
        video.output = target;
        setVideo(video, *frame);
        if (frame->pixel_buffer) {
            video.fallback = [this, &frames](mirage::metal::Video& software) {
                auto& decoded = frames.emplace_back();
                if (!fallback(decoded)) return false;
                setVideo(software, *decoded);
                return true;
            };
        }
        return true;
    }

private:
    static void setVideo(mirage::metal::Video& video, const Frame& frame) {
        video.pixel_buffer = frame.pixel_buffer;
        video.planes = frame.data;
        video.width = frame.width;
        video.height = frame.height;
        video.space = frame.colorspace;
        video.range = frame.color_range;
    }

    bool fallback(std::shared_ptr<Frame>& result) {
        {
            std::lock_guard lock(mutex);
            if (request.fallback) return false;
            request.fallback = true;
            ready.reset();
            ++request.seek;
            ++request.version;
            changed.notify_one();
        }
        return receive(false, result) && result && !result->data.empty();
    }
};
}
