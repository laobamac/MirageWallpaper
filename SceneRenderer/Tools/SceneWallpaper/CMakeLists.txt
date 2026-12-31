if(NOT APPLE)
    return()
endif()

add_executable(SceneWallpaper WallpaperLauncher.cpp)
target_link_libraries(SceneWallpaper PRIVATE MirageSceneSaver)
target_compile_features(SceneWallpaper PRIVATE cxx_std_20)

add_executable(SceneWallpaperMetal WallpaperLauncher.cpp)
target_link_libraries(SceneWallpaperMetal PRIVATE MirageSceneMetal)
target_compile_features(SceneWallpaperMetal PRIVATE cxx_std_20)
