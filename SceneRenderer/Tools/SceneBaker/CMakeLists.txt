#
#  Mirage Wallpaper
#
#  Copyright © 2026 王孝慈. All rights reserved.
#

add_executable(SceneBaker SceneBakerLauncher.cpp)
target_link_libraries(SceneBaker PRIVATE MirageSceneSaver)
target_compile_features(SceneBaker PRIVATE cxx_std_20)

add_executable(SceneBakerMetal SceneBakerLauncher.cpp)
target_link_libraries(SceneBakerMetal PRIVATE MirageSceneMetal)
target_compile_features(SceneBakerMetal PRIVATE cxx_std_20)
