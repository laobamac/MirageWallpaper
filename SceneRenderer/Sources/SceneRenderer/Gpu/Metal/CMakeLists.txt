#
#  CMakeLists.txt
#  Mirage Wallpaper
#
#  Created on 2026/12/30.
#  Copyright © 2026 王孝慈. All rights reserved.
#

add_library(SceneRendererMetal STATIC MetalArchive.mm MetalDevice.mm MetalFrame.mm MetalMedia.mm MetalOutput.mm)
target_compile_options(SceneRendererMetal PRIVATE -fobjc-arc -Wall -Wextra -Wno-deprecated-declarations)
target_link_libraries(SceneRendererMetal PRIVATE "-framework Foundation" "-framework Metal"
    "-framework MetalFX" "-framework QuartzCore" "-framework CoreVideo" "-framework IOSurface")
set_target_properties(SceneRendererMetal PROPERTIES POSITION_INDEPENDENT_CODE ON)
