add_library(viewer-common STATIC)
target_sources(viewer-common
    PUBLIC FILE_SET cxx_modules TYPE CXX_MODULES FILES
        Common.cppm
        Arg.cppm)
target_sources(viewer-common PRIVATE Common.cpp)
target_include_directories(viewer-common PUBLIC .)
target_link_libraries(viewer-common PUBLIC argparse::argparse rstd.cppstd)
target_compile_features(viewer-common PUBLIC cxx_std_20)
set_target_properties(viewer-common PROPERTIES
    POSITION_INDEPENDENT_CODE ON
    CXX_SCAN_FOR_MODULES ON)

add_executable(SceneViewer PreviewApp.cpp PreviewWindow.mm)
set_source_files_properties(PreviewWindow.mm PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
target_link_libraries(SceneViewer PRIVATE viewer-common SceneRenderer::Engine
    "-framework Cocoa" "-framework Metal" "-framework QuartzCore")
set_target_properties(SceneViewer PROPERTIES CXX_SCAN_FOR_MODULES ON)
