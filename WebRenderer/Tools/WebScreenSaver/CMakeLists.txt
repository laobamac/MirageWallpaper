#
#  CMakeLists.txt
#  Mirage Wallpaper
#
#  Created by 王孝慈 on 2026/12/5.
#  Copyright © 2026 王孝慈. All rights reserved.
#

add_library(MirageWebSaver SHARED WebScreenSaver.mm)
target_link_libraries(MirageWebSaver PRIVATE WebRendererEngine)
target_compile_features(MirageWebSaver PRIVATE cxx_std_20)
set_target_properties(MirageWebSaver PROPERTIES OBJCXX_STANDARD 20 OBJCXX_STANDARD_REQUIRED ON)
