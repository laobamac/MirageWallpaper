//
//  SceneProjection.cpp
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

module;
#include <cmath>

module sr.render;
import sr.core;
import sr.types;
import rstd.log;
import rstd.cppstd;
import sr.utils;
import sr.scene;
import sr.spec_texs;
import sr.text;
import eigen;

import sr.rgraph;

using namespace sr::render;

std::array<sr::i32, 2> sr::render::ProjectedLayerPhysicalExtent(
    sr::Scene& scene, sr::SceneNode& node, unsigned width, unsigned height) {
    if (width == 0 || height == 0 || scene.activeCamera == nullptr) return { 1, 1 };

    node.UpdateTrans();
    const Eigen::Matrix4d transform =
        scene.activeCamera->GetViewProjectionMatrix() * node.ModelTrans() *
        node.GeometryTransform();
    const Eigen::Vector2f size = node.Size();
    const double          half_width = std::abs(static_cast<double>(size.x())) * 0.5;
    const double          half_height = std::abs(static_cast<double>(size.y())) * 0.5;
    const std::array<Eigen::Vector4d, 4> corners {
        Eigen::Vector4d { -half_width, -half_height, 0.0, 1.0 },
        Eigen::Vector4d { half_width, -half_height, 0.0, 1.0 },
        Eigen::Vector4d { half_width, half_height, 0.0, 1.0 },
        Eigen::Vector4d { -half_width, half_height, 0.0, 1.0 },
    };

    double min_x = std::numeric_limits<double>::infinity();
    double min_y = std::numeric_limits<double>::infinity();
    double max_x = -std::numeric_limits<double>::infinity();
    double max_y = -std::numeric_limits<double>::infinity();
    for (const auto& corner : corners) {
        const Eigen::Vector4d projected = transform * corner;
        if (! projected.allFinite() || std::abs(projected.w()) < 1e-12) continue;
        const double x = (projected.x() / projected.w() * 0.5 + 0.5) * width;
        const double y = (projected.y() / projected.w() * 0.5 + 0.5) * height;
        min_x          = std::min(min_x, x);
        min_y          = std::min(min_y, y);
        max_x          = std::max(max_x, x);
        max_y          = std::max(max_y, y);
    }

    const auto extent = [](double min_value, double max_value) {
        if (! std::isfinite(min_value) || ! std::isfinite(max_value)) return sr::i32 { 1 };
        const double value = std::ceil(max_value) - std::floor(min_value);
        return static_cast<sr::i32>(std::clamp(
            value, 1.0, static_cast<double>(std::numeric_limits<sr::i32>::max())));
    };
    return { extent(min_x, max_x), extent(min_y, max_y) };
}

void sr::render::UpdateCameraFillModeForExtent(sr::Scene& scene, sr::FillMode fillmode,
                                               unsigned width, unsigned height) {
    using namespace sr;
    if (width == 0 || height == 0) return;
    const auto projection_extent = scene.OrthographicProjectionExtent();
    double     sw = projection_extent[0], sh = projection_extent[1];
    double fboAspect = width / (double)height, sAspect = sw / sh;
    auto&  gCam    = *scene.cameras.at("global");
    auto&  gPerCam = *scene.cameras.at("global_perspective");
    // assum cam
    switch (fillmode) {
    case FillMode::STRETCH:
        gCam.SetWidth(sw);
        gCam.SetHeight(sh);
        gPerCam.SetAspect(sAspect);
        if (scene.UsesSyntheticPerspectiveCamera() && ! gPerCam.IsLookAt())
            gPerCam.SetFov(algorism::CalculatePersperctiveFov(1000.0f, gCam.Height()));
        break;
    case FillMode::ASPECTFIT:
        if (fboAspect < sAspect) {
            // scale height
            gCam.SetWidth(sw);
            gCam.SetHeight(sw / fboAspect);
        } else {
            gCam.SetWidth(sh * fboAspect);
            gCam.SetHeight(sh);
        }
        gPerCam.SetAspect(fboAspect);
        if (scene.UsesSyntheticPerspectiveCamera() && ! gPerCam.IsLookAt())
            gPerCam.SetFov(algorism::CalculatePersperctiveFov(1000.0f, gCam.Height()));
        break;
    case FillMode::ASPECTCROP:
    default:
        if (fboAspect > sAspect) {
            // scale height
            gCam.SetWidth(sw);
            gCam.SetHeight(sw / fboAspect);
        } else {
            gCam.SetWidth(sh * fboAspect);
            gCam.SetHeight(sh);
        }
        gPerCam.SetAspect(fboAspect);
        if (scene.UsesSyntheticPerspectiveCamera() && ! gPerCam.IsLookAt())
            gPerCam.SetFov(algorism::CalculatePersperctiveFov(1000.0f, gCam.Height()));
        break;
    }
    gCam.Update();
    gPerCam.Update();
    scene.UpdateLinkedCamera("global");
    scene.CaptureCameraPathViewports();
    scene.TickCameraPaths();
}

std::array<bool, 2> sr::render::UpdateCameraPositionForExtent(
    sr::Scene& scene, sr::FillMode fillmode, WallpaperPosition position,
    unsigned width, unsigned height) {
    position = position.Normalized();
    const auto extent = scene.OrthographicProjectionExtent();
    double overflow_x = 0.0, overflow_y = 0.0;
    if (fillmode == FillMode::ASPECTCROP && width > 0 && height > 0 &&
        std::isfinite(extent[0]) && std::isfinite(extent[1]) && extent[0] > 0 && extent[1] > 0) {
        const double source_aspect = extent[0] / extent[1];
        const double target_aspect = static_cast<double>(width) / height;
        overflow_x = std::max(0.0, source_aspect / target_aspect - 1.0);
        if (scene.UsesSyntheticPerspectiveCamera())
            overflow_y = std::max(0.0, target_aspect / source_aspect - 1.0);
    }
    const double x = (1.0 - 2.0 * position.x) * overflow_x;
    const double y = (2.0 * position.y - 1.0) * overflow_y;
    for (const auto* name : { "global", "global_perspective" }) {
        auto it = scene.cameras.find(name);
        if (it == scene.cameras.end() || !it->second) continue;
        it->second->SetProjectionOffset(x, y);
        it->second->Update();
        scene.UpdateLinkedCamera(name);
    }
    return { overflow_x > 0.000001, overflow_y > 0.000001 };
}
