#ifndef SHIYI_MEDIA_EDIT_H
#define SHIYI_MEDIA_EDIT_H

#include <string>
#include <functional>

#include "media_tool.h"

/**
 * MP4 显示矩阵手术：流式复制文件，途中改写视频轨 tkhd 的变换矩阵。
 * rotateDeg 取 0/90/180/270（绝对目标角度），mirrorH 为水平镜像。
 * 无损：不重新编码、不解封装，纯字节级复制 + 36 字节矩阵改写。
 * 成功返回空字符串。
 */
std::string Mp4Transform(const std::string &srcPath, const std::string &dstPath,
                         int32_t rotateDeg, bool mirrorH, const ProgressFn &onProgress);

/**
 * 音频重建管线：解码视频音轨 → 音量 → 变速（WSOLA 保音调）→ 混入 BGM → AAC 编码 → m4a。
 * volumePct：原声音量百分比（100 = 不变）；bgmVolumePct：BGM 音量百分比；
 * speedPct：变速百分比（100 = 不变，200 = 两倍速）；bgmPath 为空表示不加 BGM。
 * 视频无音轨时 BGM 单独成轨。成功返回空字符串。
 */
std::string MixAudioMedia(const std::string &videoPath, const std::string &bgmPath,
                          const std::string &dstPath, int32_t volumePct, int32_t bgmVolumePct,
                          int32_t speedPct, int32_t bgmFadeInMs, int32_t bgmFadeOutMs,
                          const ProgressFn &onProgress);

#endif  // SHIYI_MEDIA_EDIT_H
