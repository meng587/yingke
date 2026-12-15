#ifndef SHIYI_FRAME_ENCODER_H
#define SHIYI_FRAME_ENCODER_H

#include <string>
#include <cstdint>

/** 逐帧编码会话：JS 推 RGBA 帧，原生转 NV12 交 OH_VideoEncoder，封装为无声 mp4 */
std::string FrameEncStart(int32_t width, int32_t height, int32_t fps, int32_t bitrate,
                          const std::string &dstPath);
/** 推一帧 RGBA_8888（宽高与 Start 一致） */
std::string FrameEncPush(const uint8_t *rgba, int64_t ptsUs);
/** 结束并收尾，返回输出文件路径或错误信息 */
std::string FrameEncFinish(double fpsOverride = 0);
/** 异常中断，释放资源 */
void FrameEncAbort();

#endif
