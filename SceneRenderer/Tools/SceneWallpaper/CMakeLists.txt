if(APPLE)
    add_executable(SceneWallpaper WallpaperLauncher.cpp)
    target_link_libraries(SceneWallpaper PRIVATE MirageSceneSaver)
    target_compile_features(SceneWallpaper PRIVATE cxx_std_20)
    return()
endif()

if(NOT UNIX)
    return()
endif()

# Native desktop wallpaper host (Linux mirage-display protocol producer).

find_package(Vulkan REQUIRED)
find_package(PNG REQUIRED)

add_executable(SceneWallpaper
    WallpaperApp.cpp
    ControlChannel.cpp
    SceneSnapshot.cpp)

target_link_libraries(SceneWallpaper
    PRIVATE
        Vulkan::Vulkan
        SceneRenderer::Engine
        Threads::Threads
        PNG::PNG
        mirage_display_vulkan_static)

target_include_directories(SceneWallpaper
    PRIVATE
        ../../Sources/SceneRenderer/Host
        "${MIRAGE_DISPLAY_SOURCE_DIR}/include")

target_compile_definitions(SceneWallpaper PRIVATE SCENERENDERER_MIRAGE_DISPLAY=1)
target_compile_features(SceneWallpaper PRIVATE cxx_std_20)
set_target_properties(SceneWallpaper PROPERTIES CXX_SCAN_FOR_MODULES ON)

include(GNUInstallDirs)
install(TARGETS SceneWallpaper
        RUNTIME DESTINATION ${CMAKE_INSTALL_LIBEXECDIR}/miragewallpaper)
