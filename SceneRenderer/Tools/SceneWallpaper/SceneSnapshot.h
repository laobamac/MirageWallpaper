// SceneSnapshot — writes a still of the scene's live frame to a file.

#pragma once

#include <string>
#include <functional>

namespace mirage {

// Returns true when `path` was written (HEIC/JPEG on macOS, PNG on Linux).
bool WriteSceneSnapshot(const std::string& path, double timeout_seconds = 4.0,
                        std::function<void()> request_frame = {});

} // namespace mirage
