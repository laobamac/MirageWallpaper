export module wavsen.video;

import rstd.cppstd;
import rstd;

export namespace wavsen::video {

struct Error {
    std::string message;
};

struct Frame {
    std::shared_ptr<void> pixel_buffer;
    std::vector<std::uint8_t> data;
    std::uint32_t width {};
    std::uint32_t height {};
    double pts_seconds { -1.0 };
    double duration_seconds {};
    std::uint32_t colorspace {};
    std::uint32_t color_range {};
};

enum class NextFrame { Ok, Eof };

struct IInputStream {
    virtual ~IInputStream() = default;
    virtual int read(std::uint8_t* buf, int size) = 0;
    virtual std::int64_t seek(std::int64_t offset, int whence) = 0;
};

using InputStreamFactory = std::function<std::unique_ptr<IInputStream>()>;

class VideoDecoder {
public:
    static auto open_from_stream(InputStreamFactory, std::uint32_t width, std::uint32_t height,
                                 bool hardware)
        -> rstd::Result<std::unique_ptr<VideoDecoder>, Error>;

    ~VideoDecoder();
    VideoDecoder(const VideoDecoder&) = delete;
    VideoDecoder& operator=(const VideoDecoder&) = delete;

    auto next_frame(Frame& out, bool transfer = false)
        -> rstd::Result<NextFrame, Error>;
    auto seek(double seconds) -> rstd::Result<rstd::empty, Error>;
    auto duration() const -> std::optional<double>;
    double frame_duration_seconds() const { return frame_duration_seconds_; }
    struct State;

private:
    VideoDecoder() = default;

    static std::unique_ptr<VideoDecoder> build_internal(
        std::unique_ptr<IInputStream> input, std::uint32_t width, std::uint32_t height,
        void* device, Error* error);
    int next_frame_(Frame& out, bool transfer, Error* err);
    std::unique_ptr<State> st_;
    std::uint32_t target_w_ {};
    std::uint32_t target_h_ {};
    double frame_duration_seconds_ { 1.0 / 30.0 };
};
}
