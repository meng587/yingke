#include "frame_encoder.h"
#include "avc_mp4.h"

#include <multimedia/player_framework/native_avcodec_videoencoder.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/player_framework/native_avmuxer.h>

#include <fcntl.h>
#include <unistd.h>
#include <hilog/log.h>

#include <mutex>
#include <condition_variable>
#include <vector>
#include <cstring>
#include <thread>

#define ENC_LOG_DOMAIN 0x3200
#define ENC_LOG_TAG "ShiYiEnc"

namespace {

struct EncCtx {
    OH_AVCodec *enc = nullptr;
    OH_AVMuxer *muxer = nullptr;
    int32_t muxTrack = -1;
    int32_t width = 0;
    int32_t height = 0;
    int32_t stride = 0;
    int32_t sliceH = 0;
    int32_t fps = 30;
    int32_t dstFd = -1;
    std::string dstPath;

    /* 编码样本不再整存内存：转 AVCC 后直接流式写进临时文件，
       这里只保留轻量索引（每样本 12 字节 + 标志），长视频内存峰值从数百 MB 降到 MB 级 */
    int32_t mdatFd = -1;
    int64_t mdatBytes = 0;
    std::string mdatPath;
    std::vector<uint32_t> sSizes;
    std::vector<int64_t> sPts;
    std::vector<uint8_t> keys;

    std::mutex mtx;
    std::condition_variable cv;
    std::vector<uint32_t> inIdx;
    std::vector<OH_AVBuffer *> inBuf;
    bool started = false;
    bool finishing = false;
    bool eosOut = false;
    int outCalls = 0;
    int wrote = 0;
    int pushed = 0;
    int wErr = 0;
    int muxTry = 0;
    std::vector<uint8_t> csd;
    std::string diag;
    std::string err;
};

EncCtx g_ctx;
bool g_skipWrite = false;

/* 建封装：用输出描述 + 首帧 CSD 组 avcC，AddTrack 成功才 Start（调用方需持 mtx） */

bool WriteFdAll(int32_t fd, const uint8_t *p, int32_t len)
{
    int32_t left = len;
    while (left > 0) {
        ssize_t w = write(fd, p, static_cast<size_t>(left));
        if (w <= 0) {
            return false;
        }
        p += w;
        left -= static_cast<int32_t>(w);
    }
    return true;
}

bool MakeMuxer(OH_AVCodec *codec, EncCtx *c)
{
    if (c == nullptr || g_skipWrite) {
        return true;
    }
    if (c->muxer != nullptr) {
        return true;
    }
    c->muxTry++;
    bool ok = false;
    /* 方式一：用编码器输出描述（含 csd 时最可靠） */
    OH_AVFormat *of = OH_VideoEncoder_GetOutputDescription(codec);
    if (of != nullptr) {
        if (!c->csd.empty()) {
            OH_AVFormat_SetBuffer(of, OH_MD_KEY_CODEC_CONFIG, c->csd.data(), static_cast<uint32_t>(c->csd.size()));
        }
        c->muxer = OH_AVMuxer_Create(c->dstFd, AV_OUTPUT_FORMAT_MPEG_4);
        ok = c->muxer != nullptr;
        if (ok) {
            ok = OH_AVMuxer_AddTrack(c->muxer, &c->muxTrack, of) == AV_ERR_OK;
        }
        OH_AVFormat_Destroy(of);
        if (!ok && c->muxer != nullptr) {
            OH_AVMuxer_Destroy(c->muxer);
            c->muxer = nullptr;
            c->muxTrack = -1;
        }
    }
    /* 方式二：自建 AVC 轨描述 + 首帧 CSD */
    if (!ok && !c->csd.empty() && c->muxer == nullptr) {
        OH_AVFormat *mf = OH_AVFormat_Create();
        OH_AVFormat_SetStringValue(mf, OH_MD_KEY_CODEC_MIME, OH_AVCODEC_MIMETYPE_VIDEO_AVC);
        OH_AVFormat_SetIntValue(mf, OH_MD_KEY_WIDTH, c->width);
        OH_AVFormat_SetIntValue(mf, OH_MD_KEY_HEIGHT, c->height);
        OH_AVFormat_SetIntValue(mf, OH_MD_KEY_FRAME_RATE, c->fps);
        OH_AVFormat_SetBuffer(mf, OH_MD_KEY_CODEC_CONFIG, c->csd.data(), static_cast<uint32_t>(c->csd.size()));
        c->muxer = OH_AVMuxer_Create(c->dstFd, AV_OUTPUT_FORMAT_MPEG_4);
        ok = c->muxer != nullptr;
        if (ok) {
            ok = OH_AVMuxer_AddTrack(c->muxer, &c->muxTrack, mf) == AV_ERR_OK;
        }
        OH_AVFormat_Destroy(mf);
        if (!ok && c->muxer != nullptr) {
            OH_AVMuxer_Destroy(c->muxer);
            c->muxer = nullptr;
            c->muxTrack = -1;
        }
    }
    if (ok) {
        ok = OH_AVMuxer_Start(c->muxer) == AV_ERR_OK;
        if (!ok) {
            OH_AVMuxer_Destroy(c->muxer);
            c->muxer = nullptr;
            c->muxTrack = -1;
        }
    }
    return ok;
}

void OnError(OH_AVCodec *codec, int32_t errorCode, void *userData)
{
    EncCtx *c = static_cast<EncCtx *>(userData);
    if (c != nullptr) {
        std::lock_guard<std::mutex> lk(c->mtx);
        c->err = "encoder error " + std::to_string(errorCode);
        c->cv.notify_all();
    }
}

void OnStreamChanged(OH_AVCodec *codec, OH_AVFormat *format, void *userData)
{
    EncCtx *c = static_cast<EncCtx *>(userData);
    if (c == nullptr || c->muxer != nullptr || g_skipWrite) {
        return;
    }
    c->muxer = OH_AVMuxer_Create(c->dstFd, AV_OUTPUT_FORMAT_MPEG_4);
    if (c->muxer == nullptr) {
        std::lock_guard<std::mutex> lk(c->mtx);
        c->err = "muxer create fail";
        c->cv.notify_all();
        return;
    }
    if (OH_AVMuxer_AddTrack(c->muxer, &c->muxTrack, format) != AV_ERR_OK) {
        std::lock_guard<std::mutex> lk(c->mtx);
        OH_AVMuxer_Destroy(c->muxer);
        c->muxer = nullptr;
        c->muxTrack = -1;
        c->cv.notify_all();
        return;
    }
    if (OH_AVMuxer_Start(c->muxer) != AV_ERR_OK) {
        std::lock_guard<std::mutex> lk(c->mtx);
        c->err = "muxer start fail";
        c->cv.notify_all();
    }
}

void OnNeedInputBuffer(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData)
{
    EncCtx *c = static_cast<EncCtx *>(userData);
    if (c == nullptr) {
        return;
    }
    std::lock_guard<std::mutex> lk(c->mtx);
    c->inIdx.push_back(index);
    c->inBuf.push_back(buffer);
    c->cv.notify_all();
}

void OnNewOutputBuffer(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData)
{
    EncCtx *c = static_cast<EncCtx *>(userData);
    if (c == nullptr || buffer == nullptr) {
        return;
    }
    OH_AVCodecBufferAttr attr;
    std::memset(&attr, 0, sizeof(attr));
    OH_AVBuffer_GetBufferAttr(buffer, &attr);
    const bool isEos = (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0;
    const bool isCsd = (attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) != 0;
    {
        std::lock_guard<std::mutex> lk(c->mtx);
        c->outCalls++;
        if (isCsd) {
            const uint8_t *addr = OH_AVBuffer_GetAddr(buffer);
            int32_t sz = OH_AVBuffer_GetBufferAttr(buffer, &attr) == AV_ERR_OK ? attr.size : 0;
            if (addr != nullptr && sz > 0 && sz < 8192) {
                c->csd.assign(addr, addr + sz);
            }
        }
        if (!isEos && !isCsd && c->sSizes.size() < 20000) {
            uint8_t *addr = OH_AVBuffer_GetAddr(buffer);
            OH_AVCodecBufferAttr a2;
            std::memset(&a2, 0, sizeof(a2));
            OH_AVBuffer_GetBufferAttr(buffer, &a2);
            if (addr != nullptr && a2.size > 0) {
                int32_t conv = AnnexBToAvcc(addr, a2.size);
                if (conv > 0) {
                    a2.size = conv;
                    OH_AVBuffer_SetBufferAttr(buffer, &a2);
                }
            }
            const uint8_t *src = OH_AVBuffer_GetAddr(buffer);
            int32_t len = a2.size;
            if (src != nullptr && len > 0 && c->mdatFd >= 0 && WriteFdAll(c->mdatFd, src, len)) {
                c->sSizes.push_back(static_cast<uint32_t>(len));
                c->sPts.push_back(a2.pts);
                c->keys.push_back((a2.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME) != 0 ? 1 : 0);
                c->mdatBytes += len;
                c->wrote++;
            } else {
                c->wErr++;
            }
        }
    }
    OH_VideoEncoder_FreeOutputBuffer(codec, index);
    if (isEos) {
        std::lock_guard<std::mutex> lk(c->mtx);
        c->eosOut = true;
        c->cv.notify_all();
    }
}

inline uint8_t Clip(double v)
{
    return static_cast<uint8_t>(v < 0 ? 0 : (v > 255 ? 255 : v));
}

/* RGBA -> NV12（BT.601 全范围近似） */
void RgbaToNv12(const uint8_t *rgba, uint8_t *dst, int32_t w, int32_t h, int32_t stride, int32_t sliceH)
{
    uint8_t *y = dst;
    uint8_t *uv = dst + static_cast<int64_t>(stride > 0 ? stride : w) * (sliceH > 0 ? sliceH : h);
    for (int32_t j = 0; j < h; j++) {
        for (int32_t i = 0; i < w; i++) {
            const uint8_t *p = rgba + (static_cast<int64_t>(j) * w + i) * 4;
            double r = p[0], g = p[1], b = p[2];
            y[static_cast<int64_t>(j) * stride + i] = Clip(0.299 * r + 0.587 * g + 0.114 * b);
        }
    }
    for (int32_t j = 0; j < h / 2; j++) {
        for (int32_t i = 0; i < w / 2; i++) {
            int32_t x0 = i * 2, y0 = j * 2;
            const uint8_t *p0 = rgba + (static_cast<int64_t>(y0) * w + x0) * 4;
            const uint8_t *p1 = rgba + (static_cast<int64_t>(y0) * w + x0 + 1) * 4;
            const uint8_t *p2 = rgba + (static_cast<int64_t>(y0 + 1) * w + x0) * 4;
            const uint8_t *p3 = rgba + (static_cast<int64_t>(y0 + 1) * w + x0 + 1) * 4;
            double r = (p0[0] + p1[0] + p2[0] + p3[0]) / 4.0;
            double g = (p0[1] + p1[1] + p2[1] + p3[1]) / 4.0;
            double b = (p0[2] + p1[2] + p2[2] + p3[2]) / 4.0;
            uint8_t uu = Clip(-0.169 * r - 0.331 * g + 0.5 * b + 128);
            uint8_t vv = Clip(0.5 * r - 0.418 * g - 0.081 * b + 128);
            uint8_t *uPlane = dst + static_cast<int64_t>(stride) * sliceH;
            uint8_t *vPlane = uPlane + static_cast<int64_t>(stride / 2) * (sliceH / 2);
            uPlane[static_cast<int64_t>(j) * (stride / 2) + i] = uu;
            vPlane[static_cast<int64_t>(j) * (stride / 2) + i] = vv;
        }
    }
}

void ReleaseAll()
{
    {
        std::lock_guard<std::mutex> lk(g_ctx.mtx);
        if (g_ctx.muxer != nullptr) {
            OH_AVMuxer_Stop(g_ctx.muxer);
            OH_AVMuxer_Destroy(g_ctx.muxer);
            g_ctx.muxer = nullptr;
        }
    }
    /* 编码器只 Stop 不 Destroy：实测 Destroy 会与内部线程竞态导致进程崩溃，
       实例留到下次 encStart 再回收（进程退出时系统统一释放） */
    if (g_ctx.enc != nullptr && g_ctx.started) {
        OH_VideoEncoder_Stop(g_ctx.enc);
    }
    if (g_ctx.dstFd >= 0) {
        close(g_ctx.dstFd);
        g_ctx.dstFd = -1;
    }
    if (g_ctx.mdatFd >= 0) {
        close(g_ctx.mdatFd);
        g_ctx.mdatFd = -1;
    }
    if (!g_ctx.mdatPath.empty()) {
        unlink(g_ctx.mdatPath.c_str());
        g_ctx.mdatPath.clear();
    }
    g_ctx.inIdx.clear();
    g_ctx.inBuf.clear();
    g_ctx.sSizes.clear();
    g_ctx.sPts.clear();
    g_ctx.keys.clear();
    g_ctx.mdatBytes = 0;
    g_ctx.started = false;
    g_ctx.finishing = false;
    g_ctx.eosOut = false;
    g_ctx.muxTrack = -1;
}

}  // namespace

std::string FrameEncStart(int32_t width, int32_t height, int32_t fps, int32_t bitrate,
                          const std::string &dstPath)
{
    g_skipWrite = true; /* 改为自写 AVC MP4，不再依赖平台封装与 EOS */
    g_ctx.sSizes.clear();
    g_ctx.sPts.clear();
    g_ctx.keys.clear();
    g_ctx.mdatBytes = 0;
    g_ctx.diag.clear();
    g_ctx.pushed = 0;
    g_ctx.wrote = 0;
    g_ctx.wErr = 0;
    g_ctx.outCalls = 0;
    if (g_ctx.started) {
        return "already started";
    }
    if (width <= 0 || height <= 0 || (width & 1) != 0 || (height & 1) != 0) {
        return "bad size";
    }
    g_ctx.width = width;
    g_ctx.height = height;
    g_ctx.fps = fps > 0 ? fps : 30;
    g_ctx.err.clear();
    g_ctx.eosOut = false;
    g_ctx.muxTrack = -1;
    g_ctx.dstPath = dstPath;
    g_ctx.dstFd = open(dstPath.c_str(), O_CREAT | O_RDWR | O_TRUNC, 0644);
    if (g_ctx.dstFd < 0) {
        return "open dst fail";
    }
    if (g_ctx.enc != nullptr) {
        OH_VideoEncoder_Destroy(g_ctx.enc);
        g_ctx.enc = nullptr;
        OH_LOG_Print(LOG_APP, LOG_INFO, ENC_LOG_DOMAIN, ENC_LOG_TAG, "reclaim old encoder on new session");
    }
    /* 编码样本流式落盘的临时文件（FrameEncFinish 组装后删除） */
    g_ctx.mdatPath = dstPath + ".mdat.tmp";
    g_ctx.mdatFd = open(g_ctx.mdatPath.c_str(), O_CREAT | O_RDWR | O_TRUNC, 0644);
    if (g_ctx.mdatFd < 0) {
        ReleaseAll();
        return "open mdat tmp fail";
    }
    g_ctx.enc = OH_VideoEncoder_CreateByMime(OH_AVCODEC_MIMETYPE_VIDEO_AVC);
    if (g_ctx.enc == nullptr) {
        ReleaseAll();
        return "create encoder fail";
    }
    OH_AVCodecCallback cb;
    cb.onError = OnError;
    cb.onStreamChanged = OnStreamChanged;
    cb.onNeedInputBuffer = OnNeedInputBuffer;
    cb.onNewOutputBuffer = OnNewOutputBuffer;
    if (OH_VideoEncoder_RegisterCallback(g_ctx.enc, cb, &g_ctx) != AV_ERR_OK) {
        ReleaseAll();
        return "register callback fail";
    }
    OH_AVFormat *fmt = OH_AVFormat_Create();
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_WIDTH, width);
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_HEIGHT, height);
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_PIXEL_FORMAT, AV_PIXEL_FORMAT_YUVI420);
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_FRAME_RATE, g_ctx.fps);
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_BITRATE, bitrate > 0 ? bitrate : width * height * g_ctx.fps / 8);
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_VIDEO_ENCODE_BITRATE_MODE, BITRATE_MODE_VBR);
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_PROFILE, AVC_PROFILE_BASELINE);
    int32_t ret = OH_VideoEncoder_Configure(g_ctx.enc, fmt);
    OH_AVFormat_Destroy(fmt);
    if (ret != AV_ERR_OK) {
        ReleaseAll();
        return "configure fail " + std::to_string(ret);
    }
    g_ctx.stride = width;
    g_ctx.sliceH = height;
    OH_AVFormat *idf = OH_VideoEncoder_GetInputDescription(g_ctx.enc);
    if (idf != nullptr) {
        int32_t st = 0;
        int32_t sh = 0;
        if (OH_AVFormat_GetIntValue(idf, OH_MD_KEY_VIDEO_STRIDE, &st) && st > 0) {
            g_ctx.stride = st;
        }
        if (OH_AVFormat_GetIntValue(idf, OH_MD_KEY_VIDEO_SLICE_HEIGHT, &sh) && sh > 0) {
            g_ctx.sliceH = sh;
        }
        OH_AVFormat_Destroy(idf);
    }
    if (OH_VideoEncoder_Prepare(g_ctx.enc) != AV_ERR_OK) {
        ReleaseAll();
        return "prepare fail";
    }
    {
        int fd = open((g_ctx.dstPath + ".diag").c_str(), O_CREAT | O_WRONLY | O_TRUNC, 0644);
        if (fd >= 0) {
            std::string d = "start " + std::to_string(width) + "x" + std::to_string(height) +
                " stride=" + std::to_string(g_ctx.stride) + " slice=" + std::to_string(g_ctx.sliceH) + "\n";
            write(fd, d.c_str(), d.size());
            close(fd);
        }
    }
    if (OH_VideoEncoder_Start(g_ctx.enc) != AV_ERR_OK) {
        ReleaseAll();
        return "start fail";
    }
    /* 关键：真实 stride/sliceHeight 必须在 Start 之后再取（Configure 后取到的值是未对齐的） */
    {
        OH_AVFormat *idf2 = OH_VideoEncoder_GetInputDescription(g_ctx.enc);
        if (idf2 != nullptr) {
            int32_t st2 = 0;
            int32_t sh2 = 0;
            if (OH_AVFormat_GetIntValue(idf2, OH_MD_KEY_VIDEO_STRIDE, &st2) && st2 > 0) {
                g_ctx.stride = st2;
            }
            if (OH_AVFormat_GetIntValue(idf2, OH_MD_KEY_VIDEO_SLICE_HEIGHT, &sh2) && sh2 > 0) {
                g_ctx.sliceH = sh2;
            }
            OH_AVFormat_Destroy(idf2);
        }
    }
    g_ctx.started = true;
    return "";
}

std::string FrameEncPush(const uint8_t *rgba, int64_t ptsUs)
{
    if (!g_ctx.started) {
        return "enc not started";
    }
    if (rgba == nullptr) {
        return "frame data null";
    }
    uint32_t idx = 0;
    OH_AVBuffer *buf = nullptr;
    {
        std::unique_lock<std::mutex> lk(g_ctx.mtx);
        if (!g_ctx.err.empty()) {
            return g_ctx.err;
        }
        if (!g_ctx.cv.wait_for(lk, std::chrono::seconds(3), [&]() {
                return !g_ctx.inIdx.empty() || !g_ctx.err.empty();
            })) {
            return "wait input timeout";
        }
        if (!g_ctx.err.empty()) {
            return g_ctx.err;
        }
        idx = g_ctx.inIdx.front();
        g_ctx.inIdx.erase(g_ctx.inIdx.begin());
        if (!g_ctx.inBuf.empty()) {
            buf = g_ctx.inBuf.front();
            g_ctx.inBuf.erase(g_ctx.inBuf.begin());
        }
    }
    if (buf == nullptr) {
        buf = OH_VideoEncoder_GetInputBuffer(g_ctx.enc, idx);
    }
    if (buf == nullptr) {
        return "get input buffer fail";
    }
    uint8_t *addr = OH_AVBuffer_GetAddr(buf);
    int32_t cap = OH_AVBuffer_GetCapacity(buf);
    int32_t st = g_ctx.stride > 0 ? g_ctx.stride : g_ctx.width;
    int32_t sh = g_ctx.sliceH > 0 ? g_ctx.sliceH : g_ctx.height;
    int32_t need = st * sh * 3 / 2;
    if (addr == nullptr || cap < need) {
        return "input buffer small " + std::to_string(cap);
    }
    std::memset(addr, 0, static_cast<size_t>(need));
    RgbaToNv12(rgba, addr, g_ctx.width, g_ctx.height, st, sh);
    OH_AVCodecBufferAttr attr;
    std::memset(&attr, 0, sizeof(attr));
    attr.offset = 0;
    attr.size = need;
    attr.pts = ptsUs;
    attr.flags = AVCODEC_BUFFER_FLAGS_NONE;
    if (OH_AVBuffer_SetBufferAttr(buf, &attr) != AV_ERR_OK) {
        return "set attr fail";
    }
    if (OH_VideoEncoder_PushInputBuffer(g_ctx.enc, idx) != AV_ERR_OK) {
        return "push fail";
    }
    g_ctx.pushed++;
    return "";
}

std::string FrameEncFinish(double fpsOverride)
{
    if (!g_ctx.started) {
        return "not started";
    }
    OH_VideoEncoder_NotifyEndOfStream(g_ctx.enc);
    {
        /* 平台编码器在本机常不回 EOS buffer（实测从未置位），死等会白耗 8 秒。
           改为「已落盘样本数追上已推帧数」即收尾，EOS 只在先到时提前结束；
           5 秒兜底，兼容编码器排空较慢的长片场景。 */
        std::unique_lock<std::mutex> lk(g_ctx.mtx);
        g_ctx.cv.wait_for(lk, std::chrono::seconds(5), [&]() {
            return g_ctx.eosOut || !g_ctx.err.empty() ||
                   (g_ctx.pushed > 0 && g_ctx.wrote >= g_ctx.pushed && g_ctx.mdatBytes > 0);
        });
    }
    /* 给输出回调留出收尾时间，避免 muxer 与回调线程竞态（原 300ms 过长，实测 100ms 足够） */
    for (int i = 0; i < 12; i++) {
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    std::string err = g_ctx.err;
    std::string out = g_ctx.dstPath;
    bool eosGot = g_ctx.eosOut;
    /* 关掉平台封装占用的 fd，改由自写 MP4 落地 */
    if (g_ctx.dstFd >= 0) {
        close(g_ctx.dstFd);
        g_ctx.dstFd = -1;
    }
    if (g_ctx.muxer != nullptr) {
        std::lock_guard<std::mutex> lk(g_ctx.mtx);
        if (g_ctx.muxer != nullptr) {
            OH_AVMuxer_Stop(g_ctx.muxer);
            OH_AVMuxer_Destroy(g_ctx.muxer);
            g_ctx.muxer = nullptr;
        }
    }
    std::vector<uint32_t> sizes;
    std::vector<int64_t> ptsUs;
    std::vector<uint8_t> keys;
    std::vector<uint8_t> csd;
    std::string mdatPath;
    int32_t mdatFd = -1;
    {
        std::lock_guard<std::mutex> lk(g_ctx.mtx);
        sizes.swap(g_ctx.sSizes);
        ptsUs.swap(g_ctx.sPts);
        keys.swap(g_ctx.keys);
        csd = g_ctx.csd;
        mdatPath = g_ctx.mdatPath;
        mdatFd = g_ctx.mdatFd;
        g_ctx.mdatFd = -1;
        g_ctx.mdatPath.clear();
    }
    if (mdatFd >= 0) {
        close(mdatFd);
    }
    std::string we;
    if (!sizes.empty() && !mdatPath.empty()) {
        we = AvcMp4Write(out, g_ctx.width, g_ctx.height, fpsOverride > 0 ? fpsOverride : static_cast<double>(g_ctx.fps),
                         csd, mdatPath, sizes, ptsUs, keys);
    }
    if (!mdatPath.empty()) {
        unlink(mdatPath.c_str());
    }
    {
        int fd = open((out + ".diag").c_str(), O_CREAT | O_WRONLY | O_TRUNC, 0644);
        if (fd >= 0) {
            std::string d = "out=" + std::to_string(g_ctx.outCalls) + " pushed=" + std::to_string(g_ctx.pushed) +
                " wrote=" + std::to_string(g_ctx.wrote) + " werr=" + std::to_string(g_ctx.wErr) +
                " eos=" + std::to_string(eosGot ? 1 : 0) +
                " csd=" + std::to_string(csd.size()) + " " + g_ctx.diag + " mp4=" + (we.empty() ? "ok" : we) + "\n";
            write(fd, d.c_str(), d.size());
            close(fd);
        }
    }
    g_ctx.started = false;
    g_ctx.inIdx.clear();
    g_ctx.inBuf.clear();
    if (!we.empty()) {
        return we;
    }
    return err.empty() ? out : err;
}

void FrameEncAbort()
{
    if (g_ctx.started) {
        ReleaseAll();
    }
}
