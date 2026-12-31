module wavsen.video;

import rstd.cppstd;
import rstd;
import rstd.log;
import avutil;
import avcodec;
import avformat;
import swscale;

namespace wavsen::video {

namespace {

struct FmtCtxDeleter {
    void operator()(AVFormatContext* p) const noexcept {
        if (p) avformat_close_input(&p);
    }
};
struct CodecCtxDeleter {
    void operator()(AVCodecContext* p) const noexcept {
        if (p) avcodec_free_context(&p);
    }
};
struct FrameDeleter {
    void operator()(AVFrame* p) const noexcept {
        if (p) av_frame_free(&p);
    }
};
struct PacketDeleter {
    void operator()(AVPacket* p) const noexcept {
        if (p) av_packet_free(&p);
    }
};
struct SwsDeleter {
    void operator()(SwsContext* p) const noexcept {
        if (p) sws_freeContext(p);
    }
};
struct BufRefDeleter {
    void operator()(AVBufferRef* p) const noexcept {
        if (p) av_buffer_unref(&p);
    }
};

using FmtCtxPtr   = std::unique_ptr<AVFormatContext, FmtCtxDeleter>;
using CodecCtxPtr = std::unique_ptr<AVCodecContext, CodecCtxDeleter>;
using FramePtr    = std::unique_ptr<AVFrame, FrameDeleter>;
using PacketPtr   = std::unique_ptr<AVPacket, PacketDeleter>;
using SwsPtr      = std::unique_ptr<SwsContext, SwsDeleter>;
using BufRefPtr   = std::unique_ptr<AVBufferRef, BufRefDeleter>;

bool fail(Error* err, std::string m);
std::string av_err_str(int rc);

uint32_t map_colorspace(int cs) {
    switch (cs) {
    case AVCOL_SPC_BT709:        return 0;
    case AVCOL_SPC_BT470BG:      // PAL / BT.601 625
    case AVCOL_SPC_SMPTE170M:    return 1;
    case AVCOL_SPC_BT2020_NCL:   return 2;
    case AVCOL_SPC_BT2020_CL:    return 2;
    default:                     return 0;
    }
}
uint32_t map_range(int r) {
    return (r == AVCOL_RANGE_JPEG) ? 1u : 0u;
}

AVPixelFormat get_format_prefer_videotoolbox(AVCodecContext* cctx,
                                             const AVPixelFormat* fmts) {
    for (const AVPixelFormat* p = fmts; *p != AV_PIX_FMT_NONE; ++p) {
        if (*p == AV_PIX_FMT_VIDEOTOOLBOX) return AV_PIX_FMT_VIDEOTOOLBOX;
    }
    return avcodec_default_get_format(cctx, fmts);
}

AVBufferRef* make_videotoolbox_hwdevice(Error* err) {
    AVBufferRef* hwd = nullptr;
    int rc = av_hwdevice_ctx_create(&hwd, AV_HWDEVICE_TYPE_VIDEOTOOLBOX,
                                    nullptr, nullptr, 0);
    if (rc < 0 || !hwd) {
        fail(err, "av_hwdevice_ctx_create(VIDEOTOOLBOX): " + av_err_str(rc));
        if (hwd) av_buffer_unref(&hwd);
        return nullptr;
    }
    return hwd;
}
bool fail(Error* err, std::string m) {
    if (err) err->message = std::move(m);
    return false;
}

std::string av_err_str(int rc) {
    char buf[AV_ERROR_MAX_STRING_SIZE] = {};
    av_strerror(rc, buf, sizeof(buf));
    return std::string(buf);
}

double rational_to_double(AVRational r) {
    if (r.num <= 0 || r.den <= 0) return 0.0;
    return static_cast<double>(r.num) / static_cast<double>(r.den);
}

double frame_duration_from_stream(const AVStream* st) {
    if (!st) return 1.0 / 30.0;
    double fps = rational_to_double(st->avg_frame_rate);
    if (fps <= 0.0 || fps > 240.0) fps = rational_to_double(st->r_frame_rate);
    if (fps <= 0.0 || fps > 240.0) return 1.0 / 30.0;
    return 1.0 / fps;
}

} // namespace

struct VideoDecoder::State {
    /* Custom-IO source (open_from_stream path). Declared first so it
     * outlives every libav object that holds avio_ctx — the destructor
     * resets `fmt` and frees `avio_ctx` explicitly before the implicit
     * member destructors run, then `input_stream` is destroyed last as
     * the implicit destructions unwind in reverse declaration order. */
    std::unique_ptr<IInputStream> input_stream;
    AVIOContext*                  avio_ctx { nullptr };

    FmtCtxPtr     fmt;
    CodecCtxPtr   cctx;
    PacketPtr     pkt;
    FramePtr      src_frame;
    FramePtr      sw_frame;
    SwsPtr        sws;
    /* Hwdevice context owned by the codec when present. Best-effort: a
     * NULL `hwd` here just means we run sw decode. */
    BufRefPtr     hwd;
    AVPixelFormat sws_src_fmt { AV_PIX_FMT_NONE };
    int           sws_src_w   { 0 };
    int           sws_src_h   { 0 };
    int           video_idx   { -1 };
    AVRational    stream_tb   { 0, 1 };
    bool          flushing    { false };

    ~State() {
        /* Tear down libavformat first so it stops invoking our avio
         * callbacks. Then free the avio buffer + context. input_stream
         * is released last (implicit destruction) — it's still alive
         * here in case avformat_close_input touches pb. */
        fmt.reset();
        if (avio_ctx) {
            std::uint8_t* buf = avio_ctx->buffer;
            avio_context_free(&avio_ctx);
            if (buf) av_free(buf);
        }
    }
};

namespace {

bool ensure_sws(VideoDecoder::State& st, int src_w, int src_h, AVPixelFormat src_fmt,
                uint32_t target_w, uint32_t target_h, int flags) {
    if (st.sws && st.sws_src_w == src_w && st.sws_src_h == src_h
        && st.sws_src_fmt == src_fmt) {
        return true;
    }
    st.sws.reset(sws_getContext(src_w, src_h, src_fmt,
                                static_cast<int>(target_w),
                                static_cast<int>(target_h),
                                AV_PIX_FMT_NV12,
                                flags, nullptr, nullptr, nullptr));
    if (!st.sws) return false;
    st.sws_src_w = src_w;
    st.sws_src_h = src_h;
    st.sws_src_fmt = src_fmt;
    return true;
}

bool transfer_hw_frame_if_needed(VideoDecoder::State& st, AVFrame*& feed, Error* err) {
    if (feed->format != AV_PIX_FMT_VIDEOTOOLBOX) return true;
    if (!st.sw_frame) st.sw_frame.reset(av_frame_alloc());
    if (!st.sw_frame) {
        fail(err, "av_frame_alloc(sw_frame) failed");
        return false;
    }
    av_frame_unref(st.sw_frame.get());
    int trc = av_hwframe_transfer_data(st.sw_frame.get(), feed, 0);
    if (trc < 0) {
        fail(err, "av_hwframe_transfer_data: " + av_err_str(trc));
        av_frame_unref(st.src_frame.get());
        return false;
    }

    st.sw_frame->pts                   = feed->pts;
    st.sw_frame->best_effort_timestamp = feed->best_effort_timestamp;
    feed = st.sw_frame.get();
    return true;
}

bool copy_nv12_same_size(const AVFrame* feed, uint32_t target_w, uint32_t target_h,
                         Frame& out) {
    if (!feed || feed->format != AV_PIX_FMT_NV12) return false;
    if (feed->width != static_cast<int>(target_w) ||
        feed->height != static_cast<int>(target_h)) {
        return false;
    }
    if (!feed->data[0] || !feed->data[1]) return false;
    if (feed->linesize[0] < static_cast<int>(target_w) ||
        feed->linesize[1] < static_cast<int>(target_w)) {
        return false;
    }

    auto* y_dst  = out.data.data();
    auto* uv_dst = out.data.data() + size_t(target_w) * target_h;
    const size_t y_pitch  = target_w;
    const size_t uv_pitch = target_w;
    for (uint32_t row = 0; row < target_h; ++row) {
        std::memcpy(y_dst + size_t(row) * y_pitch,
                    feed->data[0] + size_t(row) * feed->linesize[0],
                    y_pitch);
    }
    for (uint32_t row = 0; row < target_h / 2; ++row) {
        std::memcpy(uv_dst + size_t(row) * uv_pitch,
                    feed->data[1] + size_t(row) * feed->linesize[1],
                    uv_pitch);
    }
    return true;
}

} // namespace

namespace {
int avio_read_shim(void* opaque, uint8_t* buf, int buf_size) {
    auto* s = static_cast<IInputStream*>(opaque);
    int n = s->read(buf, buf_size);
    if (n == 0) return AVERROR_EOF;
    if (n < 0)  return AVERROR(rstd::sys::libc::EIO);
    return n;
}
int64_t avio_seek_shim(void* opaque, int64_t offset, int whence) {
    auto* s = static_cast<IInputStream*>(opaque);
    return s->seek(offset, whence);
}
} // namespace

VideoDecoder::~VideoDecoder() = default;

auto VideoDecoder::open_from_stream(InputStreamFactory factory, uint32_t width, uint32_t height,
                                    bool hardware)
    -> rstd::Result<std::unique_ptr<VideoDecoder>, Error> {
    if (!factory || !width || !height || width > 16384 || height > 16384)
        return rstd::Err(Error { "invalid scene video source" });
    Error error;
    if (hardware) {
        auto input = factory();
        if (auto* device = make_videotoolbox_hwdevice(&error)) {
            if (auto decoder = build_internal(std::move(input), width, height, device, &error))
                return rstd::Ok(std::move(decoder));
        }
        rstd::log::info("VideoToolbox: {}, using software decoding", error.message);
    }
    auto decoder = build_internal(factory(), width, height, nullptr, &error);
    if (!decoder) return rstd::Err(std::move(error));
    return rstd::Ok(std::move(decoder));
}

std::unique_ptr<VideoDecoder> VideoDecoder::build_internal(
    std::unique_ptr<IInputStream> input, uint32_t target_w, uint32_t target_h,
    void* device, Error* err) {
    auto self = std::unique_ptr<VideoDecoder>(new VideoDecoder());
    self->target_w_ = (target_w + 1u) & ~1u;
    self->target_h_ = (target_h + 1u) & ~1u;
    self->st_ = std::make_unique<State>();
    self->st_->hwd.reset(static_cast<AVBufferRef*>(device));
    if (!input) {
        fail(err, "empty video stream");
        return nullptr;
    }
    AVFormatContext* raw_fmt = nullptr;
    {
        self->st_->input_stream = std::move(input);
        constexpr int kAvioBuf = 4096;
        auto* avio_buf = static_cast<unsigned char*>(av_malloc(kAvioBuf));
        if (!avio_buf) {
            fail(err, "av_malloc(avio buffer) failed");
            return nullptr;
        }
        self->st_->avio_ctx = avio_alloc_context(
            avio_buf, kAvioBuf, /*write_flag=*/0,
            /*opaque=*/self->st_->input_stream.get(),
            &avio_read_shim, /*write_packet=*/nullptr, &avio_seek_shim);
        if (!self->st_->avio_ctx) {
            av_free(avio_buf);
            fail(err, "avio_alloc_context failed");
            return nullptr;
        }
        raw_fmt = avformat_alloc_context();
        if (!raw_fmt) {
            fail(err, "avformat_alloc_context failed");
            return nullptr;
        }
        raw_fmt->pb    = self->st_->avio_ctx;
        raw_fmt->flags |= AVFMT_FLAG_CUSTOM_IO;
        if (int rc = avformat_open_input(&raw_fmt, nullptr, nullptr, nullptr);
            rc < 0) {
            /* On failure avformat_open_input frees raw_fmt for us, but
             * leaves avio_ctx alone — State's destructor will free it. */
            fail(err, "avformat_open_input(stream): " + av_err_str(rc));
            return nullptr;
        }
    }
    self->st_->fmt.reset(raw_fmt);

    if (int rc = avformat_find_stream_info(self->st_->fmt.get(), nullptr); rc < 0) {
        fail(err, "avformat_find_stream_info: " + av_err_str(rc));
        return nullptr;
    }

    int idx = av_find_best_stream(self->st_->fmt.get(),
                                  AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
    if (idx < 0) { fail(err, "no video stream in file"); return nullptr; }
    self->st_->video_idx = idx;
    AVStream*           st  = self->st_->fmt->streams[idx];
    AVCodecParameters*  par = st->codecpar;
    self->st_->stream_tb = st->time_base;
    self->frame_duration_seconds_ = frame_duration_from_stream(st);

    /* FFmpeg's native `av1` decoder has no software path — it's a
     * parser + hwaccel dispatcher and returns ENOSYS on send_packet when
     * no hardware accelerator picked up the stream. Prefer libdav1d for
     * the pure-sw case so disabling hwdec actually works on AV1. */
    const AVCodec* dec = nullptr;
    if (par->codec_id == AV_CODEC_ID_AV1 && !device) {
        dec = avcodec_find_decoder_by_name("libdav1d");
    }
    if (!dec) dec = avcodec_find_decoder(par->codec_id);
    if (!dec) {
        fail(err, std::string("no decoder for codec ") + avcodec_get_name(par->codec_id));
        return nullptr;
    }
    self->st_->cctx.reset(avcodec_alloc_context3(dec));
    if (!self->st_->cctx) { fail(err, "avcodec_alloc_context3 failed"); return nullptr; }
    if (int rc = avcodec_parameters_to_context(self->st_->cctx.get(), par); rc < 0) {
        fail(err, "avcodec_parameters_to_context: " + av_err_str(rc));
        return nullptr;
    }

    if (device) {
        self->st_->cctx->hw_device_ctx = av_buffer_ref(self->st_->hwd.get());
        if (!self->st_->cctx->hw_device_ctx) {
            fail(err, "unable to retain VideoToolbox device");
            return nullptr;
        }
        self->st_->cctx->get_format = get_format_prefer_videotoolbox;
    }
    if (int rc = avcodec_open2(self->st_->cctx.get(), dec, nullptr); rc < 0) {
        fail(err, "avcodec_open2: " + av_err_str(rc));
        return nullptr;
    }

    self->st_->pkt.reset(av_packet_alloc());
    self->st_->src_frame.reset(av_frame_alloc());
    if (!self->st_->pkt || !self->st_->src_frame) {
        fail(err, "av_packet_alloc / av_frame_alloc failed");
        return nullptr;
    }

    return self;
}

int VideoDecoder::next_frame_(Frame& out, bool transfer, Error* err) {
    auto& st = *st_;
    out.pixel_buffer.reset();
    while (true) {
        int rc = avcodec_receive_frame(st.cctx.get(), st.src_frame.get());
        if (rc == 0) {
            auto* feed = st.src_frame.get();
            const auto timestamp = feed->best_effort_timestamp != AV_NOPTS_VALUE ?
                                    feed->best_effort_timestamp : feed->pts;
            const auto start = st.fmt->streams[st.video_idx]->start_time;
            out.pts_seconds = timestamp == AV_NOPTS_VALUE ? -1.0 :
                (static_cast<double>(timestamp) - (start == AV_NOPTS_VALUE ? 0.0 : static_cast<double>(start))) *
                    ffi::av_q2d(st.stream_tb);
            out.colorspace = map_colorspace(feed->colorspace);
            out.color_range = map_range(feed->color_range);
            out.duration_seconds = feed->duration > 0 ? feed->duration * ffi::av_q2d(st.stream_tb) : 0.0;
            if (feed->format == AV_PIX_FMT_VIDEOTOOLBOX && feed->data[3] && !transfer) {
                std::shared_ptr<AVFrame> retained(av_frame_clone(feed), FrameDeleter {});
                if (retained) {
                    out.pixel_buffer = std::shared_ptr<void>(retained, retained->data[3]);
                    out.width = feed->width;
                    out.height = feed->height;
                    av_frame_unref(feed);
                    return 0;
                }
            }
            out.width = target_w_;
            out.height = target_h_;
            out.data.resize(size_t(target_w_) * target_h_ * 3 / 2);
            if (!transfer_hw_frame_if_needed(st, feed, err)) return -1;
            const auto src_fmt = static_cast<AVPixelFormat>(feed->format);
            const int  src_w   = feed->width;
            const int  src_h   = feed->height;
            if (src_w <= 0 || src_h <= 0 || src_fmt == AV_PIX_FMT_NONE) {
                fail(err, "decoded frame has invalid dimensions/format");
                return -1;
            }
            if (!copy_nv12_same_size(feed, target_w_, target_h_, out)) {
                if (!ensure_sws(st, src_w, src_h, src_fmt, target_w_, target_h_,
                                SWS_BILINEAR)) {
                    fail(err, std::string("sws_getContext failed (src=") +
                              av_get_pix_fmt_name(src_fmt) + ")");
                    return -1;
                }
                uint8_t* y_dst  = out.data.data();
                uint8_t* uv_dst = out.data.data() + size_t(target_w_) * target_h_;
                uint8_t* dst_planes[4]  = { y_dst, uv_dst, nullptr, nullptr };
                int      dst_strides[4] = {
                    static_cast<int>(target_w_),
                    static_cast<int>(target_w_),  /* NV12 UV pitch == width */
                    0,
                    0,
                };
                int scaled = sws_scale(st.sws.get(),
                                       feed->data, feed->linesize,
                                       0, src_h, dst_planes, dst_strides);
                if (scaled <= 0) {
                    fail(err, "sws_scale produced no rows");
                    return -1;
                }
            }
            av_frame_unref(st.src_frame.get());
            if (st.sw_frame) av_frame_unref(st.sw_frame.get());
            return 0;
        }
        if (rc == AVERROR_EOF) return 1;
        if (rc != AVERROR(rstd::sys::libc::EAGAIN)) {
            fail(err, "avcodec_receive_frame: " + av_err_str(rc));
            return -1;
        }

        if (st.flushing) return 1;

        rc = av_read_frame(st.fmt.get(), st.pkt.get());
        if (rc == AVERROR_EOF) {
            avcodec_send_packet(st.cctx.get(), nullptr);
            st.flushing = true;
            continue;
        }
        if (rc < 0) {
            fail(err, "av_read_frame: " + av_err_str(rc));
            return -1;
        }
        if (st.pkt->stream_index != st.video_idx) {
            av_packet_unref(st.pkt.get());
            continue;
        }
        rc = avcodec_send_packet(st.cctx.get(), st.pkt.get());
        av_packet_unref(st.pkt.get());
        if (rc < 0 && rc != AVERROR(rstd::sys::libc::EAGAIN)) {
            fail(err, "avcodec_send_packet: " + av_err_str(rc));
            return -1;
        }
    }
}

auto VideoDecoder::next_frame(Frame& out, bool transfer) -> rstd::Result<NextFrame, Error> {
    Error err;
    int   rc = next_frame_(out, transfer, &err);
    if (rc < 0) return rstd::Err(std::move(err));
    if (rc == 1) return rstd::Ok(NextFrame::Eof);
    return rstd::Ok(NextFrame::Ok);
}

auto VideoDecoder::seek(double seconds) -> rstd::Result<rstd::empty, Error> {
    if (! std::isfinite(seconds) || seconds < 0.0) {
        return rstd::Err(Error { "seek time must be finite and non-negative" });
    }

    State& st = *st_;
    if (const auto limit = duration()) seconds = std::min(seconds, *limit);
    const double time_base = ffi::av_q2d(st.stream_tb);
    if (time_base <= 0.0) {
        return rstd::Err(Error { "video stream has an invalid time base" });
    }
    const auto start = st.fmt->streams[st.video_idx]->start_time;
    const auto value = seconds / time_base + (start == AV_NOPTS_VALUE ? 0.0 : static_cast<double>(start));
    if (value >= static_cast<double>(std::numeric_limits<std::int64_t>::max()))
        return rstd::Err(Error { "video timestamp out of range" });
    const auto timestamp = static_cast<std::int64_t>(value);
    const int  rc = av_seek_frame(st.fmt.get(), st.video_idx, timestamp, AVSEEK_FLAG_BACKWARD);
    if (rc < 0) {
        return rstd::Err(Error { "av_seek_frame: " + av_err_str(rc) });
    }

    avcodec_flush_buffers(st.cctx.get());
    av_packet_unref(st.pkt.get());
    av_frame_unref(st.src_frame.get());
    if (st.sw_frame) av_frame_unref(st.sw_frame.get());
    st.flushing = false;
    return rstd::Ok(rstd::empty {});
}

auto VideoDecoder::duration() const -> std::optional<double> {
    const State& st = *st_;
    if (st.fmt->duration > 0) {
        return static_cast<double>(st.fmt->duration) / AV_TIME_BASE;
    }
    const auto* stream = st.fmt->streams[st.video_idx];
    if (stream->duration <= 0) return std::nullopt;
    return static_cast<double>(stream->duration) * ffi::av_q2d(stream->time_base);
}

} // namespace wavsen::video
