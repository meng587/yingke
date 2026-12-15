#include "audio_peaks.h"

#include <multimedia/player_framework/native_avsource.h>
#include <multimedia/player_framework/native_avdemuxer.h>
#include <multimedia/player_framework/native_avcodec_audiocodec.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avformat.h>

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <hilog/log.h>

#include <cmath>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <condition_variable>
#include <vector>

namespace {

struct PeakCtx {
    std::mutex mtx;
    std::condition_variable cv;
    std::vector<uint32_t> inIdx;
    std::vector<OH_AVBuffer *> inBuf;
    /* 每 hop 帧算一个峰值，最后按桶归并 */
    std::vector<float> env;
    float hopMax = 0.0f;
    int32_t hopN = 0;
    int32_t hop = 512;
    int32_t ch = 2;
    bool eosOut = false;
    bool failed = false;
    int32_t outCalls = 0;
    int32_t outBytes = 0;
    std::string err;
};

void OnDecError(OH_AVCodec *codec, int32_t errCode, void *userData)
{
    PeakCtx *c = static_cast<PeakCtx *>(userData);
    if (c == nullptr) {
        return;
    }
    std::lock_guard<std::mutex> lk(c->mtx);
    c->failed = true;
    c->err = "audio decoder error " + std::to_string(static_cast<int>(errCode));
    c->cv.notify_all();
}

void OnDecFormat(OH_AVCodec *codec, OH_AVFormat *format, void *userData)
{
    PeakCtx *c = static_cast<PeakCtx *>(userData);
    if (c == nullptr || format == nullptr) {
        return;
    }
    int32_t ch = c->ch;
    OH_AVFormat_GetIntValue(format, OH_MD_KEY_AUD_CHANNEL_COUNT, &ch);
    if (ch <= 0) {
        ch = 1;
    }
    std::lock_guard<std::mutex> lk(c->mtx);
    c->ch = ch;
}

void OnDecNeedInput(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData)
{
    PeakCtx *c = static_cast<PeakCtx *>(userData);
    if (c == nullptr) {
        return;
    }
    std::lock_guard<std::mutex> lk(c->mtx);
    c->inIdx.push_back(index);
    c->inBuf.push_back(buffer);
    c->cv.notify_all();
}

void OnDecNewOutput(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData)
{
    PeakCtx *c = static_cast<PeakCtx *>(userData);
    if (c == nullptr || buffer == nullptr) {
        return;
    }
    OH_AVCodecBufferAttr attr;
    std::memset(&attr, 0, sizeof(attr));
    OH_AVBuffer_GetBufferAttr(buffer, &attr);
    const bool isEos = (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0;
    {
        std::lock_guard<std::mutex> lk(c->mtx);
        c->outCalls++;
        c->outBytes += attr.size;
    }
    if (!isEos && attr.size > 0) {
        const int16_t *pcm = reinterpret_cast<const int16_t *>(OH_AVBuffer_GetAddr(buffer));
        int32_t n = attr.size / 2;
        std::lock_guard<std::mutex> lk(c->mtx);
        int32_t ch = c->ch > 0 ? c->ch : 1;
        int32_t frames = n / ch;
        for (int32_t f = 0; f < frames; f++) {
            float m = 0.0f;
            for (int32_t k = 0; k < ch; k++) {
                float v = std::fabs(static_cast<float>(pcm[f * ch + k])) / 32768.0f;
                if (v > m) {
                    m = v;
                }
            }
            if (m > c->hopMax) {
                c->hopMax = m;
            }
            c->hopN++;
            if (c->hopN >= c->hop) {
                c->env.push_back(c->hopMax);
                c->hopMax = 0.0f;
                c->hopN = 0;
            }
        }
    }
    OH_AudioCodec_FreeOutputBuffer(codec, index);
    if (isEos) {
        std::lock_guard<std::mutex> lk(c->mtx);
        c->eosOut = true;
        c->cv.notify_all();
    }
}

}  // namespace

bool AudioPeaks(const std::string &path, int32_t buckets, std::vector<int32_t> &out,
                std::string &err)
{
    out.clear();
    err.clear();
    if (buckets < 8) {
        buckets = 8;
    }
    if (buckets > 4096) {
        buckets = 4096;
    }
    int32_t fd = open(path.c_str(), O_RDONLY);
    if (fd < 0) {
        err = "open fail";
        return false;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size <= 0) {
        close(fd);
        err = "stat fail";
        return false;
    }
    OH_AVSource *source = OH_AVSource_CreateWithFD(fd, 0, st.st_size);
    if (source == nullptr) {
        close(fd);
        err = "source fail";
        return false;
    }
    int32_t trackCount = 0;
    OH_AVFormat *sf = OH_AVSource_GetSourceFormat(source);
    if (sf == nullptr) {
        OH_AVSource_Destroy(source);
        close(fd);
        err = "source format fail";
        return false;
    }
    OH_AVFormat_GetIntValue(sf, OH_MD_KEY_TRACK_COUNT, &trackCount);
    OH_AVFormat_Destroy(sf);
    if (trackCount <= 0) {
        OH_AVSource_Destroy(source);
        close(fd);
        err = "no track";
        return false;
    }
    int32_t audTrack = -1;
    for (int32_t i = 0; i < trackCount; i++) {
        OH_AVFormat *tf = OH_AVSource_GetTrackFormat(source, i);
        if (tf == nullptr) {
            continue;
        }
        int32_t type = 0;
        OH_AVFormat_GetIntValue(tf, OH_MD_KEY_TRACK_TYPE, &type);
        if (type == MEDIA_TYPE_AUD && audTrack < 0) {
            audTrack = i;
        }
        OH_AVFormat_Destroy(tf);
        if (audTrack >= 0) {
            break;
        }
    }
    if (audTrack < 0) {
        OH_AVSource_Destroy(source);
        close(fd);
        err = "no audio";
        return false;
    }
    OH_AVFormat *tf = OH_AVSource_GetTrackFormat(source, audTrack);
    if (tf == nullptr) {
        OH_AVSource_Destroy(source);
        close(fd);
        err = "track format fail";
        return false;
    }
    const char *mime = nullptr;
    OH_AVFormat_GetStringValue(tf, OH_MD_KEY_CODEC_MIME, &mime);
    int32_t sr = 44100;
    int32_t chn = 2;
    int32_t maxIn = 8192;
    OH_AVFormat_GetIntValue(tf, OH_MD_KEY_AUD_SAMPLE_RATE, &sr);
    OH_AVFormat_GetIntValue(tf, OH_MD_KEY_AUD_CHANNEL_COUNT, &chn);
    OH_AVFormat_GetIntValue(tf, OH_MD_KEY_MAX_INPUT_SIZE, &maxIn);
    if (chn <= 0) {
        chn = 2;
    }
    if (maxIn <= 0 || maxIn > 65536) {
        maxIn = 8192;
    }
    if (mime == nullptr) {
        OH_AVFormat_Destroy(tf);
        OH_AVSource_Destroy(source);
        close(fd);
        err = "no mime";
        return false;
    }
    std::string mimeStr(mime);

    PeakCtx ctx;
    ctx.ch = chn;
    /* 每个包络点约等于 12ms，保证 88 秒也有足够密度（约 7000 点） */
    ctx.hop = (sr / 1000) * 12;
    if (ctx.hop < 128) {
        ctx.hop = 128;
    }

    OH_AVFormat *fmt = OH_AVFormat_Create();
    OH_AVFormat_SetStringValue(fmt, OH_MD_KEY_CODEC_MIME, mimeStr.c_str());
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUD_SAMPLE_RATE, sr);
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUD_CHANNEL_COUNT, chn);
    {
        uint8_t *csd = nullptr;
        size_t csdLen = 0;
        if (OH_AVFormat_GetBuffer(tf, OH_MD_KEY_CODEC_CONFIG, &csd, &csdLen) &&
            csd != nullptr && csdLen > 0) {
            OH_AVFormat_SetBuffer(fmt, OH_MD_KEY_CODEC_CONFIG, csd, csdLen);
        }
    }
    OH_AVFormat_Destroy(tf);

    OH_AVCodec *dec = OH_AudioCodec_CreateByMime(mimeStr.c_str(), false);
    if (dec == nullptr) {
        OH_AVFormat_Destroy(fmt);
        OH_AVSource_Destroy(source);
        close(fd);
        err = "create decoder fail";
        return false;
    }
    OH_AVCodecCallback cb;
    cb.onError = OnDecError;
    cb.onStreamChanged = OnDecFormat;
    cb.onNeedInputBuffer = OnDecNeedInput;
    cb.onNewOutputBuffer = OnDecNewOutput;
    if (OH_AudioCodec_RegisterCallback(dec, cb, &ctx) != AV_ERR_OK ||
        OH_AudioCodec_Configure(dec, fmt) != AV_ERR_OK ||
        OH_AudioCodec_Prepare(dec) != AV_ERR_OK ||
        OH_AudioCodec_Start(dec) != AV_ERR_OK) {
        OH_AVFormat_Destroy(fmt);
        OH_AudioCodec_Destroy(dec);
        OH_AVSource_Destroy(source);
        close(fd);
        err = "decoder start fail";
        return false;
    }
    OH_AVFormat_Destroy(fmt);

    OH_AVDemuxer *demuxer = OH_AVDemuxer_CreateWithSource(source);
    if (demuxer == nullptr || OH_AVDemuxer_SelectTrackByID(demuxer, audTrack) != AV_ERR_OK) {
        if (demuxer != nullptr) {
            OH_AVDemuxer_Destroy(demuxer);
        }
        OH_AudioCodec_Destroy(dec);
        OH_AVSource_Destroy(source);
        close(fd);
        err = "demuxer fail";
        return false;
    }

    OH_AVBuffer *inSample = OH_AVBuffer_Create(maxIn);
    bool ok = true;
    if (inSample == nullptr) {
        ok = false;
        err = "alloc sample fail";
    }
    int32_t pushed = 0;
    while (ok) {
        OH_AVCodecBufferAttr sAttr;
        std::memset(&sAttr, 0, sizeof(sAttr));
        sAttr.size = maxIn;
        OH_AVBuffer_SetBufferAttr(inSample, &sAttr);
        OH_AVErrCode rc = OH_AVDemuxer_ReadSampleBuffer(demuxer, audTrack, inSample);
        if (rc != AV_ERR_OK) {
            break;
        }
        OH_AVBuffer_GetBufferAttr(inSample, &sAttr);
        /* 等一个解码器输入槽 */
        uint32_t idx = 0;
        OH_AVBuffer *dstBuf = nullptr;
        {
            std::unique_lock<std::mutex> lk(ctx.mtx);
            if (!ctx.cv.wait_for(lk, std::chrono::seconds(5), [&]() {
                    return !ctx.inIdx.empty() || ctx.failed;
                })) {
                ok = false;
                err = "input wait timeout";
                break;
            }
            if (ctx.failed) {
                ok = false;
                err = ctx.err;
                break;
            }
            idx = ctx.inIdx.front();
            ctx.inIdx.erase(ctx.inIdx.begin());
            dstBuf = ctx.inBuf.front();
            ctx.inBuf.erase(ctx.inBuf.begin());
        }
        if (dstBuf == nullptr) {
            dstBuf = OH_AudioCodec_GetInputBuffer(dec, idx);
        }
        if (dstBuf == nullptr) {
            ok = false;
            err = "get input buffer fail";
            break;
        }
        uint8_t *src = OH_AVBuffer_GetAddr(inSample);
        uint8_t *dst = OH_AVBuffer_GetAddr(dstBuf);
        int32_t cap = OH_AVBuffer_GetCapacity(dstBuf);
        if (src == nullptr || dst == nullptr || sAttr.size > cap) {
            ok = false;
            err = "buffer size mismatch";
            break;
        }
        std::memcpy(dst, src, static_cast<size_t>(sAttr.size));
        OH_AVCodecBufferAttr a;
        std::memset(&a, 0, sizeof(a));
        a.offset = 0;
        a.size = sAttr.size;
        a.pts = sAttr.pts;
        a.flags = AVCODEC_BUFFER_FLAGS_NONE;
        OH_AVBuffer_SetBufferAttr(dstBuf, &a);
        if (OH_AudioCodec_PushInputBuffer(dec, idx) != AV_ERR_OK) {
            /* 尾部解码器拒收时，只要已经解出过 PCM 就算正常收尾 */
            std::lock_guard<std::mutex> lk(ctx.mtx);
            if (ctx.env.empty() && ctx.hopN == 0) {
                ok = false;
                err = "push input fail @" + std::to_string(pushed);
            }
            break;
        }
        pushed++;
    }
    /* 送 EOS */
    if (ok) {
        uint32_t idx = 0;
        OH_AVBuffer *dstBuf = nullptr;
        bool got = false;
        {
            std::unique_lock<std::mutex> lk(ctx.mtx);
            got = ctx.cv.wait_for(lk, std::chrono::seconds(3), [&]() {
                return !ctx.inIdx.empty() || ctx.failed;
            });
            if (got && !ctx.inIdx.empty()) {
                idx = ctx.inIdx.front();
                ctx.inIdx.erase(ctx.inIdx.begin());
                dstBuf = ctx.inBuf.front();
                ctx.inBuf.erase(ctx.inBuf.begin());
            }
        }
        if (got && dstBuf != nullptr) {
            OH_AVCodecBufferAttr a;
            std::memset(&a, 0, sizeof(a));
            a.size = 0;
            a.flags = AVCODEC_BUFFER_FLAGS_EOS;
            OH_AVBuffer_SetBufferAttr(dstBuf, &a);
            /* EOS 只是收尾提示，推不进去不影响已解出的 PCM */
            OH_AudioCodec_PushInputBuffer(dec, idx);
        }
    }
    if (inSample != nullptr) {
        OH_AVBuffer_Destroy(inSample);
    }
    /* 解码器不一定回 EOS 标记，按已解出的 PCM 判定即可 */
    {
        std::unique_lock<std::mutex> lk(ctx.mtx);
        ctx.cv.wait_for(lk, std::chrono::seconds(3), [&]() {
            return ctx.eosOut || ctx.failed;
        });
        if (ctx.failed) {
            ok = false;
            err = ctx.err;
        }
    }
    OH_AVDemuxer_Destroy(demuxer);
    OH_AudioCodec_Stop(dec);
    OH_AudioCodec_Destroy(dec);
    OH_AVSource_Destroy(source);
    close(fd);

    if (!ok) {
        err = err + " | pushed=" + std::to_string(pushed) + " out=" + std::to_string(ctx.outCalls) +
              " outBytes=" + std::to_string(ctx.outBytes) + " env=" + std::to_string(ctx.env.size());
        OH_LOG_Print(LOG_APP, LOG_ERROR, 0x3200, "ShiYiPeaks",
                     "audio peaks fail: %{public}s", err.c_str());
        return false;
    }
    if (ctx.hopN > 0) {
        ctx.env.push_back(ctx.hopMax);
    }
    const int32_t n = static_cast<int32_t>(ctx.env.size());
    if (n <= 0) {
        err = "empty pcm | pushed=" + std::to_string(pushed) + " out=" + std::to_string(ctx.outCalls) +
              " outBytes=" + std::to_string(ctx.outBytes);
        return false;
    }
    float top = 0.0f;
    for (int32_t i = 0; i < n; i++) {
        if (ctx.env[i] > top) {
            top = ctx.env[i];
        }
    }
    if (top <= 0.0001f) {
        out.assign(buckets, 0);
        return true;
    }
    out.resize(buckets);
    for (int32_t b = 0; b < buckets; b++) {
        int32_t s0 = static_cast<int32_t>(static_cast<int64_t>(b) * n / buckets);
        int32_t s1 = static_cast<int32_t>(static_cast<int64_t>(b + 1) * n / buckets);
        if (s1 <= s0) {
            s1 = s0 + 1;
        }
        float m = 0.0f;
        for (int32_t i = s0; i < s1 && i < n; i++) {
            if (ctx.env[i] > m) {
                m = ctx.env[i];
            }
        }
        /* 轻做一下开方，低音量部分不至于全压平 */
        float v = std::sqrt(m / top);
        int32_t iv = static_cast<int32_t>(v * 100.0f + 0.5f);
        if (iv < 4) {
            iv = 4;
        }
        if (iv > 100) {
            iv = 100;
        }
        out[b] = iv;
    }
    return true;
}
