#include "media_edit.h"
#include "media_tool.h"

#include <multimedia/player_framework/native_avsource.h>
#include <multimedia/player_framework/native_avdemuxer.h>
#include <multimedia/player_framework/native_avmuxer.h>
#include <multimedia/player_framework/native_avcodec_audiocodec.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avformat.h>

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <hilog/log.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <mutex>
#include <condition_variable>
#include <vector>

namespace {

constexpr uint32_t FIXED_ONE = 0x00010000;      // 16.16 定点 1.0
constexpr uint32_t FIXED_NEG_ONE = 0xFFFF0000;  // 16.16 定点 -1.0
constexpr uint32_t FIXED_PERSP = 0x40000000;    // tkhd 第 9 分量惯例值

constexpr uint32_t MakeType(char a, char b, char c, char d)
{
    return (static_cast<uint32_t>(a) << 24) | (static_cast<uint32_t>(b) << 16) |
           (static_cast<uint32_t>(c) << 8) | static_cast<uint32_t>(d);
}

// ==================== Mp4Transform：MP4 box 解析 ====================

// 顶层/子 box 头解析（支持 largesize 与 size==0 收尾）
bool ReadBoxHdr(int fd, int64_t off, int64_t fileSize, int64_t &boxSize, uint32_t &type)
{
    if (off + 8 > fileSize) {
        return false;
    }
    uint8_t h[8];
    if (pread(fd, h, 8, off) != 8) {
        return false;
    }
    type = (static_cast<uint32_t>(h[4]) << 24) | (static_cast<uint32_t>(h[5]) << 16) |
           (static_cast<uint32_t>(h[6]) << 8) | static_cast<uint32_t>(h[7]);
    int64_t sz = (static_cast<int32_t>((static_cast<uint32_t>(h[0]) << 24) |
                                         (static_cast<uint32_t>(h[1]) << 16) |
                                         (static_cast<uint32_t>(h[2]) << 8) |
                                         static_cast<uint32_t>(h[3])));
    if (sz == 1) {
        uint8_t ext[8];
        if (pread(fd, ext, 8, off + 8) != 8) {
            return false;
        }
        sz = 0;
        for (int i = 0; i < 8; i++) {
            sz = (sz << 8) | ext[i];
        }
    } else if (sz == 0) {
        sz = fileSize - off;
    }
    if (sz < 8) {
        return false;
    }
    boxSize = sz;
    return true;
}

uint32_t RdBe32(const uint8_t *p)
{
    return (static_cast<uint32_t>(p[0]) << 24) | (static_cast<uint32_t>(p[1]) << 16) |
           (static_cast<uint32_t>(p[2]) << 8) | static_cast<uint32_t>(p[3]);
}

// 在内存 [start,end) 内逐个遍历 box；pos 进到 box 头位置，调用方负责 pos += size
bool NextChild(const std::vector<uint8_t> &buf, int64_t pos, int64_t end, int64_t &size, uint32_t &type)
{
    if (pos + 8 > end) {
        return false;
    }
    size = static_cast<int64_t>(RdBe32(buf.data() + pos));
    type = RdBe32(buf.data() + pos + 4);
    if (size == 1) {
        if (pos + 16 > end) {
            return false;
        }
        size = 0;
        for (int i = 0; i < 8; i++) {
            size = (size << 8) | buf[static_cast<size_t>(pos) + 8 + i];
        }
    } else if (size == 0) {
        size = end - pos;
    }
    if (size < 8 || pos + size > end) {
        return false;
    }
    return true;
}

// ==================== 音频工具 ====================

struct PcmData {
    std::vector<int16_t> samples;  // 交错
    int32_t sr = 44100;
    int32_t ch = 2;
};

struct DecCtx {
    std::mutex mtx;
    std::condition_variable cv;
    std::vector<uint32_t> inIdx;
    std::vector<OH_AVBuffer *> inBuf;
    std::vector<int16_t> pcm;
    int32_t ch = 2;
    int32_t sampleFmt = 1;  // OH_OS_AUDIO_SAMPLE_FORMAT，默认 S16LE
    bool eosOut = false;
    bool failed = false;
    std::string err;
};

void OnDecError(OH_AVCodec *codec, int32_t errCode, void *userData)
{
    (void)codec;
    DecCtx *c = static_cast<DecCtx *>(userData);
    if (c == nullptr) {
        return;
    }
    std::lock_guard<std::mutex> lk(c->mtx);
    c->failed = true;
    c->err = "音频解码器错误 " + std::to_string(errCode);
    c->cv.notify_all();
}

void OnDecFormat(OH_AVCodec *codec, OH_AVFormat *format, void *userData)
{
    (void)codec;
    DecCtx *c = static_cast<DecCtx *>(userData);
    if (c == nullptr || format == nullptr) {
        return;
    }
    int32_t ch = c->ch;
    int32_t fmt = c->sampleFmt;
    OH_AVFormat_GetIntValue(format, OH_MD_KEY_AUD_CHANNEL_COUNT, &ch);
    OH_AVFormat_GetIntValue(format, OH_MD_KEY_AUDIO_SAMPLE_FORMAT, &fmt);
    std::lock_guard<std::mutex> lk(c->mtx);
    if (ch > 0) {
        c->ch = ch;
    }
    if (fmt >= 0) {
        c->sampleFmt = fmt;
    }
}

void OnDecNeedInput(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData)
{
    (void)codec;
    DecCtx *c = static_cast<DecCtx *>(userData);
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
    DecCtx *c = static_cast<DecCtx *>(userData);
    if (c == nullptr || buffer == nullptr) {
        return;
    }
    OH_AVCodecBufferAttr attr;
    std::memset(&attr, 0, sizeof(attr));
    OH_AVBuffer_GetBufferAttr(buffer, &attr);
    const bool isEos = (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0;
    if (!isEos && attr.size > 0 && (attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) == 0) {
        const uint8_t *raw = OH_AVBuffer_GetAddr(buffer);
        int32_t ch = 1;
        int32_t sampleFmt = 1;
        {
            std::lock_guard<std::mutex> lk(c->mtx);
            ch = c->ch > 0 ? c->ch : 1;
            sampleFmt = c->sampleFmt;
        }
        if (raw != nullptr) {
            std::lock_guard<std::mutex> lk(c->mtx);
            if (sampleFmt == 4) {  // SAMPLE_F32LE → int16
                int32_t n = attr.size / 4;
                const float *f = reinterpret_cast<const float *>(raw);
                size_t base = c->pcm.size();
                c->pcm.resize(base + static_cast<size_t>(n));
                for (int32_t i = 0; i < n; i++) {
                    float v = f[i] * 32768.0f;
                    if (v > 32767.0f) {
                        v = 32767.0f;
                    }
                    if (v < -32768.0f) {
                        v = -32768.0f;
                    }
                    c->pcm[base + i] = static_cast<int16_t>(std::lround(v));
                }
            } else {
                const int16_t *pcm = reinterpret_cast<const int16_t *>(raw);
                int32_t n = attr.size / 2;
                c->pcm.insert(c->pcm.end(), pcm, pcm + n);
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

// 解码文件音轨到交错 int16 PCM；无音轨返回 false 且 err 含 "no audio"
bool DecodeAudioToPcm(const std::string &path, PcmData &out, std::string &err)
{
    err.clear();
    out.samples.clear();
    out.sr = 44100;
    out.ch = 2;
    int32_t fd = open(path.c_str(), O_RDONLY);
    if (fd < 0) {
        err = "无法打开音频源";
        return false;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size <= 0) {
        close(fd);
        err = "无法读取音频源";
        return false;
    }
    OH_AVSource *source = OH_AVSource_CreateWithFD(fd, 0, st.st_size);
    if (source == nullptr) {
        close(fd);
        err = "音频源解析失败";
        return false;
    }
    int32_t trackCount = 0;
    OH_AVFormat *sf = OH_AVSource_GetSourceFormat(source);
    if (sf == nullptr) {
        OH_AVSource_Destroy(source);
        close(fd);
        err = "音频源格式读取失败";
        return false;
    }
    OH_AVFormat_GetIntValue(sf, OH_MD_KEY_TRACK_COUNT, &trackCount);
    OH_AVFormat_Destroy(sf);
    if (trackCount <= 0) {
        OH_AVSource_Destroy(source);
        close(fd);
        err = "no audio";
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
        OH_AVFormat_Destroy(tf);
        if (type == MEDIA_TYPE_AUD) {
            audTrack = i;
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
        err = "音轨格式读取失败";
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
    if (chn <= 0 || chn > 8) {
        chn = 2;
    }
    if (maxIn <= 0 || maxIn > 262144) {
        maxIn = 8192;
    }
    if (mime == nullptr) {
        OH_AVFormat_Destroy(tf);
        OH_AVSource_Destroy(source);
        close(fd);
        err = "音轨缺少编码信息";
        return false;
    }
    std::string mimeStr(mime);

    OH_AVFormat *fmt = OH_AVFormat_Create();
    OH_AVFormat_SetStringValue(fmt, OH_MD_KEY_CODEC_MIME, mimeStr.c_str());
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUD_SAMPLE_RATE, sr);
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUD_CHANNEL_COUNT, chn);
    {
        uint8_t *csd = nullptr;
        size_t csdLen = 0;
        if (OH_AVFormat_GetBuffer(tf, OH_MD_KEY_CODEC_CONFIG, &csd, &csdLen) && csd != nullptr &&
            csdLen > 0) {
            OH_AVFormat_SetBuffer(fmt, OH_MD_KEY_CODEC_CONFIG, csd, csdLen);
        }
    }
    OH_AVFormat_Destroy(tf);

    DecCtx ctx;
    ctx.ch = chn;

    OH_AVCodec *dec = OH_AudioCodec_CreateByMime(mimeStr.c_str(), false);
    if (dec == nullptr) {
        OH_AVFormat_Destroy(fmt);
        OH_AVSource_Destroy(source);
        close(fd);
        err = "创建音频解码器失败";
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
        err = "音频解码器启动失败";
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
        err = "解封装器创建失败";
        return false;
    }

    OH_AVBuffer *inSample = OH_AVBuffer_Create(maxIn);
    bool ok = true;
    if (inSample == nullptr) {
        ok = false;
        err = "分配音频样本缓冲失败";
    }
    while (ok && !IsCancelRequested()) {
        OH_AVCodecBufferAttr sAttr;
        std::memset(&sAttr, 0, sizeof(sAttr));
        sAttr.size = maxIn;
        OH_AVBuffer_SetBufferAttr(inSample, &sAttr);
        OH_AVErrCode rc = OH_AVDemuxer_ReadSampleBuffer(demuxer, audTrack, inSample);
        if (rc != AV_ERR_OK) {
            break;
        }
        OH_AVBuffer_GetBufferAttr(inSample, &sAttr);
        uint32_t idx = 0;
        OH_AVBuffer *dstBuf = nullptr;
        {
            std::unique_lock<std::mutex> lk(ctx.mtx);
            if (!ctx.cv.wait_for(lk, std::chrono::seconds(5), [&]() {
                    return !ctx.inIdx.empty() || ctx.failed;
                })) {
                ok = false;
                err = "等待解码输入超时";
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
            err = "获取解码输入缓冲失败";
            break;
        }
        uint8_t *src = OH_AVBuffer_GetAddr(inSample);
        uint8_t *dst = OH_AVBuffer_GetAddr(dstBuf);
        int32_t cap = OH_AVBuffer_GetCapacity(dstBuf);
        if (src == nullptr || dst == nullptr || sAttr.size > cap) {
            ok = false;
            err = "解码缓冲大小不匹配";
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
            break;
        }
    }
    if (IsCancelRequested()) {
        ok = false;
        err = "cancelled";
    }
    if (ok && inSample != nullptr) {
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
            OH_AudioCodec_PushInputBuffer(dec, idx);
        }
    }
    if (inSample != nullptr) {
        OH_AVBuffer_Destroy(inSample);
    }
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
        return false;
    }
    int32_t realCh = 0;
    {
        std::lock_guard<std::mutex> lk(ctx.mtx);
        realCh = ctx.ch;
    }
    if (ctx.pcm.empty()) {
        err = "解码结果为空";
        return false;
    }
    out.samples = std::move(ctx.pcm);
    out.sr = sr > 0 ? sr : 44100;
    out.ch = realCh > 0 ? realCh : chn;
    return true;
}

void ApplyVolumePcm(std::vector<int16_t> &pcm, double gain)
{
    if (pcm.empty() || gain < 0.0 || std::fabs(gain - 1.0) < 0.005) {
        return;
    }
    if (gain > 3.0) {
        gain = 3.0;
    }
    for (auto &s : pcm) {
        int32_t v = static_cast<int32_t>(std::lround(s * gain));
        if (v > 32767) {
            v = 32767;
        }
        if (v < -32768) {
            v = -32768;
        }
        s = static_cast<int16_t>(v);
    }
}

// WSOLA-lite 变速：保音调；speed>1 加快（样本变少），<1 放慢
void TimestretchPcm(std::vector<int16_t> &pcm, int32_t ch, double speed)
{
    if (ch <= 0 || pcm.empty()) {
        return;
    }
    if (speed < 0.25 || speed > 4.0 || std::fabs(speed - 1.0) < 0.01) {
        return;
    }
    const int64_t inFrames = static_cast<int64_t>(pcm.size()) / ch;
    const int32_t win = 2048;
    const int32_t cf = 1024;
    const int32_t search = 384;
    const int32_t step = 16;
    if (inFrames < win * 2 + search * 2) {
        return;
    }
    const int64_t targetFrames = static_cast<int64_t>(static_cast<double>(inFrames) / speed);
    if (targetFrames < win) {
        return;
    }
    std::vector<int16_t> out(pcm.begin(), pcm.begin() + win * ch);
    int64_t outFrames = win;
    int64_t lastBest = 0;
    while (outFrames < targetFrames) {
        const int64_t ideal = lastBest + static_cast<int64_t>((win - cf) * speed);
        if (ideal + win + search >= inFrames) {
            break;
        }
        int64_t lo = ideal - search;
        int64_t hi = ideal + search;
        if (lo < lastBest + 1) {
            lo = lastBest + 1;
        }
        if (hi > inFrames - win - 1) {
            hi = inFrames - win - 1;
        }
        if (lo > hi) {
            break;
        }
        int64_t best = lo;
        int64_t bestScore = std::numeric_limits<int64_t>::min();
        const int16_t *tail = out.data() + (outFrames - cf) * ch;
        for (int64_t cand = lo; cand <= hi; cand += step) {
            const int16_t *ip = pcm.data() + cand * ch;
            int64_t score = 0;
            for (int32_t i = 0; i < cf; i += 4) {
                int32_t om = 0;
                int32_t im = 0;
                for (int32_t k = 0; k < ch; k++) {
                    om += tail[static_cast<size_t>(i) * ch + k];
                    im += ip[static_cast<size_t>(i) * ch + k];
                }
                score += static_cast<int64_t>(om) * im;
            }
            if (score > bestScore) {
                bestScore = score;
                best = cand;
            }
        }
        for (int32_t i = 0; i < cf; i++) {
            const double w = (i + 1.0) / cf;
            int16_t *o = out.data() + (outFrames - cf + i) * ch;
            const int16_t *ip = pcm.data() + (best + i) * ch;
            for (int32_t k = 0; k < ch; k++) {
                o[k] = static_cast<int16_t>(std::lround((1.0 - w) * o[k] + w * ip[k]));
            }
        }
        const int64_t newCount = win - cf;
        out.resize(static_cast<size_t>(outFrames + newCount) * ch);
        std::memcpy(out.data() + outFrames * ch, pcm.data() + (best + cf) * ch,
                    static_cast<size_t>(newCount) * ch * 2);
        outFrames += newCount;
        lastBest = best;
    }
    if (outFrames > targetFrames) {
        out.resize(static_cast<size_t>(targetFrames) * ch);
    }
    pcm = std::move(out);
}

// 线性插值重采样
void ResamplePcm(std::vector<int16_t> &pcm, int32_t ch, int32_t fromSr, int32_t toSr)
{
    if (ch <= 0 || fromSr <= 0 || toSr <= 0 || fromSr == toSr || pcm.empty()) {
        return;
    }
    const int64_t inFrames = static_cast<int64_t>(pcm.size()) / ch;
    const int64_t outFrames =
        static_cast<int64_t>(std::llround(static_cast<double>(inFrames) * toSr / fromSr));
    if (outFrames <= 0) {
        return;
    }
    std::vector<int16_t> out(static_cast<size_t>(outFrames) * ch);
    const double stride = static_cast<double>(fromSr) / toSr;
    for (int64_t i = 0; i < outFrames; i++) {
        const double sp = i * stride;
        int64_t i0 = static_cast<int64_t>(sp);
        const double frac = sp - i0;
        int64_t i1 = i0 + 1;
        if (i0 >= inFrames) {
            i0 = inFrames - 1;
        }
        if (i1 >= inFrames) {
            i1 = inFrames - 1;
        }
        for (int32_t k = 0; k < ch; k++) {
            const double v = pcm[static_cast<size_t>(i0) * ch + k] * (1.0 - frac) +
                             pcm[static_cast<size_t>(i1) * ch + k] * frac;
            out[static_cast<size_t>(i) * ch + k] = static_cast<int16_t>(std::lround(v));
        }
    }
    pcm = std::move(out);
}

void ConvertChannels(std::vector<int16_t> &pcm, int32_t &ch, int32_t targetCh)
{
    if (ch == targetCh || targetCh <= 0 || ch <= 0 || pcm.empty()) {
        return;
    }
    const int64_t inFrames = static_cast<int64_t>(pcm.size()) / ch;
    std::vector<int16_t> out(static_cast<size_t>(inFrames) * targetCh);
    if (ch == 1) {
        for (int64_t i = 0; i < inFrames; i++) {
            for (int32_t k = 0; k < targetCh; k++) {
                out[static_cast<size_t>(i) * targetCh + k] = pcm[static_cast<size_t>(i)];
            }
        }
    } else if (targetCh == 1) {
        for (int64_t i = 0; i < inFrames; i++) {
            int32_t sum = 0;
            for (int32_t k = 0; k < ch; k++) {
                sum += pcm[static_cast<size_t>(i) * ch + k];
            }
            out[static_cast<size_t>(i)] = static_cast<int16_t>(sum / ch);
        }
    } else if (ch == 2 && targetCh == 2) {
        // 不会走到（ch==targetCh 已排除）
    } else {
        // 通用：前 targetCh 声道直拷
        const int32_t copyCh = ch < targetCh ? ch : targetCh;
        for (int64_t i = 0; i < inFrames; i++) {
            for (int32_t k = 0; k < copyCh; k++) {
                out[static_cast<size_t>(i) * targetCh + k] =
                    pcm[static_cast<size_t>(i) * ch + k];
            }
            for (int32_t k = copyCh; k < targetCh; k++) {
                out[static_cast<size_t>(i) * targetCh + k] = 0;
            }
        }
    }
    pcm = std::move(out);
    ch = targetCh;
}

// 循环/裁剪到目标帧数
void FitLoop(std::vector<int16_t> &pcm, int32_t ch, int64_t targetFrames)
{
    if (ch <= 0 || targetFrames <= 0) {
        return;
    }
    const int64_t cur = static_cast<int64_t>(pcm.size()) / ch;
    if (cur <= 0) {
        pcm.assign(static_cast<size_t>(targetFrames) * ch, 0);
        return;
    }
    if (cur > targetFrames) {
        pcm.resize(static_cast<size_t>(targetFrames) * ch);
        return;
    }
    std::vector<int16_t> out(static_cast<size_t>(targetFrames) * ch);
    for (int64_t f = 0; f < targetFrames; f++) {
        const int64_t src = (f % cur) * ch;
        std::memcpy(out.data() + f * ch, pcm.data() + src, static_cast<size_t>(ch) * 2);
    }
    pcm = std::move(out);
}

void MixInto(std::vector<int16_t> &dst, const std::vector<int16_t> &src)
{
    const size_t n = std::min(dst.size(), src.size());
    for (size_t i = 0; i < n; i++) {
        int32_t v = static_cast<int32_t>(dst[i]) + static_cast<int32_t>(src[i]);
        if (v > 32767) {
            v = 32767;
        }
        if (v < -32768) {
            v = -32768;
        }
        dst[i] = static_cast<int16_t>(v);
    }
}

// ==================== AAC 编码 + m4a 封装 ====================

struct EncCtx {
    std::mutex mtx;
    std::condition_variable cv;
    std::vector<uint32_t> inIdx;
    std::vector<OH_AVBuffer *> inBuf;
    std::vector<std::vector<uint8_t>> frames;
    std::vector<int64_t> ptsUs;
    std::vector<uint8_t> csd;
    bool sawCsd = false;
    bool eosOut = false;
    bool failed = false;
    std::string err;
};

void OnEncError(OH_AVCodec *codec, int32_t errCode, void *userData)
{
    (void)codec;
    EncCtx *c = static_cast<EncCtx *>(userData);
    if (c == nullptr) {
        return;
    }
    std::lock_guard<std::mutex> lk(c->mtx);
    c->failed = true;
    c->err = "AAC 编码器错误 " + std::to_string(errCode);
    c->cv.notify_all();
}

void OnEncFormat(OH_AVCodec *codec, OH_AVFormat *format, void *userData)
{
    (void)codec;
    (void)format;
    (void)userData;
}

void OnEncNeedInput(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData)
{
    (void)codec;
    EncCtx *c = static_cast<EncCtx *>(userData);
    if (c == nullptr) {
        return;
    }
    std::lock_guard<std::mutex> lk(c->mtx);
    c->inIdx.push_back(index);
    c->inBuf.push_back(buffer);
    c->cv.notify_all();
}

void OnEncNewOutput(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData)
{
    EncCtx *c = static_cast<EncCtx *>(userData);
    if (c == nullptr || buffer == nullptr) {
        return;
    }
    OH_AVCodecBufferAttr attr;
    std::memset(&attr, 0, sizeof(attr));
    OH_AVBuffer_GetBufferAttr(buffer, &attr);
    const bool isEos = (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0;
    if (attr.size > 0) {
        const uint8_t *d = OH_AVBuffer_GetAddr(buffer);
        if (d != nullptr) {
            std::lock_guard<std::mutex> lk(c->mtx);
            if ((attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) != 0 && !c->sawCsd) {
                c->csd.assign(d, d + attr.size);
                c->sawCsd = true;
            } else {
                c->frames.emplace_back(d, d + attr.size);
                c->ptsUs.push_back(attr.pts);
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

static std::string EncodeAacM4aInner(const std::vector<int16_t> &pcm, int32_t sr, int32_t ch,
                                     const std::string &dstPath, const ProgressFn &onProgress);
static std::string EncodeAacM4a(const std::vector<int16_t> &pcm, int32_t sr, int32_t ch,
                                 const std::string &dstPath, const ProgressFn &onProgress)
{
    std::string r = EncodeAacM4aInner(pcm, sr, ch, dstPath, onProgress);
    if (r.find("AAC 编码器启动失败(") != std::string::npos && sr != 44100) {
        std::vector<int16_t> w = pcm;
        ResamplePcm(w, ch, sr, 44100);
        std::string r2 = EncodeAacM4aInner(w, 44100, ch, dstPath, onProgress);
        if (r2.find("AAC 编码器启动失败(") == std::string::npos) {
            return r2;
        }
    }
    return r;
}

static std::string EncodeAacM4aInner(const std::vector<int16_t> &pcm, int32_t sr, int32_t ch,
                                     const std::string &dstPath, const ProgressFn &onProgress)
{
    if (pcm.empty() || sr <= 0 || ch <= 0) {
        return "无音频数据";
    }
    OH_AVCodec *enc = OH_AudioCodec_CreateByMime(OH_AVCODEC_MIMETYPE_AUDIO_AAC, true);
    if (enc == nullptr) {
        return "创建 AAC 编码器失败";
    }
    OH_AVFormat *fmt = OH_AVFormat_Create();
    OH_AVFormat_SetStringValue(fmt, OH_MD_KEY_CODEC_MIME, OH_AVCODEC_MIMETYPE_AUDIO_AAC);
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUD_SAMPLE_RATE, sr);
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUD_CHANNEL_COUNT, ch);
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUDIO_SAMPLE_FORMAT, 1);  // SAMPLE_S16LE
    OH_AVFormat_SetLongValue(fmt, OH_MD_KEY_BITRATE, 128000);

    EncCtx ctx;
    OH_AVCodecCallback cb;
    cb.onError = OnEncError;
    cb.onStreamChanged = OnEncFormat;
    cb.onNeedInputBuffer = OnEncNeedInput;
    cb.onNewOutputBuffer = OnEncNewOutput;
    OH_AVErrCode e1 = OH_AudioCodec_RegisterCallback(enc, cb, &ctx);
    OH_AVErrCode e2 = (e1 == AV_ERR_OK) ? OH_AudioCodec_Configure(enc, fmt) : e1;
    OH_AVErrCode e3 = (e2 == AV_ERR_OK) ? OH_AudioCodec_Prepare(enc) : e2;
    OH_AVErrCode e4 = (e3 == AV_ERR_OK) ? OH_AudioCodec_Start(enc) : e3;
    if (e4 != AV_ERR_OK) {
        OH_AVFormat_Destroy(fmt);
        OH_AudioCodec_Destroy(enc);
        return "AAC 编码器启动失败(" + std::to_string((int)e1) + "," + std::to_string((int)e2) + ","
               + std::to_string((int)e3) + "," + std::to_string((int)e4) + " sr=" + std::to_string(sr)
               + " ch=" + std::to_string(ch) + " n=" + std::to_string(pcm.size()) + ")";
    }
    OH_AVFormat_Destroy(fmt);

    const int64_t totalFrames = static_cast<int64_t>(pcm.size()) / ch;
    int64_t fed = 0;
    bool inputEos = false;
    std::string err;
    while (!IsCancelRequested()) {
        uint32_t idx = 0;
        OH_AVBuffer *buf = nullptr;
        {
            std::unique_lock<std::mutex> lk(ctx.mtx);
            if (!ctx.cv.wait_for(lk, std::chrono::seconds(5), [&]() {
                    return !ctx.inIdx.empty() || ctx.failed;
                })) {
                err = "等待编码输入超时";
                break;
            }
            if (ctx.failed) {
                err = ctx.err;
                break;
            }
            idx = ctx.inIdx.front();
            ctx.inIdx.erase(ctx.inIdx.begin());
            buf = ctx.inBuf.front();
            ctx.inBuf.erase(ctx.inBuf.begin());
        }
        if (buf == nullptr) {
            buf = OH_AudioCodec_GetInputBuffer(enc, idx);
        }
        if (buf == nullptr) {
            err = "获取编码输入缓冲失败";
            break;
        }
        int32_t cap = OH_AVBuffer_GetCapacity(buf);
        if (cap <= 0) {
            cap = 8192;
        }
        int32_t chunkFrames = cap / (2 * ch);
        if (chunkFrames <= 0) {
            err = "编码输入缓冲过小";
            break;
        }
        const int32_t take = static_cast<int32_t>(std::min<int64_t>(chunkFrames, totalFrames - fed));
        OH_AVCodecBufferAttr a;
        std::memset(&a, 0, sizeof(a));
        a.offset = 0;
        a.pts = fed * 1000000LL / sr;
        if (take <= 0) {
            a.size = 0;
            a.flags = AVCODEC_BUFFER_FLAGS_EOS;
            inputEos = true;
        } else {
            a.size = take * ch * 2;
            a.flags = AVCODEC_BUFFER_FLAGS_NONE;
            std::memcpy(OH_AVBuffer_GetAddr(buf), pcm.data() + fed * ch, static_cast<size_t>(a.size));
        }
        OH_AVBuffer_SetBufferAttr(buf, &a);
        if (OH_AudioCodec_PushInputBuffer(enc, idx) != AV_ERR_OK) {
            err = "编码输入提交失败";
            break;
        }
        if (inputEos) {
            break;
        }
        fed += take;
    }
    {
        std::unique_lock<std::mutex> lk(ctx.mtx);
        ctx.cv.wait_for(lk, std::chrono::seconds(15), [&]() {
            return ctx.eosOut || ctx.failed;
        });
        if (ctx.failed && err.empty()) {
            err = ctx.err;
        }
    }
    OH_AudioCodec_Stop(enc);
    OH_AudioCodec_Destroy(enc);
    if (IsCancelRequested()) {
        return "cancelled";
    }
    if (!err.empty()) {
        return err;
    }
    if (ctx.frames.empty()) {
        return "AAC 编码输出为空";
    }
    // csd 兜底：手工构造 AudioSpecificConfig（AAC-LC）
    std::vector<uint8_t> csd = ctx.csd;
    if (csd.empty()) {
        static const int32_t SR_TAB[] = {96000, 88200, 64000, 48000, 44100,
                                         32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350};
        int32_t srIdx = 4;
        for (int32_t i = 0; i < 13; i++) {
            if (sr == SR_TAB[i]) {
                srIdx = i;
                break;
            }
        }
        int32_t chCfg = ch;
        if (chCfg > 6) {
            chCfg = 6;
        }
        const uint32_t asc = (2u << 11) | (static_cast<uint32_t>(srIdx) << 7) |
                             (static_cast<uint32_t>(chCfg) << 3);
        csd.push_back(static_cast<uint8_t>(asc >> 8));
        csd.push_back(static_cast<uint8_t>(asc & 0xFF));
    }

    int dstFd = open(dstPath.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (dstFd < 0) {
        return "无法创建输出音频文件";
    }
    OH_AVMuxer *muxer = OH_AVMuxer_Create(dstFd, static_cast<OH_AVOutputFormat>(6));  // M4A
    if (muxer == nullptr) {
        close(dstFd);
        return "创建 m4a 封装器失败";
    }
    OH_AVFormat *tf = OH_AVFormat_Create();
    OH_AVFormat_SetStringValue(tf, OH_MD_KEY_CODEC_MIME, OH_AVCODEC_MIMETYPE_AUDIO_AAC);
    OH_AVFormat_SetIntValue(tf, OH_MD_KEY_AUD_SAMPLE_RATE, sr);
    OH_AVFormat_SetIntValue(tf, OH_MD_KEY_AUD_CHANNEL_COUNT, ch);
    OH_AVFormat_SetLongValue(tf, OH_MD_KEY_BITRATE, 128000);
    OH_AVFormat_SetBuffer(tf, OH_MD_KEY_CODEC_CONFIG, csd.data(), csd.size());
    int32_t muxTrack = -1;
    std::string muxErr;
    if (OH_AVMuxer_AddTrack(muxer, &muxTrack, tf) != AV_ERR_OK || muxTrack < 0) {
        muxErr = "添加音轨失败";
    }
    OH_AVFormat_Destroy(tf);
    if (muxErr.empty() && OH_AVMuxer_Start(muxer) != AV_ERR_OK) {
        muxErr = "m4a 封装器启动失败";
    }
    if (muxErr.empty()) {
        const size_t n = ctx.frames.size();
        for (size_t i = 0; i < n && !IsCancelRequested(); i++) {
            OH_AVBuffer *wb = OH_AVBuffer_Create(ctx.frames[i].size());
            if (wb == nullptr) {
                muxErr = "分配封装缓冲失败";
                break;
            }
            std::memcpy(OH_AVBuffer_GetAddr(wb), ctx.frames[i].data(), ctx.frames[i].size());
            int64_t pts = ctx.ptsUs[i];
            if (pts <= 0) {
                pts = static_cast<int64_t>(i) * 1024LL * 1000000LL / sr;
            }
            OH_AVCodecBufferAttr a;
            std::memset(&a, 0, sizeof(a));
            a.size = static_cast<int32_t>(ctx.frames[i].size());
            a.pts = pts;
            a.flags = AVCODEC_BUFFER_FLAGS_NONE;
            OH_AVBuffer_SetBufferAttr(wb, &a);
            if (OH_AVMuxer_WriteSampleBuffer(muxer, static_cast<uint32_t>(muxTrack), wb) != AV_ERR_OK) {
                OH_AVBuffer_Destroy(wb);
                muxErr = "写入音频样本失败";
                break;
            }
            OH_AVBuffer_Destroy(wb);
            if (onProgress) {
                onProgress(static_cast<int>(i * 100 / n));
            }
        }
    }
    OH_AVMuxer_Stop(muxer);
    OH_AVMuxer_Destroy(muxer);
    close(dstFd);
    if (IsCancelRequested()) {
        return "cancelled";
    }
    return muxErr;
}

}  // namespace

std::string Mp4Transform(const std::string &srcPath, const std::string &dstPath,
                         int32_t rotateDeg, bool mirrorH, const ProgressFn &onProgress)
{
    int32_t deg = ((rotateDeg % 360) + 360) % 360;
    if (deg != 0 && deg != 90 && deg != 180 && deg != 270) {
        return "旋转角度仅支持 0/90/180/270";
    }
    int srcFd = open(srcPath.c_str(), O_RDONLY);
    if (srcFd < 0) {
        return "无法打开源文件";
    }
    struct stat st;
    if (fstat(srcFd, &st) != 0 || st.st_size <= 0) {
        close(srcFd);
        return "无法读取源文件";
    }
    const int64_t fileSize = st.st_size;

    // 1. 顶层扫描找 moov
    int64_t moovOff = -1;
    int64_t moovSize = 0;
    {
        int64_t pos = 0;
        while (pos + 8 <= fileSize) {
            int64_t sz = 0;
            uint32_t tp = 0;
            if (!ReadBoxHdr(srcFd, pos, fileSize, sz, tp)) {
                break;
            }
            if (tp == MakeType('m', 'o', 'o', 'v')) {
                moovOff = pos;
                moovSize = sz;
                break;
            }
            pos += sz;
        }
    }
    if (moovOff < 0 || moovSize < 8 || moovOff + moovSize > fileSize) {
        close(srcFd);
        return "未找到 moov，非标准 MP4";
    }
    // 2. 读入 moov
    std::vector<uint8_t> moov(static_cast<size_t>(moovSize));
    if (pread(srcFd, moov.data(), moovSize, moovOff) != moovSize) {
        close(srcFd);
        return "读取 moov 失败";
    }
    // 3. 定位视频轨 tkhd
    int64_t tkhdPos = -1;
    {
        /* moov 内含 8 字节 box 头，子 box 从 8 开始 */
        int64_t pos = 8;
        while (tkhdPos < 0 && pos + 8 <= moovSize) {
            int64_t sz = 0;
            uint32_t tp = 0;
            if (!NextChild(moov, pos, moovSize, sz, tp)) {
                break;
            }
            if (tp == MakeType('t', 'r', 'a', 'k')) {
                int64_t tkhd = -1;
                bool isVideo = false;
                int64_t p2 = pos + 8;
                while (p2 + 8 <= pos + sz) {
                    int64_t s2 = 0;
                    uint32_t t2 = 0;
                    if (!NextChild(moov, p2, pos + sz, s2, t2)) {
                        break;
                    }
                    if (t2 == MakeType('t', 'k', 'h', 'd')) {
                        tkhd = p2;
                    } else if (t2 == MakeType('m', 'd', 'i', 'a')) {
                        int64_t p3 = p2 + 8;
                        while (p3 + 8 <= p2 + s2) {
                            int64_t s3 = 0;
                            uint32_t t3 = 0;
                            if (!NextChild(moov, p3, p2 + s2, s3, t3)) {
                                break;
                            }
                            if (t3 == MakeType('h', 'd', 'l', 'r')) {
                                const int64_t hp = p3 + 8;  // hdlr payload 起点
                                if (hp + 12 <= p3 + s3 &&
                                    std::memcmp(moov.data() + hp + 8, "vide", 4) == 0) {
                                    isVideo = true;
                                }
                            }
                            p3 += s3;
                        }
                    }
                    p2 += s2;
                }
                if (isVideo && tkhd >= 0) {
                    tkhdPos = tkhd;
                }
            }
            pos += sz;
        }
    }
    if (tkhdPos < 0) {
        close(srcFd);
        return "未找到视频轨";
    }
    // 4. 计算 tkhd 矩阵偏移（v0: 头 8 + vf 4 + 20 + 8 + 8 = 48；v1: 60）
    const uint8_t ver = moov[static_cast<size_t>(tkhdPos) + 8];
    const int64_t matrixOff = tkhdPos + (ver == 1 ? 60 : 48);
    if (matrixOff + 36 > moovSize) {
        close(srcFd);
        return "tkhd 结构异常";
    }
    // 5. 目标矩阵：先镜像再旋转（F = R·M）
    int32_t a = 1;
    int32_t b = 0;
    int32_t c = 0;
    int32_t d = 1;
    const int32_t q = deg / 90;
    if (q == 1) {
        a = 0;
        b = 1;
        c = -1;
        d = 0;
    } else if (q == 2) {
        a = -1;
        b = 0;
        c = 0;
        d = -1;
    } else if (q == 3) {
        a = 0;
        b = -1;
        c = 1;
        d = 0;
    }
    if (mirrorH) {
        a = -a;
        b = -b;
    }
    uint32_t mat[9] = {0};
    mat[0] = a > 0 ? FIXED_ONE : (a < 0 ? FIXED_NEG_ONE : 0);
    mat[1] = b > 0 ? FIXED_ONE : (b < 0 ? FIXED_NEG_ONE : 0);
    mat[2] = 0;  // u
    mat[3] = c > 0 ? FIXED_ONE : (c < 0 ? FIXED_NEG_ONE : 0);
    mat[4] = d > 0 ? FIXED_ONE : (d < 0 ? FIXED_NEG_ONE : 0);
    mat[5] = 0;  // v
    mat[6] = 0;  // w
    mat[7] = 0;  // x
    mat[8] = FIXED_PERSP;
    uint8_t patch[36];
    for (int i = 0; i < 9; i++) {
        patch[i * 4] = static_cast<uint8_t>(mat[i] >> 24);
        patch[i * 4 + 1] = static_cast<uint8_t>(mat[i] >> 16);
        patch[i * 4 + 2] = static_cast<uint8_t>(mat[i] >> 8);
        patch[i * 4 + 3] = static_cast<uint8_t>(mat[i]);
    }
    const int64_t patchOff = moovOff + matrixOff;
    const int64_t patchEnd = patchOff + 36;

    // 6. 流式复制 + 打补丁
    int dstFd = open(dstPath.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (dstFd < 0) {
        close(srcFd);
        return "无法创建输出文件";
    }
    std::vector<uint8_t> buf(1 << 20);
    int64_t copied = 0;
    int32_t lastProgress = -1;
    std::string err;
    while (copied < fileSize && !IsCancelRequested()) {
        const int64_t chunk = std::min<int64_t>(static_cast<int64_t>(buf.size()), fileSize - copied);
        if (pread(srcFd, buf.data(), chunk, copied) != chunk) {
            err = "复制中断";
            break;
        }
        if (patchOff < copied + chunk && patchEnd > copied) {
            const int64_t s = std::max<int64_t>(patchOff, copied);
            const int64_t e = std::min<int64_t>(patchEnd, copied + chunk);
            if (e > s) {
                std::memcpy(buf.data() + (s - copied), patch + (s - patchOff),
                            static_cast<size_t>(e - s));
            }
        }
        int64_t wrote = 0;
        while (wrote < chunk) {
            const ssize_t w = write(dstFd, buf.data() + wrote, chunk - wrote);
            if (w <= 0) {
                err = "写入失败";
                break;
            }
            wrote += w;
        }
        if (!err.empty()) {
            break;
        }
        copied += chunk;
        if (onProgress) {
            int32_t p = static_cast<int32_t>(copied * 100 / fileSize);
            if (p != lastProgress) {
                lastProgress = p;
                onProgress(p);
            }
        }
    }
    close(dstFd);
    close(srcFd);
    if (IsCancelRequested()) {
        return "cancelled";
    }
    return err;
}

std::string MixAudioMedia(const std::string &videoPath, const std::string &bgmPath,
                          const std::string &dstPath, int32_t volumePct, int32_t bgmVolumePct,
                          int32_t speedPct, int32_t bgmFadeInMs, int32_t bgmFadeOutMs,
                          const ProgressFn &onProgress)
{
    const double speed = speedPct > 0 ? speedPct / 100.0 : 1.0;
    if (volumePct < 0) {
        volumePct = 100;
    }
    if (bgmVolumePct < 0) {
        bgmVolumePct = 100;
    }
    if (onProgress) {
        onProgress(2);
    }
    // 1. 探测视频时长（BGM 兜底时长用）
    int64_t videoDurUs = 0;
    {
        int fd = open(videoPath.c_str(), O_RDONLY);
        if (fd >= 0) {
            struct stat st;
            if (fstat(fd, &st) == 0 && st.st_size > 0) {
                OH_AVSource *src = OH_AVSource_CreateWithFD(fd, 0, st.st_size);
                if (src != nullptr) {
                    OH_AVFormat *sf = OH_AVSource_GetSourceFormat(src);
                    if (sf != nullptr) {
                        OH_AVFormat_GetLongValue(sf, OH_MD_KEY_DURATION, &videoDurUs);
                        OH_AVFormat_Destroy(sf);
                    }
                    OH_AVSource_Destroy(src);
                }
            }
            close(fd);
        }
    }
    // 2. 解码主音轨（无音轨不视为错误，BGM 可单独成轨）
    PcmData main;
    bool hasMain = false;
    std::string err;
    if (!videoPath.empty()) {
        hasMain = DecodeAudioToPcm(videoPath, main, err);
        if (!hasMain && err.find("no audio") == std::string::npos) {
            OH_LOG_Print(LOG_APP, LOG_WARN, 0x3200, "ShiYiEdit",
                         "main audio decode fail, fallback to bgm only: %{public}s", err.c_str());
        }
    }
    if (IsCancelRequested()) {
        return "cancelled";
    }
    if (onProgress) {
        onProgress(hasMain ? 40 : 10);
    }
    // 3. 主音轨变速（保音调）
    if (hasMain && std::fabs(speed - 1.0) >= 0.01) {
        TimestretchPcm(main.samples, main.ch, speed);
    }
    // 4. 主音轨音量（混 BGM 前施加，只作用于原声）
    if (hasMain) {
        ApplyVolumePcm(main.samples, volumePct / 100.0);
        if (main.ch > 2) {
            ConvertChannels(main.samples, main.ch, 2);
        }
    }
    // 5. BGM
    if (!bgmPath.empty()) {
        PcmData bgm;
        std::string berr;
        if (DecodeAudioToPcm(bgmPath, bgm, berr)) {
            ApplyVolumePcm(bgm.samples, bgmVolumePct / 100.0);
            int32_t outSr = 0;
            int32_t outCh = 0;
            int64_t targetFrames = 0;
            if (hasMain) {
                outSr = main.sr;
                outCh = main.ch;
                targetFrames = static_cast<int64_t>(main.samples.size()) / main.ch;
            } else {
                outSr = bgm.sr;
                outCh = bgm.ch > 2 ? 2 : bgm.ch;
                if (bgm.ch != outCh) {
                    ConvertChannels(bgm.samples, bgm.ch, outCh);
                }
                targetFrames = static_cast<int64_t>(
                    static_cast<double>(videoDurUs) / 1000000.0 / speed * outSr + 0.5);
                main.sr = outSr;
                main.ch = outCh;
            }
            if (hasMain) {
                if (bgm.ch != outCh) {
                    ConvertChannels(bgm.samples, bgm.ch, outCh);
                }
                if (bgm.sr != outSr) {
                    ResamplePcm(bgm.samples, outCh, bgm.sr, outSr);
                }
            }
            FitLoop(bgm.samples, outCh, targetFrames);
            /* BGM 淡入/淡出：按输出帧数施加线性增益包络 */
            if (bgmFadeInMs > 0 || bgmFadeOutMs > 0) {
                const int64_t frames = outCh > 0 ? static_cast<int64_t>(bgm.samples.size()) / outCh : 0;
                const int64_t inF = static_cast<int64_t>(bgmFadeInMs) * outSr / 1000;
                const int64_t outF = static_cast<int64_t>(bgmFadeOutMs) * outSr / 1000;
                for (int64_t i = 0; i < frames; i++) {
                    double g = 1.0;
                    if (inF > 0 && i < inF) {
                        g = static_cast<double>(i) / static_cast<double>(inF);
                    }
                    if (outF > 0 && i >= frames - outF) {
                        const double go = static_cast<double>(frames - 1 - i) / static_cast<double>(outF);
                        if (go < g) {
                            g = go;
                        }
                    }
                    if (g < 0.0) {
                        g = 0.0;
                    }
                    if (g >= 1.0) {
                        continue;
                    }
                    for (int32_t c = 0; c < outCh; c++) {
                        const int64_t idx = i * outCh + c;
                        if (idx >= 0 && idx < static_cast<int64_t>(bgm.samples.size())) {
                            const double v = static_cast<double>(bgm.samples[idx]) * g;
                            bgm.samples[idx] = static_cast<int16_t>(v > 32767.0 ? 32767.0 : (v < -32768.0 ? -32768.0 : v));
                        }
                    }
                }
            }
            if (hasMain) {
                MixInto(main.samples, bgm.samples);
            } else {
                main.samples = std::move(bgm.samples);
                hasMain = true;
            }
        } else {
            OH_LOG_Print(LOG_APP, LOG_WARN, 0x3200, "ShiYiEdit",
                         "bgm decode fail: %{public}s", berr.c_str());
            if (!hasMain) {
                return "BGM 解码失败：" + berr;
            }
        }
    }
    if (IsCancelRequested()) {
        return "cancelled";
    }
    if (!hasMain) {
        return "视频无音轨且未选择音乐";
    }
    if (onProgress) {
        onProgress(55);
    }
    // 6. AAC 编码 + m4a 封装
    return EncodeAacM4a(main.samples, main.sr, main.ch, dstPath, [&](int p) {
        if (onProgress) {
            onProgress(55 + p * 45 / 100);
        }
    });
}
