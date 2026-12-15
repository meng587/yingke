cmake_minimum_required(VERSION 3.5.0)
project(shiyi)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(NATIVE_ROOT ${CMAKE_CURRENT_SOURCE_DIR})

include_directories(${NATIVE_ROOT})

add_library(entry SHARED
    napi_init.cpp
    media_tool.cpp
    mp4_writer.cpp
    frame_encoder.cpp
    avc_mp4.cpp
    avc_mp4.h
    demux_buf.cpp
    demux_buf.h
    native_selftest.cpp
    native_selftest.h
    frame_encoder.h
    audio_peaks.cpp
    audio_peaks.h
    media_edit.cpp
    media_scale.cpp
    media_scale.h
    media_edit.h
    media_tool.h
)

# 缩放转码是纯 CPU 路径，debug 默认 -O0 太慢，单独开优化
set_source_files_properties(media_scale.cpp PROPERTIES COMPILE_OPTIONS "-O2")
# 逐帧 RGBA→NV12 与缩放都在这些文件里，debug 的 -O0 会让导出慢好几倍
set_source_files_properties(frame_encoder.cpp PROPERTIES COMPILE_OPTIONS "-O2")

target_link_libraries(entry PUBLIC
    libace_napi.z.so
    libhilog_ndk.z.so
    libavtranscoder.so
    libnative_media_avsource.so
    libnative_media_avdemuxer.so
    libnative_media_avmuxer.so
    libnative_media_core.so
    libnative_media_codecbase.so
    libnative_media_venc.so
    libnative_media_vdec.so
    libnative_media_acodec.so
)
