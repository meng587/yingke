#ifndef SHIYI_DEMUX_BUF_H
#define SHIYI_DEMUX_BUF_H

#include <cstddef>
#include <cstdint>

#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avdemuxer.h>

namespace shiyi {

/**
 * 单轨道可增长读取缓冲：
 * - 容量不足（AV_ERR_NO_MEMORY，如 4K 大关键帧）时自动翻倍重试，避免整任务失败；
 * - 读取/解析失败（AV_ERR_UNKNOWN 等）按流结束处理，修复 EOS 被误判为硬错误的问题。
 */
class DemuxBuf {
public:
    enum ReadResult {
        READ_OK = 0,    // 读到样本（EOS 标志由调用方检查 attr.flags）
        READ_END = 1,   // 流结束（读取失败且已扩容到上限，或非容量类错误）
        READ_FATAL = -1 // 缓冲分配失败
    };

    explicit DemuxBuf(size_t initCap);
    ~DemuxBuf();
    DemuxBuf(const DemuxBuf &) = delete;
    DemuxBuf &operator=(const DemuxBuf &) = delete;

    ReadResult ReadSample(OH_AVDemuxer *demuxer, uint32_t track);

    OH_AVBuffer *Buffer()
    {
        return buf_;
    }

    size_t Capacity() const
    {
        return cap_;
    }

private:
    OH_AVBuffer *buf_ = nullptr;
    size_t cap_ = 0;
    size_t maxCap_ = 64 * 1024 * 1024; // 4K 高码率关键帧上限保护
};

} // namespace shiyi

#endif // SHIYI_DEMUX_BUF_H
