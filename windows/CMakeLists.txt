cmake_minimum_required(VERSION 3.24)
project(QBTCameraNext LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

if(WIN32)
  add_executable(qbt_receiver app/main.cpp)
  target_link_libraries(qbt_receiver PRIVATE ws2_32)
endif()

add_executable(qbt_protocol_test tests/protocol_test.cpp)
target_include_directories(qbt_protocol_test PRIVATE core)
enable_testing()
add_test(NAME protocol_roundtrip COMMAND qbt_protocol_test)
