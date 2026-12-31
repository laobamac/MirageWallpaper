module;

module sr.timer;
import sr.core;
import rstd.cppstd;

using namespace sr;
using micros = std::chrono::microseconds;

FrameTimer::FrameTimer(std::function<void()> cb)
    : m_callback(cb), m_frame_busy_count(0), m_timer([this]() -> bool {
          i32 expected = 0;
          if (m_callback &&
              m_frame_busy_count.compare_exchange_strong(expected, 1,
                                                         std::memory_order_acq_rel)) {
              m_callback();
              return true;
          }
          return false;
      }) {
    SetRequiredFps(15);
}

FrameTimer::~FrameTimer() {};

u16 FrameTimer::RequiredFps() const { return m_req_fps; }

void FrameTimer::SetRequiredFps(u16 value) {
    if (value == 0) value = 1;
    m_req_fps             = value;
    m_timer.SetInterval(micros(1'000'000 / value));
}

void FrameTimer::FrameEnd() {
    m_frame_busy_count.store(0, std::memory_order_release);
    m_timer.NotifyReady();
}

void FrameTimer::SetCallback(const std::function<void()>& cb) {
    if (! Running()) m_callback = cb;
}
void FrameTimer::Run() { m_timer.Start(); }
void FrameTimer::Stop() { m_timer.Stop(); }
bool FrameTimer::Running() const { return m_timer.Running(); }
