cmake_minimum_required(VERSION 3.24)
project(QBTCameraWindows LANGUAGES CXX)

add_executable(QBT_Camera WIN32 app/main.cpp)
set_target_properties(QBT_Camera PROPERTIES OUTPUT_NAME "QBT Camera")
target_compile_features(QBT_Camera PRIVATE cxx_std_17)
target_compile_definitions(QBT_Camera PRIVATE UNICODE _UNICODE WIN32_LEAN_AND_MEAN)
target_link_libraries(QBT_Camera PRIVATE ws2_32 user32 gdi32)
