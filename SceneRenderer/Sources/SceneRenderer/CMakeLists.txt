include_directories(.)

if(SCENERENDERER_BUILD_ENGINE)

find_package(Threads REQUIRED)
find_package(Freetype REQUIRED)
pkg_check_modules(FONTCONFIG REQUIRED IMPORTED_TARGET fontconfig)

include(TestBigEndian)
test_big_endian(ENDIAN)
if(ENDIAN)
  add_compile_definitions(SCENERENDERER_BIG_ENDIAN)
endif()

set(warn_opts
    -Wall -Wextra -Wpedantic -Wconversion -Wsign-conversion -Wno-unused-variable
    CACHE INTERNAL "")

add_subdirectory(Kernel)
add_subdirectory(Gpu/Shader)
add_subdirectory(Gpu/Metal)
add_library(SceneRendererVideo STATIC)
target_sources(SceneRendererVideo PUBLIC FILE_SET cxx_modules TYPE CXX_MODULES FILES Gpu/Pipeline/VideoSource.cppm)
target_link_libraries(SceneRendererVideo PUBLIC SceneRendererCore SceneRendererTypes wavsen::video)
target_include_directories(SceneRendererVideo PRIVATE Kernel/Support/include Gpu/Metal)
set_target_properties(SceneRendererVideo PROPERTIES POSITION_INDEPENDENT_CODE ON CXX_SCAN_FOR_MODULES ON)
add_subdirectory(Gpu/Vulkan)
add_subdirectory(Assembly)

# ---------------------------------------------------------------------------
# SceneRendererEngine (INTERFACE umbrella for embedders).
# ---------------------------------------------------------------------------
add_library(SceneRendererEngine INTERFACE)
target_link_libraries(SceneRendererEngine
  INTERFACE SceneRendererRenderer SceneRendererImporter SceneRendererScript
            SceneRendererMetal SceneRendererShaderCompiler SceneRendererBase)

add_library(SceneRenderer::Core ALIAS SceneRendererCore)
add_library(SceneRenderer::Types ALIAS SceneRendererTypes)
add_library(SceneRenderer::ShaderCompile ALIAS SceneRendererShaderCompiler)
add_library(SceneRenderer::Metal ALIAS SceneRendererMetal)
add_library(SceneRenderer::Base ALIAS SceneRendererBase)
add_library(SceneRenderer::Script ALIAS SceneRendererScript)
add_library(SceneRenderer::Import ALIAS SceneRendererImporter)
add_library(SceneRenderer::Render ALIAS SceneRendererRenderer)
add_library(SceneRenderer::Engine ALIAS SceneRendererEngine)

endif()  # SCENERENDERER_BUILD_ENGINE
