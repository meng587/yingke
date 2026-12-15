#ifndef SHIYI_MEDIA_SCALE_H
#define SHIYI_MEDIA_SCALE_H

#include <cstdint>
#include <string>

#include "media_tool.h"

/**
 * 自研缩放转码：解码源视频 → 等比缩放 + 黑边填充到目标尺寸 → 重新编码为 H.264 MP4。
 * 系统 OH_AVTranscoder 只支持缩小、不支持放大，也不支持补边，因此混规格拼接走这条链路。
 * 输出为无声视频（音频由调用方用原段文件单独并入拼接）。
 * 成功返回空字符串，失败返回中文错误描述，取消返回 "cancelled"。
 */
std::string ScaleVideo(const std::string &srcPath, const std::string &dstPath,
                       int32_t dstW, int32_t dstH, int32_t bitrate,
                       const ProgressFn &onProgress);

/**
 * 裁剪画幅：解码 → 从源帧中心（或指定矩形）裁一块 → 缩放编码到目标尺寸。
 * crop 宽高传 0 时等同 ScaleVideo（整帧等比缩放）。坐标为轨道存储坐标系，建议偶数。
 * 输出为无声视频。成功返回空字符串，失败返回中文错误描述，取消返回 "cancelled"。
 */
std::string CropVideo(const std::string &srcPath, const std::string &dstPath,
                      int32_t cropX, int32_t cropY, int32_t cropW, int32_t cropH,
                      int32_t dstW, int32_t dstH, int32_t bitrate,
                      const ProgressFn &onProgress);

/**
 * 去水印：解码 → 在指定矩形上做马赛克/模糊 → 重新编码，再把源音频并回。
 * rects 形如 "x,y,w,h;x,y,w,h"，坐标是**旋转后显示画面**上的像素（0..dispW/0..dispH）。
 * mode: 0=马赛克，1=模糊；strength: 马赛克块大小或模糊半径（4..48 像素）。
 * srcW/srcH 为轨道存储尺寸，rotation 为轨道旋转角度（0/90/180/270）。
 * 成功返回空字符串，失败返回中文错误描述，取消返回 "cancelled"。
 */
std::string MaskVideo(const std::string &srcPath, const std::string &dstPath,
                      const std::string &rects, int32_t rotation, int32_t mode,
                      int32_t strength, int32_t bitrate, int32_t srcW, int32_t srcH,
                      const ProgressFn &onProgress);

#endif  // SHIYI_MEDIA_SCALE_H
