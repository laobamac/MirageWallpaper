//
//  PreviewWindow.hpp
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

#pragma once

#include <cstdint>
#include <functional>
#include <memory>

namespace viewer {
struct Input {
    std::function<void(double, double)> move;
    std::function<void(int, bool)> button;
    std::function<void(bool)> enter;
    std::function<void(uint32_t, uint32_t)> resize;
};

class Window {
public:
    Window(uint32_t width, uint32_t height, Input input);
    ~Window();
    std::shared_ptr<void> layer() const;
    void run();
    static void stop();

private:
    struct Impl;
    std::unique_ptr<Impl> impl;
};
}
