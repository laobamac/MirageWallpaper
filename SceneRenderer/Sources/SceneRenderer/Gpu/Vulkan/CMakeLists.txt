add_library(SceneRendererVulkanReflection STATIC ShaderCompiler.cpp)
target_sources(SceneRendererVulkanReflection
  PUBLIC FILE_SET cxx_modules TYPE CXX_MODULES FILES ShaderCompiler.cppm)
target_link_libraries(SceneRendererVulkanReflection
  PUBLIC rstd::rstd rstd.cppstd SceneRendererTypes SceneRendererShaderCompiler wavsen::ffi::vulkan
  PRIVATE spirv-reflect-static)
target_include_directories(SceneRendererVulkanReflection
  PUBLIC  ../.. ../../Kernel/Support/include
  PRIVATE ../../Kernel/Support ../../Kernel/Support/include/Utils .)
target_compile_options(SceneRendererVulkanReflection PRIVATE -Wno-missing-field-initializers)
set_property(TARGET SceneRendererVulkanReflection PROPERTY POSITION_INDEPENDENT_CODE ON)
set_property(TARGET SceneRendererVulkanReflection PROPERTY CXX_SCAN_FOR_MODULES ON)


# ---------------------------------------------------------------------------
# SceneRendererVulkan (Vulkan device, instance, swapchain, etc.)
# ---------------------------------------------------------------------------

add_library(SceneRendererVulkan STATIC
  Parameters.cpp
  Swapchain.cpp
  Instance.cpp
  Device.cpp
  StagingBuffer.cpp
  GraphicsPipeline.cpp
  TextureCache.cpp
  MeshCache.cpp
  VulkanDispatch.cpp
  Vma.cpp)
target_sources(SceneRendererVulkan
  PUBLIC FILE_SET cxx_modules TYPE CXX_MODULES FILES
         VulkanApi.cppm
         VulkanHandles.cppm)
target_link_libraries(SceneRendererVulkan
  PUBLIC wavsen::ffi::vulkan SceneRendererTypes SceneRendererVulkanReflection
  PRIVATE SceneRendererCore SceneRendererVideo SceneRendererMetal)
target_include_directories(SceneRendererVulkan
  PUBLIC  ../.. ../../Kernel/Support/include include
  PRIVATE ../../Kernel/Support ../../Kernel/Support/include/Utils .)
target_compile_options(SceneRendererVulkan PRIVATE -Wno-missing-field-initializers)
set_property(TARGET SceneRendererVulkan PROPERTY POSITION_INDEPENDENT_CODE ON)
set_property(TARGET SceneRendererVulkan PROPERTY CXX_SCAN_FOR_MODULES ON)
