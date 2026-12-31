#pragma once

#include <cstdint>
#include <functional>
#include <string>

namespace mirage {

using SnapshotCallback = std::function<void(const uint8_t*, uint32_t, uint32_t)>;
bool WriteSceneSnapshot(const std::string& path, double timeout_seconds,
                        std::function<void(SnapshotCallback)> request);

}
