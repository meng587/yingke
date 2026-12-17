#ifndef SHIYI_MEDIA_TOOL_H
#define SHIYI_MEDIA_TOOL_H

#include <string>
#include <functional>

/**
 * 媒体文件信息
 */
struct MediaInfo {
    int64_t durationMs = 0;
    int32_t width = 0;
    int32_t height = 0;
    int32_t rotation = 0;
    int64_t videoBitrate = 0;
    int64_t audioBitrate = 0;
    double frameRate = 0.0;
    std::string videoMime;
    std::string audioMime;
    int32_t trackCount = 0;
    bool hasVideo = false;
    bool hasAudio = false;
};

/**
 * 转码参数
 */
struct TranscodeOptions {
    int32_t width = 0;              // 0 表示沿用源分辨率
    int32_t height = 0;
    int32_t videoBitrate = 0;       // 0 表示沿用源码率
    int32_t audioBitrate = 0;
    int32_t outFormat = 2;          // OH_AVOutputFormat，默认 MP4
    std::string videoMime;          // 空表示沿用源编码
    std::string audioMime;
    bool allowUpscale = false;      // 允许目标尺寸大于源（如烧录后按清晰度档位补分辨率）
};

using ProgressFn = std::function<void(int)>;

/**
 * 读取媒体信息，返回 JSON 字符串；失败返回空字符串
 */
std::string ProbeMedia(const std::string &path);

/**
 * 无损剪辑 / 转封装。startMs<0 表示从 0 开始，endMs<=startMs 表示到结尾。
 * outFormat 见 OH_AVOutputFormat。speedPercent!=100 时视频轨时间戳按倍速缩放
 * （音频不缩放，需配合 MixAudioMedia 做 WSOLA 变速）。
 * 成功返回空字符串，失败返回错误描述。
 */
std::string RemuxMedia(const std::string &srcPath, const std::string &dstPath,
                       int64_t startMs, int64_t endMs, int32_t outFormat, int32_t trackMode,
                       const ProgressFn &onProgress, int32_t speedPercent = 100);

/**
 * 转码压缩。成功返回空字符串，失败返回错误描述。
 */
std::string TranscodeMedia(const std::string &srcPath, const std::string &dstPath,
                           const TranscodeOptions &opts, const ProgressFn &onProgress);

/**
 * 音视频合流：B站 DASH 是音画分离，需把视频轨与音频轨合进一个 MP4。
 * 成功返回空字符串，失败返回错误描述。
 */
std::string MergeMedia(const std::string &videoPath, const std::string &audioPath,
                       const std::string &dstPath, const ProgressFn &onProgress);

/**
 * 多段拼接：把同一源文件里的若干区间 [startMs,endMs) 顺序拼成一个 MP4。
 * ranges 形如 "0,1200;3000,5000"。成功返回空字符串，失败返回错误描述。
 */
std::string ConcatMedia(const std::string &srcPath, const std::string &dstPath,
                        const std::string &ranges, const ProgressFn &onProgress);

/**
 * 多段音频精确拼接：按时间轴区间 [startMs,endMs) 无损切出 AAC 并首尾相接为 M4A，
 * 不按关键帧对齐（烧录成片走时间轴重编码时必须用这条保证音画等长）。
 */
std::string ConcatAudioExact(const std::string &srcPath, const std::string &dstPath,
                             const std::string &ranges, const ProgressFn &onProgress);


/**
 * 多文件首尾拼接：把多个各自独立的 MP4 按顺序首尾相接成一个新 MP4。
 * paths 用 '\n' 分隔；要求各段编码/分辨率/音轨情况一致（不一致需先转码统一）。
 * 成功返回空字符串，失败返回错误描述，取消返回 "cancelled"。
 */
std::string ConcatFiles(const std::string &pathsJoined, const std::string &dstPath,
                        const ProgressFn &onProgress);

/**
 * 请求取消当前正在执行的任务
 */
void RequestCancel();

/**
 * 清除取消标记
 */
void ClearCancel();

/**
 * 是否已请求取消（跨文件轮询用）
 */
bool IsCancelled();

/**
 * 取消标记查询（供封装器内部轮询）
 */
bool IsCancelRequested();

/**
 * 自写 MP4 封装：把 VP9 视频轨与 AAC 音频轨原样写进标准 MP4（绕过系统封装器对 VP9 的限制）。
 * 成功返回空字符串。
 */
std::string PackVp9Mp4(const std::string &videoPath, const std::string &audioPath,
                       const std::string &dstPath, const ProgressFn &onProgress);

#endif // SHIYI_MEDIA_TOOL_H
