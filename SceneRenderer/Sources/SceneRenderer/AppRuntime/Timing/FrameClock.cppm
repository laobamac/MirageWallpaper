module;

export module sr.timer:frame_timer;
import sr.core;
import rstd.cppstd;

import :thread_timer;

export namespace sr
{

class FrameTimer : NoCopy, NoMove {
public:
    FrameTimer(std::function<void()> callback = {});
    ~FrameTimer();

    void SetCallback(const std::function<void()>&);

    void Run();
    void Stop();

    u16    RequiredFps() const;
    bool   Running() const;

    void SetRequiredFps(u16);

    void FrameEnd();

private:
    std::function<void()> m_callback;
    u16 m_req_fps {};
    std::atomic<i32> m_frame_busy_count;
    ThreadTimer m_timer;
};

} // namespace sr
