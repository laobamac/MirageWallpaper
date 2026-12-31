#include "PreviewWindow.hpp"
#include <atomic>
#include <future>
#include <argparse/argparse.hpp>

#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <utility>
#include <xlocale.h>

import rstd.cppstd;
import rstd.log;
import sr.scene_wallpaper;
import sr.json;
import sr.utils;
import viewer.common;

using namespace std;

bool parseDouble(std::string_view text, double& out) {
    if (text.empty()) return false;
    std::string value_text(text);
    char*       parsed_end = nullptr;
    static locale_t c_locale = newlocale(LC_NUMERIC_MASK, "C", nullptr);
    errno = 0;
    const double value = c_locale != nullptr
                             ? strtod_l(value_text.c_str(), &parsed_end, c_locale)
                             : std::strtod(value_text.c_str(), &parsed_end);
    if (errno == ERANGE || parsed_end != value_text.data() + value_text.size() ||
        ! std::isfinite(value)) {
        return false;
    }
    out = value;
    return true;
}

std::optional<std::array<double, 2>> parseMousePosition(const std::string& value) {
    if (value.empty()) return std::nullopt;
    const auto comma = value.find(',');
    if (comma == std::string::npos) return std::nullopt;
    double x  = 0.0;
    double y  = 0.0;
    auto   xs = value.substr(0, comma);
    auto   ys = value.substr(comma + 1);
    if (! parseDouble(xs, x) || ! parseDouble(ys, y)) return std::nullopt;
    return std::array { std::clamp(x, 0.0, 1.0), std::clamp(y, 0.0, 1.0) };
}

const char* envValue(const char* primary) {
    const char* value = std::getenv(primary);
    if (value != nullptr && value[0] != '\0') return value;
    return nullptr;
}

bool envEnabled(const char* primary) {
    const char* value = envValue(primary);
    return value != nullptr && value[0] != '\0' && value[0] != '0';
}

int main(int argc, char** argv) {
    static rstd::log::EnvLogger _logger;
    rstd::log::set_logger(_logger);
    rstd::log::set_max_level(_logger.filter());

    argparse::ArgumentParser program("SceneViewer");
    viewer::setAndParseArg(program, argc, argv);
    auto [w_width, w_height] = program.get<viewer::Resolution>(viewer::OPT_RESOLUTION);

    const bool compile = envEnabled("SCENERENDERER_COMPILE_ONLY");
    const bool headless = compile || envEnabled("SCENERENDERER_HEADLESS");
    auto locked = parseMousePosition(program.get<std::string>(viewer::OPT_MOUSE_POS));
    std::atomic<bool> failed {};
    std::unique_ptr<viewer::Window> window;
    sr::SceneWallpaper wallpaper;
    if (!wallpaper.init()) return 1;

    sr::RenderInitInfo info;
    info.width = w_width;
    info.height = w_height;
    info.msaa_samples = program.get<uint32_t>(viewer::OPT_MSAA);
    info.manual_frames = headless;
    info.allow_on_demand = !headless;
    info.failure_callback = [&](std::string) {
        failed.store(true);
        if (!headless) viewer::Window::stop();
    };
    bool started = false;
    if (!headless) {
        window = std::make_unique<viewer::Window>(w_width, w_height, viewer::Input {
            .move = [&](double x, double y) { if (!locked) wallpaper.mouseInput(x, y); },
            .button = [&](int button, bool down) { wallpaper.mouseButton(button, down); },
            .enter = [&](bool entered) { if (!locked) wallpaper.mouseEnter(entered); },
            .resize = [&](uint32_t width, uint32_t height) {
                if (started) wallpaper.resizeOutput(width, height);
                else { info.width = width; info.height = height; }
            }
        });
        info.outputs = [layer = window->layer()](auto& outputs) { outputs.push_back({ layer }); };
    }

    sr::SceneWallpaperConfig config;
    config.assets_dir      = program.get<std::string>(viewer::ARG_ASSETS);
    config.source_pkg_path = program.get<std::string>(viewer::ARG_SCENE);
    config.graphviz        = program.get<bool>(viewer::OPT_GRAPHVIZ);
    config.fps             = static_cast<uint32_t>(program.get<int32_t>(viewer::OPT_FPS));

    std::string cache_path = program.get<std::string>(viewer::OPT_CACHE_PATH);
    if (cache_path.empty()) cache_path = sr::platform::GetCachePath("SceneRenderer");
    config.cache_dir = std::move(cache_path);

    info.cache_dir = config.cache_dir;
    if (headless) {
        config.offline = true;
        config.script_storage_snapshot = "{}";
        config.spectrum_enabled = false;
        config.muted = true;
    }
    if (auto up_path = program.get<std::string>(viewer::OPT_USER_PROPS); ! up_path.empty()) {
        std::ifstream is(up_path);
        if (! is) {
            std::cerr << "--user-properties: cannot open '" << up_path << "'\n";
            return 1;
        }
        std::stringstream ss;
        ss << is.rdbuf();
        auto parsed = sr::ParseJson(ss.str(), { .allow_comments = true });
        if (parsed.is_err()) {
            std::cerr << "--user-properties: '" << up_path << "' is not a JSON object\n";
            return 1;
        }
        auto value = parsed.unwrap();
        if (! value.is_object()) {
            std::cerr << "--user-properties: '" << up_path << "' is not a JSON object\n";
            return 1;
        }
        auto object = value.as_object();
        (*object)->iter().for_each([&](auto entry) {
            auto [key, property] = entry;
            config.user_properties.insert(
                ::alloc::string::String::make(key->as_str()), property->clone());
        });
    }

    if (locked) {
        wallpaper.mouseEnter(true);
        wallpaper.mouseInput((*locked)[0], (*locked)[1]);
    }
    const double step = 1.0 / std::clamp(config.fps, 5u, 240u);
    started = true;
    wallpaper.configure(std::move(config));
    wallpaper.initRenderer(std::move(info));
    if (!wallpaper.waitSceneReady(60000)) {
        std::cerr << "Scene preparation failed or timed out\n";
        return 1;
    }
    if (compile) return failed.load() ? 1 : 0;
    if (headless) {
        auto* at = envValue("SCENERENDERER_DUMP_FRAME_AT");
        const auto count = at ? std::max(1, std::atoi(at)) : 1;
        for (int i = 0; i < count; ++i) {
            auto done = std::make_shared<std::promise<int>>();
            auto result = done->get_future();
            wallpaper.renderOfflineFrame(i * step, step, std::lround(48000 * step),
                [done](int status, auto) { done->set_value(status); });
            if (result.wait_for(std::chrono::seconds(60)) != std::future_status::ready ||
                result.get() != 0) return 1;
        }
    } else window->run();
    return failed.load() ? 1 : 0;
}
