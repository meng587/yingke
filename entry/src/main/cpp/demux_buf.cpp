#include "demux_buf.h"

#include <multimedia/player_framework/native_avcodec_base.h>

namespace shiyi {

DemuxBuf::DemuxBuf(size_t initCap) : cap_(initCap) {}

DemuxBuf::~DemuxBuf()
{
    if (buf_ != nullptr) {
        OH_AVBuffer_Destroy(buf_);
    }
}

DemuxBuf::ReadResult DemuxBuf::ReadSample(OH_AVDemuxer *demuxer, uint32_t track)
{
    while (true) {
        if (buf_ == nullptr) {
            buf_ = OH_AVBuffer_Create(cap_);
            if (buf_ == nullptr) {
                return READ_FATAL;
            }
        }
        OH_AVErrCode ret = OH_AVDemuxer_ReadSampleBuffer(demuxer, track, buf_);
        if (ret == AV_ERR_OK) {
            return READ_OK;
        }
        if (ret != AV_ERR_NO_MEMORY || cap_ >= maxCap_) {
            // 非容量问题（解析失败/到流尾的实现差异），按流结束处理
            return READ_END;
        }
        size_t next = cap_ * 2;
        if (next > maxCap_) {
            next = maxCap_;
        }
        OH_AVBuffer *nb = OH_AVBuffer_Create(next);
        if (nb == nullptr) {
            return READ_FATAL;
        }
        OH_AVBuffer_Destroy(buf_);
        buf_ = nb;
        cap_ = next;
    }
}

} // namespace shiyi
