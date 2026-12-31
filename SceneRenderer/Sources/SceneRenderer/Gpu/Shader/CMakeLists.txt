#
#  CMakeLists.txt
#  Mirage Wallpaper
#
#  Created on 2026/12/30.
#  Copyright © 2026 王孝慈. All rights reserved.
#

add_library(SceneRendererShaderCompiler STATIC ShaderCompiler.cpp MetalTranslator.cpp ../../Kernel/Support/Sha.cpp)
target_sources(SceneRendererShaderCompiler
  PUBLIC FILE_SET cxx_modules TYPE CXX_MODULES FILES ShaderCompiler.cppm)
target_link_libraries(SceneRendererShaderCompiler
  PUBLIC rstd::rstd rstd.cppstd SceneRendererTypes
  PRIVATE glslang SPIRV glslang-default-resource-limits spirv-reflect-static spirv-cross-msl)
target_include_directories(SceneRendererShaderCompiler
  PUBLIC  ../.. ../../Kernel/Support/include
  PRIVATE ../../Kernel/Support ../../Kernel/Support/include/Utils .)
target_compile_options(SceneRendererShaderCompiler PRIVATE -Wno-missing-field-initializers)
set_property(TARGET SceneRendererShaderCompiler PROPERTY POSITION_INDEPENDENT_CODE ON)
set_property(TARGET SceneRendererShaderCompiler PROPERTY CXX_SCAN_FOR_MODULES ON)
