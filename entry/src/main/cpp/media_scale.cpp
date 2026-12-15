#include "media_scale.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fcntl.h>
#include <functional>
#include <mutex>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

#include <hilog/log.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <multimedia/player_framework/native_avdemuxer.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/player_framework/native_avsource.h>

#include "demux_buf.h"
#include "frame_encoder.h"
#include "media_tool.h"

#define SCALE_LOG_TAG "ShiYiScale"
#define SCALE_LOG_DOMAIN 0x0320

namespace {

int32_t OpenRd(const std::string &path, int64_t &size)
{
    int32_t fd = open(path.c_str(), O_RDONLY);
    if (fd < 0) {
        return -1;
    }
    struct stat st {};
    if (fstat(fd, &st) != 0) {
        close(fd);
        return -1;
    }
    size = st.st_size;
    return fd;
}

inline uint8_t Clamp8(int32_t v)
{
    return static_cast<uint8_t>(v < 0 ? 0 : (v > 255 ? 255 : v));
}

/** 源帧内的裁剪矩形（帧坐标系，x/y 需为偶数） */
struct CropRect {
    int32_t x = 0;
    int32_t y = 0;
    int32_t w = 0;
    int32_t h = 0;
};

/** NV12 的指定子矩形 → RGBA，等比缩放并居中补黑边；crop 宽高为 0 时取整帧 */
void Nv12ToRgbaLetterbox(const uint8_t *y, int32_t stride, int32_t sliceH,
                         int32_t srcW, int32_t srcH, uint8_t *dst, int32_t dstW, int32_t dstH,
                         const CropRect &crop = CropRect(), int32_t rotation = 0)
{
    for (int32_t i = 0; i < dstW * dstH; i++) {
        dst[i * 4] = 16;
        dst[i * 4 + 1] = 16;
        dst[i * 4 + 2] = 16;
        dst[i * 4 + 3] = 255;
    }
    const bool swap = (rotation == 90 || rotation == 270);
    const int32_t dispW = swap ? srcH : srcW;
    const int32_t dispH = swap ? srcW : srcH;
    int32_t cX = 0;
    int32_t cY = 0;
    int32_t cW = dispW;
    int32_t cH = dispH;
    if (crop.w > 1 && crop.h > 1) {
        cX = crop.x;
        cY = crop.y;
        cW = crop.w;
        cH = crop.h;
        if (cX < 0) {
            cX = 0;
        }
        if (cY < 0) {
            cY = 0;
        }
        if (cX + cW > dispW) {
            cW = dispW - cX;
        }
        if (cY + cH > dispH) {
            cH = dispH - cY;
        }
    }
    if (cW < 2 || cH < 2) {
        cX = 0;
        cY = 0;
        cW = dispW;
        cH = dispH;
    }
    const double sx = static_cast<double>(dstW) / (cW > 0 ? cW : 1);
    const double sy = static_cast<double>(dstH) / (cH > 0 ? cH : 1);
    const double sc = sx < sy ? sx : sy;
    int32_t ow = static_cast<int32_t>(cW * sc);
    int32_t oh = static_cast<int32_t>(cH * sc);
    if (ow > dstW) {
        ow = dstW;
    }
    if (oh > dstH) {
        oh = dstH;
    }
    if (ow <= 0 || oh <= 0) {
        return;
    }
    const int32_t ox = (dstW - ow) / 2;
    const int32_t oy = (dstH - oh) / 2;
    const uint8_t *uv = y + static_cast<int64_t>(stride) * sliceH;

    for (int32_t j = 0; j < oh; j++) {
        int32_t dy = cY + static_cast<int32_t>((j + 0.5) * cH / oh);
        if (dy >= cY + cH) {
            dy = cY + cH - 1;
        }
        uint8_t *d = dst + (static_cast<int64_t>(oy + j) * dstW + ox) * 4;
        for (int32_t i = 0; i < ow; i++) {
            int32_t dx = cX + static_cast<int32_t>((i + 0.5) * cW / ow);
            if (dx >= cX + cW) {
                dx = cX + cW - 1;
            }
            /* 显示坐标 → 解码帧坐标（朝相反方向转回来） */
            int32_t xx = dx;
            int32_t yy = dy;
            if (rotation == 90) {
                xx = dy;
                yy = srcH - 1 - dx;
            } else if (rotation == 270) {
                xx = srcW - 1 - dy;
                yy = dx;
            } else if (rotation == 180) {
                xx = srcW - 1 - dx;
                yy = srcH - 1 - dy;
            }
            if (xx < 0) {
                xx = 0;
            } else if (xx >= srcW) {
                xx = srcW - 1;
            }
            if (yy < 0) {
                yy = 0;
            } else if (yy >= srcH) {
                yy = srcH - 1;
            }
            const uint8_t *yr = y + static_cast<int64_t>(yy) * stride;
            const uint8_t *uvr = uv + static_cast<int64_t>(yy >> 1) * stride;
            int32_t Y = static_cast<int32_t>(yr[xx]) - 16;
            if (Y < 0) {
                Y = 0;
            }
            const int32_t U = static_cast<int32_t>(uvr[(xx >> 1) * 2]) - 128;
            const int32_t V = static_cast<int32_t>(uvr[(xx >> 1) * 2 + 1]) - 128;
            d[i * 4] = Clamp8((298 * Y + 409 * V + 128) >> 8);
            d[i * 4 + 1] = Clamp8((298 * Y - 100 * U - 208 * V + 128) >> 8);
            d[i * 4 + 2] = Clamp8((298 * Y + 516 * U + 128) >> 8);
        }
    }
}

/** AVCC（4 字节长度前缀）→ AnnexB；失败返回 false */
bool AvccToAnnexB(const uint8_t *src, int32_t size, std::vector<uint8_t> &out)
{
    out.clear();
    if (size < 4) {
        return false;
    }
    out.reserve(static_cast<size_t>(size) + 64);
    int32_t p = 0;
    while (p + 4 <= size) {
        const int32_t n = (static_cast<int32_t>(src[p]) << 24) | (static_cast<int32_t>(src[p + 1]) << 16) |
                          (static_cast<int32_t>(src[p + 2]) << 8) | static_cast<int32_t>(src[p + 3]);
        p += 4;
        if (n <= 0 || p + n > size) {
            return false;
        }
        out.push_back(0);
        out.push_back(0);
        out.push_back(0);
        out.push_back(1);
        out.insert(out.end(), src + p, src + p + n);
        p += n;
    }
    return p == size && !out.empty();
}

struct SrcClip {
    int32_t fd = -1;
    OH_AVSource *source = nullptr;
    uint32_t vTrack = 0xFFFFFFFF;
    OH_AVFormat *vFmt = nullptr;
    int32_t width = 0;
    int32_t height = 0;
    int32_t rotation = 0;
    int64_t durationUs = 0;
    double fps = 30.0;
    std::string mime;

    ~SrcClip()
    {
        if (source != nullptr) {
            OH_AVSource_Destroy(source);
            source = nullptr;
        }
        if (fd >= 0) {
            close(fd);
            fd = -1;
        }
    }

    bool Open(const std::string &path)
    {
        int64_t size = 0;
        fd = OpenRd(path, size);
        if (fd < 0) {
            return false;
        }
        source = OH_AVSource_CreateWithFD(fd, 0, size);
        if (source == nullptr) {
            return false;
        }
        OH_AVFormat *sf = OH_AVSource_GetSourceFormat(source);
        if (sf != nullptr) {
            OH_AVFormat_GetLongValue(sf, OH_MD_KEY_DURATION, &durationUs);
            OH_AVFormat_Destroy(sf);
        }
        int32_t count = 0;
        OH_AVFormat *s2 = OH_AVSource_GetSourceFormat(source);
        if (s2 != nullptr) {
            OH_AVFormat_GetIntValue(s2, OH_MD_KEY_TRACK_COUNT, &count);
            OH_AVFormat_Destroy(s2);
        }
        for (int32_t i = 0; i < count && vTrack == 0xFFFFFFFF; i++) {
            OH_AVFormat *tf = OH_AVSource_GetTrackFormat(source, static_cast<uint32_t>(i));
            if (tf == nullptr) {
                continue;
            }
            int32_t type = -1;
            OH_AVFormat_GetIntValue(tf, OH_MD_KEY_TRACK_TYPE, &type);
            if (type == MEDIA_TYPE_VID) {
                vTrack = static_cast<uint32_t>(i);
                vFmt = tf;
                OH_AVFormat_GetIntValue(vFmt, OH_MD_KEY_WIDTH, &width);
                OH_AVFormat_GetIntValue(vFmt, OH_MD_KEY_HEIGHT, &height);
                OH_AVFormat_GetIntValue(vFmt, OH_MD_KEY_ROTATION, &rotation);
                rotation = ((rotation % 360) + 360) % 360;
                double f = 0.0;
                if (OH_AVFormat_GetDoubleValue(vFmt, OH_MD_KEY_FRAME_RATE, &f) && f > 1.0 && f < 240.0) {
                    fps = f;
                }
                const char *m = nullptr;
                if (OH_AVFormat_GetStringValue(vFmt, OH_MD_KEY_CODEC_MIME, &m) && m != nullptr) {
                    mime = m;
                }
            } else {
                OH_AVFormat_Destroy(tf);
            }
        }
        return vTrack != 0xFFFFFFFF && width > 0 && height > 0 && !mime.empty();
    }
};

/** 解码回调与主线程之间的 buffer 交接 */
struct DecBridge {
    std::mutex mtx;
    std::condition_variable cv;
    struct Slot {
        uint32_t idx = 0;
        OH_AVBuffer *buf = nullptr;
    };
    std::deque<Slot> inQ;
    std::deque<Slot> outQ;
    bool failed = false;
    int32_t errCode = 0;

    void PushIn(uint32_t idx, OH_AVBuffer *buf)
    {
        {
            std::unique_lock<std::mutex> lk(mtx);
            Slot s;
            s.idx = idx;
            s.buf = buf;
            inQ.push_back(s);
        }
        cv.notify_all();
    }

    void PushOut(uint32_t idx, OH_AVBuffer *buf)
    {
        {
            std::unique_lock<std::mutex> lk(mtx);
            Slot s;
            s.idx = idx;
            s.buf = buf;
            outQ.push_back(s);
        }
        cv.notify_all();
    }

    bool PopIn(Slot &out, int timeoutMs)
    {
        std::unique_lock<std::mutex> lk(mtx);
        if (!cv.wait_for(lk, std::chrono::milliseconds(timeoutMs), [this] { return !inQ.empty() || failed; })) {
            return false;
        }
        if (inQ.empty()) {
            return false;
        }
        out = inQ.front();
        inQ.pop_front();
        return true;
    }

    bool PopOut(Slot &out, int timeoutMs)
    {
        std::unique_lock<std::mutex> lk(mtx);
        if (!cv.wait_for(lk, std::chrono::milliseconds(timeoutMs), [this] { return !outQ.empty() || failed; })) {
            return false;
        }
        if (outQ.empty()) {
            return false;
        }
        out = outQ.front();
        outQ.pop_front();
        return true;
    }
};

void DecOnError(OH_AVCodec *codec, int32_t errorCode, void *userData)
{
    (void)codec;
    auto *b = static_cast<DecBridge *>(userData);
    if (b == nullptr) {
        return;
    }
    {
        std::unique_lock<std::mutex> lk(b->mtx);
        b->failed = true;
        b->errCode = errorCode;
    }
    b->cv.notify_all();
    OH_LOG_Print(LOG_APP, LOG_ERROR, SCALE_LOG_DOMAIN, SCALE_LOG_TAG, "decoder error %{public}d", errorCode);
}

void DecOnStream(OH_AVCodec *codec, OH_AVFormat *format, void *userData)
{
    (void)codec;
    (void)format;
    (void)userData;
}

void DecOnNeedIn(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData)
{
    (void)codec;
    auto *b = static_cast<DecBridge *>(userData);
    if (b != nullptr) {
        b->PushIn(index, buffer);
    }
}

void DecOnNewOut(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData)
{
    (void)codec;
    auto *b = static_cast<DecBridge *>(userData);
    if (b != nullptr) {
        b->PushOut(index, buffer);
    }
}

struct DecStats {
    int32_t outFrames = 0;
    int32_t fedInput = 0;
};

/** 各阶段耗时（微秒），用于定位瓶颈 */
struct Profile {
    int64_t convUs = 0;
    int64_t pushUs = 0;
};

inline int64_t NowUs()
{
    return std::chrono::duration_cast<std::chrono::microseconds>(
               std::chrono::steady_clock::now().time_since_epoch()).count();
}

bool DecodeLoop(SrcClip &clip, OH_AVDemuxer *demuxer, OH_AVCodec *dec, DecBridge &br,
                uint8_t *rgba, int32_t dstW, int32_t dstH, bool annexb,
                int64_t &firstPts, DecStats &st, Profile &pf, const ProgressFn &onProgress,
                const std::function<void(uint8_t *, int32_t, int32_t, int64_t)> &post,
                const CropRect &crop, int32_t rot)
{
    shiyi::DemuxBuf vb(16 * 1024 * 1024);
    OH_AVDemuxer_SelectTrackByID(demuxer, clip.vTrack);
    std::vector<uint8_t> conv;
    bool inDone = false;
    bool outEos = false;
    int32_t idle = 0;

    while (!outEos) {
        if (IsCancelled()) {
            return false;
        }
        if (br.failed) {
            break;
        }
        bool acted = false;

        if (!inDone) {
            DecBridge::Slot in;
            if (br.PopIn(in, 20)) {
                acted = true;
                const uint32_t ii = in.idx;
                OH_AVBuffer *ib = in.buf != nullptr ? in.buf : OH_VideoDecoder_GetInputBuffer(dec, ii);
                if (ib == nullptr) {
                    OH_LOG_Print(LOG_APP, LOG_ERROR, SCALE_LOG_DOMAIN, SCALE_LOG_TAG, "input buffer null");
                    return false;
                }
                shiyi::DemuxBuf::ReadResult rr = vb.ReadSample(demuxer, clip.vTrack);
                OH_AVCodecBufferAttr at {};
                if (rr == shiyi::DemuxBuf::READ_OK) {
                    OH_AVBuffer_GetBufferAttr(vb.Buffer(), &at);
                    if ((at.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
                        inDone = true;
                        at.size = 0;
                        at.flags = AVCODEC_BUFFER_FLAGS_EOS;
                    } else {
                        const uint8_t *sp = OH_AVBuffer_GetAddr(vb.Buffer());
                        uint8_t *dp = OH_AVBuffer_GetAddr(ib);
                        const int32_t cap = OH_AVBuffer_GetCapacity(ib);
                        if (sp == nullptr || dp == nullptr) {
                            return false;
                        }
                        bool copied = false;
                        if (annexb && AvccToAnnexB(sp, at.size, conv)) {
                            if (static_cast<int32_t>(conv.size()) <= cap) {
                                memcpy(dp, conv.data(), conv.size());
                                at.size = static_cast<int32_t>(conv.size());
                                copied = true;
                            }
                        } else if (at.size <= cap) {
                            if (at.size > 0) {
                                memcpy(dp, sp, at.size);
                            }
                            copied = true;
                        }
                        if (!copied) {
                            OH_LOG_Print(LOG_APP, LOG_WARN, SCALE_LOG_DOMAIN, SCALE_LOG_TAG,
                                         "sample %{public}d exceed cap %{public}d", at.size, cap);
                            OH_VideoDecoder_PushInputBuffer(dec, ii);
                            continue;
                        }
                        st.fedInput++;
                    }
                } else {
                    inDone = true;
                    at.size = 0;
                    at.flags = AVCODEC_BUFFER_FLAGS_EOS;
                    at.pts = 0;
                }
                OH_AVBuffer_SetBufferAttr(ib, &at);
                OH_VideoDecoder_PushInputBuffer(dec, ii);
            }
        }

        DecBridge::Slot outp;
        if (br.PopOut(outp, 10)) {
            acted = true;
            const uint32_t oi = outp.idx;
            OH_AVBuffer *ob = outp.buf != nullptr ? outp.buf : OH_VideoDecoder_GetOutputBuffer(dec, oi);
            if (ob == nullptr) {
                OH_LOG_Print(LOG_APP, LOG_ERROR, SCALE_LOG_DOMAIN, SCALE_LOG_TAG, "output buffer null");
                return false;
            }
            OH_AVCodecBufferAttr at {};
            OH_AVBuffer_GetBufferAttr(ob, &at);
            if ((at.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
                outEos = true;
                OH_VideoDecoder_FreeOutputBuffer(dec, oi);
                break;
            }
            int32_t stride = clip.width;
            int32_t sliceH = clip.height;
            OH_AVFormat *of = OH_VideoDecoder_GetOutputDescription(dec);
            if (of != nullptr) {
                int32_t v = 0;
                if (OH_AVFormat_GetIntValue(of, OH_MD_KEY_VIDEO_STRIDE, &v) && v > 0) {
                    stride = v;
                }
                v = 0;
                if (OH_AVFormat_GetIntValue(of, OH_MD_KEY_VIDEO_SLICE_HEIGHT, &v) && v > 0) {
                    sliceH = v;
                }
            }
            const uint8_t *yp = OH_AVBuffer_GetAddr(ob);
            if (yp != nullptr) {
                const int64_t t0 = NowUs();
                Nv12ToRgbaLetterbox(yp, stride, sliceH, clip.width, clip.height, rgba, dstW, dstH, crop, rot);
                const int64_t relPts = firstPts < 0 ? 0 : (at.pts - firstPts);
                if (post != nullptr) {
                    post(rgba, dstW, dstH, relPts);
                }
                const int64_t t1 = NowUs();
                pf.convUs += t1 - t0;
                if (firstPts < 0) {
                    firstPts = at.pts;
                }
                std::string pr = FrameEncPush(rgba, relPts);
                pf.pushUs += NowUs() - t1;
                if (!pr.empty()) {
                    OH_LOG_Print(LOG_APP, LOG_ERROR, SCALE_LOG_DOMAIN, SCALE_LOG_TAG,
                                 "push frame fail: %{public}s", pr.c_str());
                }
                st.outFrames++;
                if (onProgress != nullptr && clip.durationUs > 0) {
                    int p = static_cast<int>((at.pts * 90) / clip.durationUs);
                    p = p < 0 ? 0 : (p > 90 ? 90 : p);
                    onProgress(p);
                }
            }
            OH_VideoDecoder_FreeOutputBuffer(dec, oi);
        }

        if (!acted) {
            if (++idle > 500) {
                OH_LOG_Print(LOG_APP, LOG_WARN, SCALE_LOG_DOMAIN, SCALE_LOG_TAG,
                             "decode idle timeout, in=%{public}d out=%{public}d", st.fedInput, st.outFrames);
                break;
            }
        } else {
            idle = 0;
        }
    }
    return st.outFrames > 0;
}

}  // namespace

namespace {

std::string RunScalePipe(const std::string &srcPath, const std::string &dstPath,
                         int32_t wantW, int32_t wantH, int32_t bitrate,
                         const std::function<void(uint8_t *, int32_t, int32_t, int64_t)> &post,
                         const ProgressFn &onProgress,
                         const CropRect &crop = CropRect(), bool rotate = false)
{
    SrcClip clip;
    if (!clip.Open(srcPath)) {
        return "无法解析源视频";
    }
    const int32_t rot = rotate ? clip.rotation : 0;
    const bool rotSwap = (rot == 90 || rot == 270);
    const int32_t frameW = rotSwap ? clip.height : clip.width;
    const int32_t frameH = rotSwap ? clip.width : clip.height;
    int32_t dstW = wantW > 0 ? (wantW & ~1) : (frameW & ~1);
    int32_t dstH = wantH > 0 ? (wantH & ~1) : (frameH & ~1);
    if (dstW < 16 || dstH < 16) {
        return "目标尺寸不合法";
    }

    int32_t fps = static_cast<int32_t>(clip.fps > 1.0 ? (clip.fps + 0.5) : 30.0);
    std::string r = FrameEncStart(dstW, dstH, fps, bitrate > 0 ? bitrate : dstW * dstH * 2, dstPath);
    if (!r.empty()) {
        return "编码器启动失败：" + r;
    }

    const int64_t rgbaSize = static_cast<int64_t>(dstW) * dstH * 4;
    std::vector<uint8_t> rgba(static_cast<size_t>(rgbaSize), 0);

    bool ok = false;
    DecStats st;
    Profile pf;
    int32_t lastErr = 0;
    const int64_t tStart = NowUs();
    for (int32_t attempt = 0; attempt < 2 && !ok; attempt++) {
        const bool annexb = (attempt == 0);
        OH_AVCodec *dec = OH_VideoDecoder_CreateByMime(clip.mime.c_str());
        if (dec == nullptr) {
            OH_LOG_Print(LOG_APP, LOG_ERROR, SCALE_LOG_DOMAIN, SCALE_LOG_TAG,
                         "decoder create fail, mime=%{public}s", clip.mime.c_str());
            break;
        }
        OH_AVFormat *fmt = OH_AVFormat_Create();
        OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_WIDTH, clip.width);
        OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_HEIGHT, clip.height);
        OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_PIXEL_FORMAT, static_cast<int32_t>(AV_PIXEL_FORMAT_NV12));
        uint8_t *cfg = nullptr;
        size_t cfgLen = 0;
        if (OH_AVFormat_GetBuffer(clip.vFmt, OH_MD_KEY_CODEC_CONFIG, &cfg, &cfgLen) && cfg != nullptr &&
            cfgLen > 0) {
            OH_AVFormat_SetBuffer(fmt, OH_MD_KEY_CODEC_CONFIG, cfg, cfgLen);
        }
        OH_AVErrCode cr = OH_VideoDecoder_Configure(dec, fmt);
        OH_AVFormat_Destroy(fmt);
        if (cr != AV_ERR_OK) {
            OH_LOG_Print(LOG_APP, LOG_ERROR, SCALE_LOG_DOMAIN, SCALE_LOG_TAG,
                         "decoder configure fail %{public}d", static_cast<int32_t>(cr));
            OH_VideoDecoder_Destroy(dec);
            continue;
        }

        DecBridge br;
        OH_AVCodecCallback cb {};
        cb.onError = DecOnError;
        cb.onStreamChanged = DecOnStream;
        cb.onNeedInputBuffer = DecOnNeedIn;
        cb.onNewOutputBuffer = DecOnNewOut;
        OH_VideoDecoder_RegisterCallback(dec, cb, &br);

        if (OH_VideoDecoder_Prepare(dec) != AV_ERR_OK || OH_VideoDecoder_Start(dec) != AV_ERR_OK) {
            OH_LOG_Print(LOG_APP, LOG_ERROR, SCALE_LOG_DOMAIN, SCALE_LOG_TAG, "decoder prepare/start fail");
            OH_VideoDecoder_Destroy(dec);
            continue;
        }

        OH_AVDemuxer *demuxer = OH_AVDemuxer_CreateWithSource(clip.source);
        if (demuxer == nullptr) {
            OH_VideoDecoder_Stop(dec);
            OH_VideoDecoder_Destroy(dec);
            break;
        }
        int64_t firstPts = -1;
        st = DecStats();
        ok = DecodeLoop(clip, demuxer, dec, br, rgba.data(), dstW, dstH, annexb, firstPts, st, pf,
                        onProgress, post, crop, rot);
        if (br.failed) {
            lastErr = br.errCode;
        }
        OH_LOG_Print(LOG_APP, LOG_INFO, SCALE_LOG_DOMAIN, SCALE_LOG_TAG,
                     "attempt annexb=%{public}d out=%{public}d in=%{public}d err=%{public}d",
                     annexb ? 1 : 0, st.outFrames, st.fedInput, lastErr);
        OH_AVDemuxer_Destroy(demuxer);
        OH_VideoDecoder_Stop(dec);
        OH_VideoDecoder_Destroy(dec);
    }

    if (IsCancelled()) {
        FrameEncAbort();
        return "cancelled";
    }
    if (!ok) {
        FrameEncAbort();
        return "解码失败（" + clip.mime + "，" + std::to_string(clip.width) + "×" +
               std::to_string(clip.height) + "，错误码 " + std::to_string(lastErr) + "）";
    }
    const int64_t tDec = NowUs();
    std::string fin = FrameEncFinish();
    const int64_t tFin = NowUs();
    {
        const std::string prof = "prof total=" + std::to_string((tFin - tStart) / 1000) +
            "ms decode=" + std::to_string((tDec - tStart) / 1000) +
            "ms conv=" + std::to_string(pf.convUs / 1000) +
            "ms push=" + std::to_string(pf.pushUs / 1000) +
            "ms finish=" + std::to_string((tFin - tDec) / 1000) +
            "ms frames=" + std::to_string(st.outFrames);
        OH_LOG_Print(LOG_APP, LOG_INFO, SCALE_LOG_DOMAIN, SCALE_LOG_TAG, "%{public}s", prof.c_str());
    }
    if (!fin.empty() && fin[0] == '/') {
        if (onProgress != nullptr) {
            onProgress(100);
        }
        return "";
    }
    return "编码收尾失败：" + fin;
}

}  // namespace

std::string ScaleVideo(const std::string &srcPath, const std::string &dstPath,
                       int32_t dstW, int32_t dstH, int32_t bitrate,
                       const ProgressFn &onProgress)
{
    if ((dstW & 1) != 0 || (dstH & 1) != 0 || dstW < 16 || dstH < 16) {
        return "目标尺寸不合法";
    }
    return RunScalePipe(srcPath, dstPath, dstW, dstH, bitrate, nullptr, onProgress);
}

std::string CropVideo(const std::string &srcPath, const std::string &dstPath,
                      int32_t cropX, int32_t cropY, int32_t cropW, int32_t cropH,
                      int32_t dstW, int32_t dstH, int32_t bitrate, const ProgressFn &onProgress)
{
    if ((dstW & 1) != 0 || (dstH & 1) != 0 || dstW < 16 || dstH < 16) {
        return "目标尺寸不合法";
    }
    CropRect cr;
    cr.x = cropX > 0 ? (cropX & ~1) : 0;
    cr.y = cropY > 0 ? (cropY & ~1) : 0;
    cr.w = cropW > 1 ? (cropW & ~1) : 0;
    cr.h = cropH > 1 ? (cropH & ~1) : 0;
    return RunScalePipe(srcPath, dstPath, dstW, dstH, bitrate, nullptr, onProgress, cr, true);
}

namespace {

struct MaskBox {
    int32_t x = 0;
    int32_t y = 0;
    int32_t w = 0;
    int32_t h = 0;
    int64_t t0 = 0;       // 生效起点（us，相对首帧）
    int64_t t1 = -1;      // 生效终点（us，-1 表示到片尾）
    bool track = false;   // 是否跟随水印位移
};

/**
 * "x,y,w,h[,t0ms,t1ms[,track]];..."（显示坐标，浮点会被截断）→ 帧坐标矩形
 * 只写 4 段时等价于"整条生效、不跟踪"，兼容旧调用。
 */
std::vector<MaskBox> ParseBoxes(const std::string &text, int32_t frameW, int32_t frameH,
                                int32_t dispW, int32_t dispH, int32_t rotation)
{
    std::vector<MaskBox> out;
    const double sx = dispW > 0 ? static_cast<double>(frameW) / dispW : 1.0;
    const double sy = dispH > 0 ? static_cast<double>(frameH) / dispH : 1.0;
    int32_t i = 0;
    const int32_t n = static_cast<int32_t>(text.size());
    while (i < n) {
        int64_t v[7] = {0, 0, 0, 0, 0, 0, 0};
        int32_t got = 0;
        while (got < 7 && i < n) {
            while (i < n && (text[i] == ' ' || text[i] == ',')) {
                i++;
            }
            if (i >= n || text[i] == ';') {
                break;
            }
            const int32_t st = i;
            if (text[i] == '-' || text[i] == '+') {
                i++;
            }
            while (i < n && ((text[i] >= '0' && text[i] <= '9') || text[i] == '.')) {
                i++;
            }
            if (i == st) {
                i++;
                break;
            }
            v[got++] = static_cast<int64_t>(atof(text.substr(st, i - st).c_str()));
        }
        if (got < 4) {
            break;
        }
        const int64_t dx = v[0], dy = v[1], dw = v[2], dh = v[3];
        if (dw > 2 && dh > 2) {
            int32_t fx = static_cast<int32_t>(dx * sx);
            int32_t fy = static_cast<int32_t>(dy * sy);
            int32_t fw = static_cast<int32_t>(dw * sx);
            int32_t fh = static_cast<int32_t>(dh * sy);
            if (rotation == 90 || rotation == 270) {
                const int32_t tx = fx;
                const int32_t ty = fy;
                const int32_t tw = fw;
                const int32_t th = fh;
                if (rotation == 90) {
                    fx = ty;
                    fy = frameH - tx - tw;
                    fw = th;
                    fh = tw;
                } else {
                    fx = frameW - ty - th;
                    fy = tx;
                    fw = th;
                    fh = tw;
                }
            } else if (rotation == 180) {
                fx = frameW - fx - fw;
                fy = frameH - fy - fh;
            }
            if (fx < 0) {
                fw += fx;
                fx = 0;
            }
            if (fy < 0) {
                fh += fy;
                fy = 0;
            }
            if (fx + fw > frameW) {
                fw = frameW - fx;
            }
            if (fy + fh > frameH) {
                fh = frameH - fy;
            }
            if (fw > 2 && fh > 2) {
                MaskBox b;
                b.x = fx;
                b.y = fy;
                b.w = fw;
                b.h = fh;
                if (got >= 6) {
                    b.t0 = v[4] > 0 ? v[4] * 1000 : 0;
                    b.t1 = v[5] > 0 ? v[5] * 1000 : -1;
                }
                if (got >= 7) {
                    b.track = v[6] != 0;
                }
                out.push_back(b);
            }
        }
        while (i < n && text[i] != ';') {
            i++;
        }
        if (i < n) {
            i++;
        }
    }
    return out;
}

void MosaicBox(uint8_t *rgba, int32_t W, MaskBox b, int32_t bs)
{
    bs = bs < 4 ? 4 : (bs > 96 ? 96 : bs);
    for (int32_t by = b.y; by < b.y + b.h; by += bs) {
        const int32_t ey = (by + bs < b.y + b.h) ? by + bs : b.y + b.h;
        for (int32_t bx = b.x; bx < b.x + b.w; bx += bs) {
            const int32_t ex = (bx + bs < b.x + b.w) ? bx + bs : b.x + b.w;
            int64_t sr = 0, sg = 0, sb = 0, cnt = 0;
            for (int32_t y = by; y < ey; y++) {
                const uint8_t *p = rgba + (static_cast<int64_t>(y) * W + bx) * 4;
                for (int32_t x = bx; x < ex; x++) {
                    sr += p[0];
                    sg += p[1];
                    sb += p[2];
                    p += 4;
                    cnt++;
                }
            }
            if (cnt <= 0) {
                continue;
            }
            const uint8_t ar = static_cast<uint8_t>(sr / cnt);
            const uint8_t ag = static_cast<uint8_t>(sg / cnt);
            const uint8_t ab = static_cast<uint8_t>(sb / cnt);
            for (int32_t y = by; y < ey; y++) {
                uint8_t *p = rgba + (static_cast<int64_t>(y) * W + bx) * 4;
                for (int32_t x = bx; x < ex; x++) {
                    p[0] = ar;
                    p[1] = ag;
                    p[2] = ab;
                    p += 4;
                }
            }
        }
    }
}

/** 可分离盒式模糊两遍，近似高斯；只处理框内像素 */
void BlurBox(uint8_t *rgba, int32_t W, MaskBox b, int32_t rad)
{
    rad = rad < 3 ? 3 : (rad > 60 ? 60 : rad);
    const int32_t bw = b.w;
    const int32_t bh = b.h;
    if (bw <= 0 || bh <= 0) {
        return;
    }
    const size_t rowBytes = static_cast<size_t>(bw) * 4;
    std::vector<uint8_t> src(rowBytes * bh);
    std::vector<uint8_t> tmp(rowBytes * bh);
    for (int32_t y = 0; y < bh; y++) {
        memcpy(&src[static_cast<size_t>(y) * rowBytes],
               rgba + (static_cast<int64_t>(b.y + y) * W + b.x) * 4, rowBytes);
    }
    const int32_t d = 2 * rad + 1;
    // 水平
    for (int32_t y = 0; y < bh; y++) {
        const uint8_t *row = &src[static_cast<size_t>(y) * rowBytes];
        uint8_t *orow = &tmp[static_cast<size_t>(y) * rowBytes];
        int32_t r = 0, g = 0, bl = 0;
        for (int32_t i = -rad; i <= rad; i++) {
            int32_t xx = i < 0 ? 0 : (i >= bw ? bw - 1 : i);
            r += row[xx * 4];
            g += row[xx * 4 + 1];
            bl += row[xx * 4 + 2];
        }
        for (int32_t x = 0; x < bw; x++) {
            orow[x * 4] = static_cast<uint8_t>(r / d);
            orow[x * 4 + 1] = static_cast<uint8_t>(g / d);
            orow[x * 4 + 2] = static_cast<uint8_t>(bl / d);
            const int32_t xo = x - rad < 0 ? 0 : (x - rad >= bw ? bw - 1 : x - rad);
            const int32_t xi = x + rad + 1 < 0 ? 0 : (x + rad + 1 >= bw ? bw - 1 : x + rad + 1);
            r += row[xi * 4] - row[xo * 4];
            g += row[xi * 4 + 1] - row[xo * 4 + 1];
            bl += row[xi * 4 + 2] - row[xo * 4 + 2];
        }
    }
    // 垂直（tmp → src）
    for (int32_t x = 0; x < bw; x++) {
        int32_t r = 0, g = 0, bl = 0;
        for (int32_t i = -rad; i <= rad; i++) {
            int32_t yy = i < 0 ? 0 : (i >= bh ? bh - 1 : i);
            const uint8_t *p = &tmp[static_cast<size_t>(yy) * rowBytes + static_cast<size_t>(x) * 4];
            r += p[0];
            g += p[1];
            bl += p[2];
        }
        for (int32_t y = 0; y < bh; y++) {
            uint8_t *p = &src[static_cast<size_t>(y) * rowBytes + static_cast<size_t>(x) * 4];
            p[0] = static_cast<uint8_t>(r / d);
            p[1] = static_cast<uint8_t>(g / d);
            p[2] = static_cast<uint8_t>(bl / d);
            const int32_t yo = y - rad < 0 ? 0 : (y - rad >= bh ? bh - 1 : y - rad);
            const int32_t yi = y + rad + 1 < 0 ? 0 : (y + rad + 1 >= bh ? bh - 1 : y + rad + 1);
            const uint8_t *pi = &tmp[static_cast<size_t>(yi) * rowBytes + static_cast<size_t>(x) * 4];
            const uint8_t *po = &tmp[static_cast<size_t>(yo) * rowBytes + static_cast<size_t>(x) * 4];
            r += pi[0] - po[0];
            g += pi[1] - po[1];
            bl += pi[2] - po[2];
        }
    }
    for (int32_t y = 0; y < bh; y++) {
        memcpy(rgba + (static_cast<int64_t>(b.y + y) * W + b.x) * 4,
               &src[static_cast<size_t>(y) * rowBytes], rowBytes);
    }
}

/**
 * 抹除：用框外四周的像素往框内做双向插值填充，再用小半径柔化接缝。
 * 视觉上水印区域被"抹平"，比模糊更干净（不残留原来的字形/线条），
 * 适合水印压在纯色或渐变底上的场景。
 */
void WipeBox(uint8_t *rgba, int32_t W, int32_t H, MaskBox b, int32_t soft)
{
    const int32_t bw = b.w;
    const int32_t bh = b.h;
    if (bw <= 0 || bh <= 0 || W <= 0 || H <= 0) {
        return;
    }

    /* 1) 框外裹一圈（左右各一列、上下各一行）求平均色，作为"擦除后的底色" */
    double sr = 0, sg = 0, sb = 0;
    int64_t cnt = 0;
    auto addPix = [&](int32_t x, int32_t y) {
        if (x < 0 || y < 0 || x >= W || y >= H) {
            return;
        }
        const uint8_t *p = rgba + (static_cast<int64_t>(y) * W + x) * 4;
        sr += p[0];
        sg += p[1];
        sb += p[2];
        cnt++;
    };
    const int32_t ex0 = (b.x - 1 >= 0) ? b.x - 1 : b.x;
    const int32_t ex1 = (b.x + bw < W) ? b.x + bw : (b.x + bw - 1);
    const int32_t ey0 = (b.y - 1 >= 0) ? b.y - 1 : b.y;
    const int32_t ey1 = (b.y + bh < H) ? b.y + bh : (b.y + bh - 1);
    for (int32_t x = ex0; x <= ex1; x++) {
        addPix(x, ey0);
        addPix(x, ey1);
    }
    for (int32_t y = ey0; y <= ey1; y++) {
        addPix(ex0, y);
        addPix(ex1, y);
    }
    if (cnt <= 0) {
        return;
    }
    const double ar = sr / static_cast<double>(cnt);
    const double ag = sg / static_cast<double>(cnt);
    const double ab = sb / static_cast<double>(cnt);

    /* 2) 框内铺底色，边缘 feather 像素内与原图渐变融合，接缝看不出来 */
    int32_t feather = soft < 4 ? 4 : (soft > 16 ? 16 : soft);
    const int32_t maxF = (bw < bh ? bw : bh) / 3;
    if (maxF > 0 && feather > maxF) {
        feather = maxF;
    }
    if (feather < 1) {
        feather = 1;
    }
    for (int32_t j = 0; j < bh; j++) {
        const int32_t dy = (j < bh - 1 - j) ? j : (bh - 1 - j);
        uint8_t *row = rgba + (static_cast<int64_t>(b.y + j) * W + b.x) * 4;
        for (int32_t i = 0; i < bw; i++) {
            const int32_t dx = (i < bw - 1 - i) ? i : (bw - 1 - i);
            const int32_t d = (dx < dy) ? dx : dy;
            const double keep = (d >= feather) ? 0.0 : (1.0 - static_cast<double>(d) / static_cast<double>(feather));
            uint8_t *p = row + i * 4;
            const double inv = 1.0 - keep;
            const double r = ar * inv + static_cast<double>(p[0]) * keep;
            const double g = ag * inv + static_cast<double>(p[1]) * keep;
            const double bl = ab * inv + static_cast<double>(p[2]) * keep;
            p[0] = static_cast<uint8_t>(r < 0 ? 0 : (r > 255 ? 255 : r));
            p[1] = static_cast<uint8_t>(g < 0 ? 0 : (g > 255 ? 255 : g));
            p[2] = static_cast<uint8_t>(bl < 0 ? 0 : (bl > 255 ? 255 : bl));
            p[3] = 255;
        }
    }
}

}  // namespace

/* ---------- 水印位移跟踪：灰度模板 + 速度外推的局部搜索 ---------- */

namespace {

struct TrackState {
    bool inited = false;
    int32_t curX = 0;
    int32_t curY = 0;
    int32_t prevX = 0;
    int32_t prevY = 0;
    int32_t bw = 0;
    int32_t bh = 0;
    int32_t dw = 0;
    int32_t dh = 0;
    int32_t age = 0;
    int32_t lost = 0;
    std::vector<uint8_t> tpl;
};

/** 框内区域降采样成灰度小图（dw×dh），越界返回 false */
bool GrabGray(const uint8_t *rgba, int32_t W, int32_t H, int32_t bx, int32_t by,
              int32_t bw, int32_t bh, int32_t dw, int32_t dh, std::vector<uint8_t> &dst)
{
    if (bx < 0 || by < 0 || bx + bw > W || by + bh > H) {
        return false;
    }
    dst.resize(static_cast<size_t>(dw) * dh);
    for (int32_t y = 0; y < dh; y++) {
        const int32_t sy = by + (y * bh + bh / 2) / dh;
        const uint8_t *row = rgba + (static_cast<int64_t>(sy) * W + bx) * 4;
        for (int32_t x = 0; x < dw; x++) {
            const int32_t sx = (x * bw + bw / 2) / dw;
            const uint8_t *p = row + sx * 4;
            dst[static_cast<size_t>(y) * dw + x] =
                static_cast<uint8_t>((p[0] * 77 + p[1] * 150 + p[2] * 29) >> 8);
        }
    }
    return true;
}

/** 以 (cx,cy) 为中心 ±rad 内找最像模板的位置，返回平均灰度差（0-255） */
int32_t MatchGray(const uint8_t *rgba, int32_t W, int32_t H, int32_t cx, int32_t cy,
                  int32_t bw, int32_t bh, int32_t dw, int32_t dh,
                  const std::vector<uint8_t> &tpl, int32_t rad, int32_t *outX, int32_t *outY)
{
    int64_t best = -1;
    int32_t bx = cx;
    int32_t by = cy;
    for (int32_t dy = -rad; dy <= rad; dy++) {
        for (int32_t dx = -rad; dx <= rad; dx++) {
            const int32_t nx = cx + dx;
            const int32_t ny = cy + dy;
            if (nx < 0 || ny < 0 || nx + bw > W || ny + bh > H) {
                continue;
            }
            int64_t sad = 0;
            for (int32_t y = 0; y < dh; y++) {
                const int32_t sy = ny + (y * bh + bh / 2) / dh;
                const uint8_t *row = rgba + (static_cast<int64_t>(sy) * W + nx) * 4;
                const uint8_t *t = tpl.data() + static_cast<size_t>(y) * dw;
                for (int32_t x = 0; x < dw; x++) {
                    const int32_t sx = (x * bw + bw / 2) / dw;
                    const uint8_t *p = row + sx * 4;
                    const int32_t g = (p[0] * 77 + p[1] * 150 + p[2] * 29) >> 8;
                    sad += (g > t[x] ? g - t[x] : t[x] - g);
                }
            }
            if (best < 0 || sad < best) {
                best = sad;
                bx = nx;
                by = ny;
            }
        }
    }
    if (best < 0) {
        return 255;
    }
    *outX = bx;
    *outY = by;
    const int64_t n = static_cast<int64_t>(dw) * dh;
    return n > 0 ? static_cast<int32_t>(best / n) : 255;
}

/** 一帧的跟踪推进：失败时停在原地，久失配就重采模板 */
void TrackStep(TrackState &st, const uint8_t *rgba, int32_t w, int32_t h)
{
    if (!st.inited) {
        return;
    }
    int32_t vx = st.curX - st.prevX;
    int32_t vy = st.curY - st.prevY;
    vx = vx < -12 ? -12 : (vx > 12 ? 12 : vx);
    vy = vy < -12 ? -12 : (vy > 12 ? 12 : vy);
    const int32_t cx = st.curX + vx;
    const int32_t cy = st.curY + vy;
    int32_t gx = cx;
    int32_t gy = cy;
    const int32_t diff = MatchGray(rgba, w, h, cx, cy, st.bw, st.bh, st.dw, st.dh, st.tpl, 6, &gx, &gy);
    st.prevX = st.curX;
    st.prevY = st.curY;
    if (diff <= 16) {
        st.curX = gx;
        st.curY = gy;
        st.lost = 0;
        st.age++;
        if ((st.age % 4) == 0) {
            GrabGray(rgba, w, h, st.curX, st.curY, st.bw, st.bh, st.dw, st.dh, st.tpl);
        }
    } else {
        st.lost++;
        /*
         * 失配：先按惯性滑一下（水印闪断几帧不至于立刻丢掉），
         * 连续失配太久就认输，原地重采模板。
         */
        if (st.lost <= 6) {
            st.curX = st.curX + vx;
            st.curY = st.curY + vy;
        }
        if (st.lost > 10) {
            st.lost = 0;
            st.prevX = st.curX;
            st.prevY = st.curY;
            GrabGray(rgba, w, h, st.curX, st.curY, st.bw, st.bh, st.dw, st.dh, st.tpl);
        }
    }
}

}  // namespace

std::string MaskVideo(const std::string &srcPath, const std::string &dstPath,
                      const std::string &rects, int32_t rotFromProbe, int32_t mode,
                      int32_t strength, int32_t bitrate, int32_t srcW, int32_t srcH,
                      const ProgressFn &onProgress)
{
    const int32_t rot = ((rotFromProbe % 360) + 360) % 360;
    const bool swap = (rot == 90 || rot == 270);
    const int32_t frameW = srcW > 0 ? srcW : 0;
    const int32_t frameH = srcH > 0 ? srcH : 0;
    if (frameW <= 0 || frameH <= 0) {
        return "无法解析源视频尺寸";
    }
    const int32_t dispW = swap ? frameH : frameW;
    const int32_t dispH = swap ? frameW : frameH;
    const std::vector<MaskBox> boxes = ParseBoxes(rects, frameW, frameH, dispW, dispH, rot);
    if (boxes.empty()) {
        return "没有有效的遮盖区域";
    }
    OH_LOG_Print(LOG_APP, LOG_INFO, SCALE_LOG_DOMAIN, SCALE_LOG_TAG,
                 "mask boxes=%{public}d first=%{public}d,%{public}d %{public}dx%{public}d "
                 "t=%{public}lld..%{public}lld track=%{public}d",
                 static_cast<int32_t>(boxes.size()), boxes[0].x, boxes[0].y, boxes[0].w, boxes[0].h,
                 static_cast<long long>(boxes[0].t0), static_cast<long long>(boxes[0].t1),
                 boxes[0].track ? 1 : 0);
    const std::string tmpPath = dstPath + ".mask.mp4";
    std::vector<TrackState> trk(boxes.size());
    /*
     * 逐帧回调：先按"未遮盖"的画面推进跟踪位置，再只对落在生效区间内的框动手。
     * pts 是相对首帧的微秒时间，所以同一个框可以在不同时间段分别出现。
     */
    auto post = [boxes, mode, strength, &trk](uint8_t *rgba, int32_t w, int32_t h, int64_t pts) {
        for (size_t k = 0; k < boxes.size(); k++) {
            const MaskBox &b = boxes[k];
            if (!b.track) {
                continue;
            }
            if (pts < b.t0 || (b.t1 >= 0 && pts > b.t1)) {
                continue;
            }
            TrackState &st = trk[k];
            if (!st.inited) {
                st.bw = b.w;
                st.bh = b.h;
                int32_t sc = b.w / 64;
                if (sc < 2) {
                    sc = 2;
                }
                st.dw = b.w / sc < 8 ? 8 : b.w / sc;
                st.dh = b.h / sc < 8 ? 8 : b.h / sc;
                if (GrabGray(rgba, w, h, b.x, b.y, b.w, b.h, st.dw, st.dh, st.tpl)) {
                    st.curX = b.x;
                    st.curY = b.y;
                    st.prevX = b.x;
                    st.prevY = b.y;
                    st.inited = true;
                }
                continue;
            }
            TrackStep(st, rgba, w, h);
        }
        for (size_t k = 0; k < boxes.size(); k++) {
            const MaskBox &b = boxes[k];
            if (pts < b.t0 || (b.t1 >= 0 && pts > b.t1)) {
                continue;
            }
            MaskBox m = b;
            if (b.track && trk[k].inited) {
                m.x = trk[k].curX;
                m.y = trk[k].curY;
            }
            if (m.x >= w || m.y >= h) {
                continue;
            }
            if (mode == 0) {
                MosaicBox(rgba, w, m, strength);
            } else if (mode == 1) {
                /* 两遍盒式模糊，把字形彻底化成色块，而不是"看得清轮廓的糊" */
                BlurBox(rgba, w, m, strength);
                BlurBox(rgba, w, m, strength);
            } else {
                WipeBox(rgba, w, h, m, strength);
            }
        }
    };
    std::string r = RunScalePipe(srcPath, tmpPath, 0, 0, bitrate, post, onProgress);
    if (!r.empty()) {
        unlink(tmpPath.c_str());
        return r;
    }
    const std::string js = ProbeMedia(srcPath);
    if (js.find("\"hasAudio\":true") != std::string::npos) {
        std::string mr = MergeMedia(tmpPath, srcPath, dstPath, onProgress);
        if (mr.empty()) {
            unlink(tmpPath.c_str());
            if (onProgress != nullptr) {
                onProgress(100);
            }
            return "";
        }
        OH_LOG_Print(LOG_APP, LOG_WARN, SCALE_LOG_DOMAIN, SCALE_LOG_TAG,
                     "mask merge audio failed: %{public}s", mr.c_str());
    }
    unlink(dstPath.c_str());
    if (rename(tmpPath.c_str(), dstPath.c_str()) != 0) {
        unlink(tmpPath.c_str());
        return "无法写出成片";
    }
    if (onProgress != nullptr) {
        onProgress(100);
    }
    return "";
}
