# ---------------------------------------------------------------------------
# SceneRendererBase — scene model, runtime timing, package VFS, particles,
# and shared utilities used by import and rendering.
# ---------------------------------------------------------------------------
add_library(SceneRendererBase STATIC
  ../Kernel/Support/FpsCounter.cpp
  ../Kernel/Support/Algorism.cpp
  ../Wallpaper/Container/PackageStore.cpp
  ../AppRuntime/Timing/WorkerTimer.cpp
  ../AppRuntime/Timing/FrameClock.cpp
  ../Domain/Scene/World.cpp
  ../Domain/Scene/CameraRig.cpp
  ../Domain/Scene/LayerEffectStack.cpp
  ../Domain/Scene/IndexBuffer.cpp
  ../Domain/Scene/Node.cpp
  ../Domain/Scene/VertexBuffer.cpp
  ../Domain/Scene/ShaderModel.cpp
  ../Domain/Particles/ParticleModify.cpp
  ../Domain/Particles/ParticleSystem.cpp
  ../Domain/Particles/ParticleEmitter.cpp
  ../Domain/Particles/WallpaperParticleGeometry.cpp)
target_sources(SceneRendererBase
  PUBLIC FILE_SET cxx_modules TYPE CXX_MODULES BASE_DIRS .. FILES
         ../Domain/Semantics/SemanticTextures.cppm
         ../Wallpaper/WallpaperModule.cppm
         ../Wallpaper/Container/AssetCatalog.cppm
         ../Wallpaper/Container/PackageStore.cppm
         ../Kernel/Support/Utils.cppm
         ../AppRuntime/Messaging/DispatchLoop.cppm
         ../AppRuntime/Timing/ClockModule.cppm
         ../AppRuntime/Timing/WorkerTimer.cppm
         ../AppRuntime/Timing/FrameClock.cppm
         ../Domain/Scene/Lighting/LightingModel.cppm
         ../Domain/Scene/Visibility.cppm
         ../Domain/Scene/World.cppm)
target_link_libraries(SceneRendererBase
  PUBLIC rstd::rstd rstd.cppstd Eigen3::Eigen wavsen::audio SceneRendererTypes SceneRendererShaderCompiler
  PRIVATE compression
          ${CMAKE_THREAD_LIBS_INIT} ${CMAKE_DL_LIBS})
target_include_directories(SceneRendererBase
  PUBLIC
    ..
    ../Kernel/Support/include
  PRIVATE
    ../Kernel/Support
    ../Kernel/Support/include/Utils
    ../Domain/Scene
    ../Domain/Particles)
target_compile_options(SceneRendererBase PRIVATE -Wno-missing-field-initializers)
set_property(TARGET SceneRendererBase PROPERTY POSITION_INDEPENDENT_CODE ON)
set_property(TARGET SceneRendererBase PROPERTY CXX_SCAN_FOR_MODULES ON)


# ---------------------------------------------------------------------------
# SceneRendererScript — QuickJS-NG runtime for scenescript compatibility.
# ---------------------------------------------------------------------------
add_library(SceneRendererScript STATIC ../AppRuntime/Scripting/ScriptRuntime.cpp)
target_sources(SceneRendererScript
  PUBLIC FILE_SET cxx_modules TYPE CXX_MODULES BASE_DIRS .. FILES ../AppRuntime/Scripting/ScriptRuntime.cppm)
target_link_libraries(SceneRendererScript
  PUBLIC  SceneRendererBase
  PRIVATE qjs)
target_include_directories(SceneRendererScript
  PUBLIC
    ..
    ../Kernel/Support/include
  PRIVATE
    ../Kernel/Support
    ../Kernel/Support/include/Utils
    ../AppRuntime/Scripting)
target_compile_options(SceneRendererScript PRIVATE -Wno-missing-field-initializers)
set_property(TARGET SceneRendererScript PROPERTY POSITION_INDEPENDENT_CODE ON)
set_property(TARGET SceneRendererScript PROPERTY CXX_SCAN_FOR_MODULES ON)


# ---------------------------------------------------------------------------
# SceneRendererImporter — Wallpaper scene import, material/effect parsing,
# text layout, and runtime uniform binding.
# ---------------------------------------------------------------------------
function(add_scene_importer target)
add_library(${target} STATIC
  ../AppRuntime/Controller/SceneUniformBinder.cpp
  ../Wallpaper/Schema/FieldBindingSpec.cpp
  ../Wallpaper/Schema/ImageLayerSpec.cpp
  ../Wallpaper/Schema/LightLayerSpec.cpp
  ../Wallpaper/Schema/MaterialSpec.cpp
  ../Wallpaper/Compiler/ModelCompiler.cpp
  ../Wallpaper/Schema/ParticleLayerSpec.cpp
  ../Wallpaper/Compiler/ParticleCompiler.cpp
  ../Wallpaper/Compiler/PuppetRig.cpp
  ../Wallpaper/Schema/DocumentModel.cpp
  ../Wallpaper/Compiler/SceneCompiler.cpp
  ../Wallpaper/Compiler/MaterialShaderCompiler.cpp
  ../Wallpaper/Compiler/ShaderAnnotations.cpp
  ../Wallpaper/Compiler/SoundCompiler.cpp
  ../Wallpaper/Compiler/TextureDecoder.cpp
  ../AppRuntime/Text/TextRasterizer.cpp)
target_sources(${target}
  PUBLIC FILE_SET cxx_modules TYPE CXX_MODULES BASE_DIRS .. FILES
         ../AppRuntime/Controller/SceneUniformBinder.cppm
         ../Wallpaper/Compiler/CompilerModule.cppm
         ../Wallpaper/Compiler/CompatibilityProfile.cppm
         ../Wallpaper/Compiler/PuppetRigCompat.cppm
         ../Wallpaper/Schema/SchemaModule.cppm
         ../Wallpaper/Schema/AnimationTrack.cppm
         ../Wallpaper/Schema/FieldBindingSpec.cppm
         ../Wallpaper/Schema/VisibilityRule.cppm
         ../Wallpaper/Schema/ImageLayerSpec.cppm
         ../Wallpaper/Schema/LightLayerSpec.cppm
         ../Wallpaper/Schema/MaterialSpec.cppm
         ../Wallpaper/Compiler/ModelCompiler.cppm
         ../Wallpaper/Schema/MiscLayerSpec.cppm
         ../Wallpaper/Schema/ParticleLayerSpec.cppm
         ../Wallpaper/Compiler/ParticleCompiler.cppm
         ../Wallpaper/Compiler/PuppetRig.cppm
         ../Wallpaper/Schema/DocumentModel.cppm
         ../Wallpaper/Compiler/CompilePipeline.cppm
         ../Wallpaper/Compiler/SceneCompiler.cppm
         ../Wallpaper/Compiler/ShaderLexer.cppm
         ../Wallpaper/Compiler/MaterialShaderCompiler.cppm
         ../Wallpaper/Schema/SoundLayerSpec.cppm
         ../Wallpaper/Compiler/SoundCompiler.cppm
         ../Wallpaper/Compiler/TextureDecoder.cppm
         ../Wallpaper/Compiler/UniformSpec.cppm
         ../AppRuntime/Text/TextRasterizer.cppm)
target_link_libraries(${target}
  PUBLIC SceneRendererBase SceneRendererShaderCompiler SceneRendererScript
  PRIVATE compression Freetype::Freetype PkgConfig::FONTCONFIG)
target_include_directories(${target}
  PUBLIC
    ..
    ../Kernel/Support/include
  PRIVATE
    ../Kernel/Support
    ../Kernel/Support/include/Utils
    ../Domain/Scene
    ../Domain/Particles)
target_compile_options(${target} PRIVATE -Wno-missing-field-initializers)
set_property(TARGET ${target} PROPERTY POSITION_INDEPENDENT_CODE ON)
set_property(TARGET ${target} PROPERTY CXX_SCAN_FOR_MODULES ON)
endfunction()

add_scene_importer(SceneRendererImporter)
add_scene_importer(SceneRendererVulkanImporter)
target_compile_definitions(SceneRendererVulkanImporter PRIVATE SR_VULKAN=1)
target_link_libraries(SceneRendererVulkanImporter PRIVATE SceneRendererVulkanReflection)

function(add_scene_renderer target pipeline importer)
add_library(${target} STATIC
  ../AppRuntime/Controller/WallpaperEngineRuntime.cpp
  ../Frame/Graph/FlowGraph.cpp
  ../Frame/Graph/PassVertex.cpp
  ../Frame/Graph/TextureVertex.cpp
  ../Frame/Graph/FrameGraph.cpp
  ../Gpu/Pipeline/SceneRenderPlanner.cpp
  ../Gpu/Pipeline/SceneProjection.cpp
  ${pipeline}/BlitPass.cpp
  ${pipeline}/MaterialPass.cpp)
target_sources(${target}
  PUBLIC FILE_SET cxx_modules TYPE CXX_MODULES BASE_DIRS .. FILES
         ../AppRuntime/Controller/WallpaperEngineRuntime.cppm
         ../Frame/Graph/FrameGraphModule.cppm
         ../Frame/Graph/FlowGraph.cppm
         ../Frame/Graph/PassVertex.cppm
         ../Frame/Graph/TextureVertex.cppm
         ../Frame/Graph/FrameGraph.cppm
         ../Gpu/Pipeline/FrameOutput.cppm
         ${pipeline}/RenderPassBase.cppm
         ${pipeline}/RenderResources.cppm
         ${pipeline}/PipelineShared.cppm
         ${pipeline}/BlitPass.cppm
         ${pipeline}/MaterialPass.cppm)
target_link_libraries(${target} PUBLIC ${importer} SceneRendererScript wavsen::audio)
target_include_directories(${target}
  PUBLIC .. ../Kernel/Support/include ../Frame/Graph/include
  PRIVATE ${pipeline} ../Kernel/Support ../Kernel/Support/include/Utils ../Domain/Scene)
target_compile_options(${target} PRIVATE -Wno-missing-field-initializers)
set_target_properties(${target} PROPERTIES POSITION_INDEPENDENT_CODE ON CXX_SCAN_FOR_MODULES ON)
endfunction()

add_scene_renderer(SceneRendererRenderer ../Gpu/Pipeline SceneRendererImporter)
target_sources(SceneRendererRenderer
  PRIVATE ../Gpu/Pipeline/FrameEngine.cpp
  PUBLIC FILE_SET cxx_modules TYPE CXX_MODULES BASE_DIRS .. FILES
         ../Gpu/Pipeline/FrameEngine.cppm)
target_include_directories(SceneRendererRenderer PRIVATE ../Gpu/Metal)
target_link_libraries(SceneRendererRenderer PUBLIC SceneRendererMetal SceneRendererVideo)

add_scene_renderer(SceneRendererVulkanRenderer ../Gpu/Vulkan/Pipeline SceneRendererVulkanImporter)
target_sources(SceneRendererVulkanRenderer
  PRIVATE
    ../Gpu/Pipeline/VulkanFrameEngine.cpp
    ../Gpu/Pipeline/PresentPass.cpp
    ../Gpu/Pipeline/PreparePass.cpp
    ../Gpu/Pipeline/BufferResolver.cpp
    ../Gpu/Pipeline/ShaderReflectionCache.cpp
  PUBLIC FILE_SET cxx_modules TYPE CXX_MODULES BASE_DIRS .. FILES
         ../Gpu/Pipeline/VulkanFrameEngine.cppm
         ../Gpu/Pipeline/ResourceKey.cppm
         ../Gpu/Pipeline/PresentPass.cppm
         ../Gpu/Pipeline/PreparePass.cppm
         ../Gpu/Pipeline/BufferResolver.cppm
         ../Gpu/Pipeline/ShaderReflectionCache.cppm)
target_compile_definitions(SceneRendererVulkanRenderer PUBLIC SR_VULKAN=1)
target_include_directories(SceneRendererVulkanRenderer PRIVATE ../Gpu/Vulkan ../Gpu/Pipeline ../Gpu/Metal)
target_link_libraries(SceneRendererVulkanRenderer PUBLIC SceneRendererVulkan SceneRendererMetal)
