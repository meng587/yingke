#include "media_tool.h"
#include "demux_buf.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdlib>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <map>
#include <mutex>
#include <condition_variable>
#include <deque>
#include <new>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

using shiyi::DemuxBuf;

#include <hilog/log.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avsource.h>
#include <multimedia/player_framework/native_avdemuxer.h>
#include <multimedia/player_framework/native_avmuxer.h>
#include <multimedia/player_framework/avtranscoder.h>

#define LOG_DOMAIN 0x3200
#define SHIYI_TAG "ShiYiMedia"

static std::atomic<bool> g_cancel(false);
static std::atomic<bool> g_busy(false);

void RequestCancel()
{
    g_cancel = true;
}

bool IsCancelled()
{
    return g_cancel.load();
}

void ClearCancel()
{
    g_cancel = false;
    g_busy = false;
}

bool IsCancelRequested()
{
    return g_cancel;
}

static int JsonIntVal(const std::string &j, const char *key)
{
    std::string k = std::string("\"") + key + "\":";
    size_t pos = j.find(k);
    if (pos == std::string::npos) {
        return 0;
    }
    return static_cast<int>(strtol(j.c_str() + pos + k.size(), nullptr, 10));
}

static std::string JsonEscape(const std::string &in)
{
    std::string out;
    out.reserve(in.size() + 8);
    for (char c : in) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                out += c;
                break;
        }
    }
    return out;
}

/* ---------------- 文件辅助 ---------------- */

static int32_t OpenFdRead(const std::string &path, int64_t &size)
{
    int32_t fd = open(path.c_str(), O_RDONLY);
    if (fd < 0) {
        return -1;
    }
    struct stat st;
    if (fstat(fd, &st) != 0) {
        close(fd);
        return -1;
    }
    size = static_cast<int64_t>(st.st_size);
    return fd;
}

static int32_t OpenFdWrite(const std::string &path)
{
    return open(path.c_str(), O_RDWR | O_CREAT | O_TRUNC, 0666);
}

/* ---------------- 从 mp4/mov 的 moov 里取视频轨真实时长 ----------------
 * 系统 Source 的 DURATION 取的是 mvhd（最长轨）。音频比视频长的文件（配乐贴短片）
 * 会把界面时长显示成音频长度，所以这里直接解析 moov：找 handler=vide 的 trak 的 mdhd。 */
namespace
{
const char *kMp4Container[] = {"moov", "trak", "mdia", "minf", "stbl", "edts", "dinf", "udta"};

bool ReadAt(int32_t fd, int64_t off, void *buf, size_t n)
{
    return pread(fd, buf, n, static_cast<off_t>(off)) == static_cast<ssize_t>(n);
}

uint32_t BeU32(const uint8_t *p)
{
    return (static_cast<uint32_t>(p[0]) << 24) | (static_cast<uint32_t>(p[1]) << 16) |
           (static_cast<uint32_t>(p[2]) << 8) | static_cast<uint32_t>(p[3]);
}

uint64_t BeU64(const uint8_t *p)
{
    return (static_cast<uint64_t>(BeU32(p)) << 32) | static_cast<uint64_t>(BeU32(p + 4));
}

bool IsContainer(const char *t)
{
    for (const char *c : kMp4Container) {
        if (strncmp(c, t, 4) == 0) {
            return true;
        }
    }
    return false;
}

/** 遍历 box，累计 mdhd(timescale/duration) 与 hdlr(handler) */
void WalkBoxes(int32_t fd, int64_t start, int64_t end, int depth,
               int64_t &timescale, int64_t &duration, int &handlerKind)
{
    if (depth > 4) {
        return;
    }
    int64_t off = start;
    while (off + 8 <= end) {
        uint8_t hdr[16] = {0};
        if (!ReadAt(fd, off, hdr, 8)) {
            return;
        }
        uint64_t bsz = BeU32(hdr);
        char type[5] = {0};
        memcpy(type, hdr + 4, 4);
        int64_t hdrLen = 8;
        if (bsz == 1) {
            if (!ReadAt(fd, off + 8, hdr + 8, 8)) {
                return;
            }
            bsz = BeU64(hdr + 8);
            hdrLen = 16;
        } else if (bsz == 0) {
            bsz = static_cast<uint64_t>(end - off);
        }
        if (bsz < static_cast<uint64_t>(hdrLen) || off + static_cast<int64_t>(bsz) > end) {
            return;
        }
        if (strncmp(type, "mdhd", 4) == 0) {
            uint8_t body[36] = {0};
            const int64_t need = (static_cast<int64_t>(bsz) - hdrLen) < 36 ? (static_cast<int64_t>(bsz) - hdrLen) : 36;
            if (need > 8 && ReadAt(fd, off + hdrLen, body, static_cast<size_t>(need))) {
                if (body[0] == 1) {
                    timescale = static_cast<int64_t>(BeU32(body + 20));
                    duration = static_cast<int64_t>(BeU64(body + 24));
                } else {
                    timescale = static_cast<int64_t>(BeU32(body + 12));
                    duration = static_cast<int64_t>(BeU32(body + 16));
                }
            }
        } else if (strncmp(type, "hdlr", 4) == 0) {
            /* fullbox(4) + pre_defined(4) + handler_type(4) */
            uint8_t body[12] = {0};
            if (ReadAt(fd, off + hdrLen, body, 12)) {
                const char *hnd = reinterpret_cast<const char *>(body + 8);
                if (strncmp(hnd, "vide", 4) == 0) {
                    handlerKind = 1;
                } else if (strncmp(hnd, "soun", 4) == 0) {
                    handlerKind = 2;
                }
            }
        } else if (IsContainer(type)) {
            WalkBoxes(fd, off + hdrLen, off + static_cast<int64_t>(bsz), depth + 1,
                      timescale, duration, handlerKind);
        }
        off += static_cast<int64_t>(bsz);
    }
}
}  // namespace

/** 返回视频轨时长（微秒），解析失败返回 -1 */
static int64_t Mp4VideoDurationUs(int32_t fd, int64_t size)
{
    int64_t off = 0;
    while (off + 8 <= size) {
        uint8_t hdr[16] = {0};
        if (!ReadAt(fd, off, hdr, 8)) {
            return -1;
        }
        uint64_t bsz = BeU32(hdr);
        char type[5] = {0};
        memcpy(type, hdr + 4, 4);
        int64_t hdrLen = 8;
        if (bsz == 1) {
            if (!ReadAt(fd, off + 8, hdr + 8, 8)) {
                return -1;
            }
            bsz = BeU64(hdr + 8);
            hdrLen = 16;
        } else if (bsz == 0) {
            bsz = static_cast<uint64_t>(size - off);
        }
        if (bsz < static_cast<uint64_t>(hdrLen) || off + static_cast<int64_t>(bsz) > size) {
            return -1;
        }
        if (strncmp(type, "moov", 4) == 0) {
            /* moov 里每个 trak 单独算：音轨的 hdlr 不能污染视频轨的判断 */
            int64_t o2 = off + hdrLen;
            const int64_t e2 = off + static_cast<int64_t>(bsz);
            while (o2 + 8 <= e2) {
                uint8_t h2[16] = {0};
                if (!ReadAt(fd, o2, h2, 8)) {
                    return -1;
                }
                uint64_t s2 = BeU32(h2);
                char t2[5] = {0};
                memcpy(t2, h2 + 4, 4);
                int64_t hl2 = 8;
                if (s2 == 1) {
                    if (!ReadAt(fd, o2 + 8, h2 + 8, 8)) {
                        return -1;
                    }
                    s2 = BeU64(h2 + 8);
                    hl2 = 16;
                } else if (s2 == 0) {
                    s2 = static_cast<uint64_t>(e2 - o2);
                }
                if (s2 < static_cast<uint64_t>(hl2) || o2 + static_cast<int64_t>(s2) > e2) {
                    return -1;
                }
                if (strncmp(t2, "trak", 4) == 0) {
                    int64_t ts = 0;
                    int64_t dur = 0;
                    int kind = 0;
                    WalkBoxes(fd, o2 + hl2, o2 + static_cast<int64_t>(s2), 0, ts, dur, kind);
                    if (kind == 1 && ts > 0 && dur > 0) {
                        return static_cast<int64_t>(static_cast<double>(dur) * 1000000.0 /
                                                    static_cast<double>(ts));
                    }
                }
                o2 += static_cast<int64_t>(s2);
            }
            return -1;
        }
        off += static_cast<int64_t>(bsz);
    }
    return -1;
}

/* ---------------- 媒体信息探测 ---------------- */

std::string ProbeMedia(const std::string &path)
{
    int64_t size = 0;
    int32_t fd = OpenFdRead(path, size);
    if (fd < 0) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, SHIYI_TAG, "probe open failed: %{public}s", path.c_str());
        return "";
    }

    MediaInfo info;
    OH_AVSource *source = OH_AVSource_CreateWithFD(fd, 0, size);
    if (source == nullptr) {
        close(fd);
        return "";
    }

    OH_AVFormat *srcFormat = OH_AVSource_GetSourceFormat(source);
    if (srcFormat != nullptr) {
        OH_AVFormat_GetLongValue(srcFormat, OH_MD_KEY_DURATION, &info.durationMs);
        OH_AVFormat_GetIntValue(srcFormat, OH_MD_KEY_TRACK_COUNT, &info.trackCount);
    }

    int32_t trackCount = info.trackCount;
    for (int32_t i = 0; i < trackCount; i++) {
        OH_AVFormat *tf = OH_AVSource_GetTrackFormat(source, static_cast<uint32_t>(i));
        if (tf == nullptr) {
            continue;
        }
        int32_t trackType = -1;
        OH_AVFormat_GetIntValue(tf, OH_MD_KEY_TRACK_TYPE, &trackType);
        const char *mime = nullptr;
        OH_AVFormat_GetStringValue(tf, OH_MD_KEY_CODEC_MIME, &mime);

        if (trackType == MEDIA_TYPE_VID && !info.hasVideo) {
            info.hasVideo = true;
            info.videoMime = (mime != nullptr) ? mime : "";
            OH_AVFormat_GetIntValue(tf, OH_MD_KEY_WIDTH, &info.width);
            OH_AVFormat_GetIntValue(tf, OH_MD_KEY_HEIGHT, &info.height);
            OH_AVFormat_GetIntValue(tf, OH_MD_KEY_ROTATION, &info.rotation);
            OH_AVFormat_GetLongValue(tf, OH_MD_KEY_BITRATE, &info.videoBitrate);
            OH_AVFormat_GetDoubleValue(tf, OH_MD_KEY_FRAME_RATE, &info.frameRate);
            {
                /* 时长以视频轨为准：音轨更长时（配乐贴短片）source 的 duration 会取最长轨，
                   导致界面显示 01:28 而实际只有 1.6 秒 */
                int64_t trackDur = 0;
                if (OH_AVFormat_GetLongValue(tf, OH_MD_KEY_DURATION, &trackDur) == AV_ERR_OK &&
                    trackDur > 0) {
                    info.durationMs = trackDur;
                }
            }
        } else if (trackType == MEDIA_TYPE_AUD && !info.hasAudio) {
            info.hasAudio = true;
            info.audioMime = (mime != nullptr) ? mime : "";
            OH_AVFormat_GetLongValue(tf, OH_MD_KEY_BITRATE, &info.audioBitrate);
        }
    }

    /* 视频轨真实时长：mvhd 会给最长轨，音频比视频长时界面会显示错 */
    if (info.hasVideo) {
        const int64_t vdUs = Mp4VideoDurationUs(fd, size);
        if (vdUs > 0) {
            info.durationMs = vdUs;
        }
    }

    OH_AVSource_Destroy(source);
    close(fd);

    char buf[512];
    if (info.frameRate > 0.01) {
        snprintf(buf, sizeof(buf),
                 "{\"duration\":%lld,\"width\":%d,\"height\":%d,\"rotation\":%d,"
                 "\"videoBitrate\":%lld,\"audioBitrate\":%lld,\"frameRate\":%.2f,"
                 "\"videoMime\":\"%s\",\"audioMime\":\"%s\",\"trackCount\":%d,"
                 "\"hasVideo\":%s,\"hasAudio\":%s}",
                 static_cast<long long>(info.durationMs), info.width, info.height, info.rotation,
                 static_cast<long long>(info.videoBitrate), static_cast<long long>(info.audioBitrate),
                 info.frameRate, JsonEscape(info.videoMime).c_str(), JsonEscape(info.audioMime).c_str(),
                 info.trackCount, info.hasVideo ? "true" : "false", info.hasAudio ? "true" : "false");
    } else {
        snprintf(buf, sizeof(buf),
                 "{\"duration\":%lld,\"width\":%d,\"height\":%d,\"rotation\":%d,"
                 "\"videoBitrate\":%lld,\"audioBitrate\":%lld,\"frameRate\":0,"
                 "\"videoMime\":\"%s\",\"audioMime\":\"%s\",\"trackCount\":%d,"
                 "\"hasVideo\":%s,\"hasAudio\":%s}",
                 static_cast<long long>(info.durationMs), info.width, info.height, info.rotation,
                 static_cast<long long>(info.videoBitrate), static_cast<long long>(info.audioBitrate),
                 JsonEscape(info.videoMime).c_str(), JsonEscape(info.audioMime).c_str(),
                 info.trackCount, info.hasVideo ? "true" : "false", info.hasAudio ? "true" : "false");
    }
    return std::string(buf);
}

/* ---------------- 无损剪辑 / 转封装 ---------------- */

std::string RemuxMedia(const std::string &srcPath, const std::string &dstPath,
                       int64_t startMs, int64_t endMs, int32_t outFormat, int32_t trackMode,
                       const ProgressFn &onProgress, int32_t speedPercent)
{
    int64_t srcSize = 0;
    int32_t srcFd = OpenFdRead(srcPath, srcSize);
    if (srcFd < 0) {
        return "无法打开源文件";
    }

    OH_AVSource *source = OH_AVSource_CreateWithFD(srcFd, 0, srcSize);
    if (source == nullptr) {
        close(srcFd);
        return "源文件解析失败";
    }

    OH_AVFormat *srcFormat = OH_AVSource_GetSourceFormat(source);
    int32_t trackCount = 0;
    int64_t durationUs = 0;
    if (srcFormat != nullptr) {
        OH_AVFormat_GetIntValue(srcFormat, OH_MD_KEY_TRACK_COUNT, &trackCount);
        OH_AVFormat_GetLongValue(srcFormat, OH_MD_KEY_DURATION, &durationUs);
    }

    OH_AVDemuxer *demuxer = OH_AVDemuxer_CreateWithSource(source);
    if (demuxer == nullptr) {
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "解封装器创建失败";
    }

    std::vector<uint32_t> srcTracks;
    int32_t rotation = 0;
    uint32_t videoTrack = 0xFFFFFFFF;
    for (int32_t i = 0; i < trackCount; i++) {
        OH_AVFormat *tf = OH_AVSource_GetTrackFormat(source, static_cast<uint32_t>(i));
        if (tf == nullptr) {
            continue;
        }
        int32_t trackType = -1;
        OH_AVFormat_GetIntValue(tf, OH_MD_KEY_TRACK_TYPE, &trackType);
        if (trackType == MEDIA_TYPE_VID) {
            OH_AVFormat_GetIntValue(tf, OH_MD_KEY_ROTATION, &rotation);
            videoTrack = static_cast<uint32_t>(i);
            if (trackMode != 2) {
                srcTracks.push_back(static_cast<uint32_t>(i));
            }
        } else if (trackType == MEDIA_TYPE_AUD) {
            if (trackMode != 1) {
                srcTracks.push_back(static_cast<uint32_t>(i));
            }
        }
    }

    if (srcTracks.empty()) {
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "没有可用的音视频轨道";
    }

    int32_t dstFd = OpenFdWrite(dstPath);
    if (dstFd < 0) {
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "无法创建输出文件";
    }

    OH_AVMuxer *muxer = OH_AVMuxer_Create(dstFd, static_cast<OH_AVOutputFormat>(outFormat));
    if (muxer == nullptr) {
        close(dstFd);
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "封装器创建失败";
    }

    if (rotation != 0) {
        OH_AVMuxer_SetRotation(muxer, rotation);
    }

    std::map<uint32_t, int32_t> trackMap;
    for (uint32_t t : srcTracks) {
        OH_AVFormat *tf = OH_AVSource_GetTrackFormat(source, t);
        if (tf == nullptr) {
            continue;
        }
        int32_t muxTrack = -1;
        OH_AVErrCode ret = OH_AVMuxer_AddTrack(muxer, &muxTrack, tf);
        if (ret == AV_ERR_OK && muxTrack >= 0) {
            trackMap[t] = muxTrack;
            OH_AVDemuxer_SelectTrackByID(demuxer, t);
        }
    }

    if (trackMap.empty()) {
        OH_AVMuxer_Destroy(muxer);
        close(dstFd);
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "轨道映射失败";
    }

    if (OH_AVMuxer_Start(muxer) != AV_ERR_OK) {
        OH_AVMuxer_Destroy(muxer);
        close(dstFd);
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "封装器启动失败";
    }

    int64_t startUs = startMs > 0 ? startMs * 1000 : 0;
    int64_t endUs = (endMs > startMs) ? endMs * 1000 : durationUs;
    if (endUs <= 0) {
        endUs = durationUs > 0 ? durationUs : INT64_MAX;
    }
    if (startUs > 0) {
        // 对齐到 start 之后的第一个关键帧：保证输出首帧可独立解码
        OH_AVDemuxer_SeekToTime(demuxer, startMs, SEEK_MODE_NEXT_SYNC);
    }

    std::string err;
    int64_t written = 0;

    // 每个轨道一个可增长读取缓冲：大关键帧容量不足自动翻倍重试，不再整任务失败
    std::map<uint32_t, DemuxBuf *> buffers;
    for (const auto &kv : trackMap) {
        size_t cap = kv.first == videoTrack ? 16 * 1024 * 1024 : 4 * 1024 * 1024;
        DemuxBuf *db = new (std::nothrow) DemuxBuf(cap);
        if (db == nullptr) {
            for (const auto &b : buffers) {
                delete b.second;
            }
            OH_AVMuxer_Destroy(muxer);
            close(dstFd);
            OH_AVDemuxer_Destroy(demuxer);
            OH_AVSource_Destroy(source);
            close(srcFd);
            return "内存不足";
        }
        buffers[kv.first] = db;
    }

    // 起点不在 0 时，先探出实际生效起点（>=start 的第一个视频关键帧 pts），
    // 音视频统一从这里裁剪，消除"音频先响、视频还黑着"的段首错位
    int64_t effStartUs = startUs;
    if (startUs > 0 && trackMap.find(videoTrack) != trackMap.end()) {
        DemuxBuf *vbuf = buffers[videoTrack];
        for (int i = 0; i < 600; i++) {
            if (vbuf->ReadSample(demuxer, videoTrack) != DemuxBuf::READ_OK) {
                break;
            }
            OH_AVCodecBufferAttr attr;
            OH_AVBuffer_GetBufferAttr(vbuf->Buffer(), &attr);
            if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
                break;
            }
            if (attr.pts >= startUs && (attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME) != 0) {
                effStartUs = attr.pts;
                break;
            }
        }
        // 预读推进了共享解封装光标，回卷到起点重新定位
        OH_AVDemuxer_SeekToTime(demuxer, startMs, SEEK_MODE_NEXT_SYNC);
    }

    int64_t totalUs = endUs > effStartUs ? endUs - effStartUs : 0;
    int32_t lastProgress = -1;
    bool sawKey = startUs <= 0; // 从 0 读起时首帧天然可解码；裁剪场景等首个关键帧
    std::map<uint32_t, bool> ended;

    while (!g_cancel) {
        bool anyActive = false;
        for (const auto &kv : trackMap) {
            uint32_t srcTrack = kv.first;
            int32_t muxTrack = kv.second;
            if (ended[srcTrack]) {
                continue;
            }
            DemuxBuf *db = buffers[srcTrack];
            DemuxBuf::ReadResult rr = db->ReadSample(demuxer, srcTrack);
            if (rr == DemuxBuf::READ_FATAL) {
                err = "内存不足";
                break;
            }
            if (rr == DemuxBuf::READ_END) {
                // 读取失败不当作硬错误：按本轨结束处理
                ended[srcTrack] = true;
                continue;
            }
            OH_AVBuffer *buffer = db->Buffer();
            OH_AVCodecBufferAttr attr;
            OH_AVBuffer_GetBufferAttr(buffer, &attr);
            if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
                ended[srcTrack] = true;
                continue;
            }
            anyActive = true;

            // 视频必须从关键帧开始，避免花屏首帧
            if (srcTrack == videoTrack && !sawKey) {
                if ((attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME) == 0) {
                    continue;
                }
                sawKey = true;
            }

            if (attr.pts < effStartUs) {
                continue;
            }
            if (attr.pts >= endUs) {
                // 本轨已越过结束点，收尾
                ended[srcTrack] = true;
                continue;
            }

            attr.pts -= effStartUs;
            if (speedPercent != 100 && speedPercent > 0 && srcTrack == videoTrack) {
                // 视频变速：时间戳整体缩放（音频由 MixAudioMedia 的 WSOLA 处理）
                attr.pts = attr.pts * 100 / speedPercent;
            }
            OH_AVBuffer_SetBufferAttr(buffer, &attr);
            if (OH_AVMuxer_WriteSampleBuffer(muxer, static_cast<uint32_t>(muxTrack), buffer) != AV_ERR_OK) {
                err = "写入样本失败";
                break;
            }
            written++;
            if (onProgress && totalUs > 0) {
                int p = static_cast<int>((attr.pts * 100) / totalUs);
                p = p > 100 ? 100 : p;
                if (p != lastProgress) {
                    lastProgress = p;
                    onProgress(p);
                }
            }
        }
        if (!err.empty() || !anyActive) {
            break;
        }
    }

    for (const auto &b : buffers) {
        delete b.second;
    }
    buffers.clear();

    OH_AVMuxer_Stop(muxer);
    OH_AVMuxer_Destroy(muxer);
    close(dstFd);
    OH_AVDemuxer_Destroy(demuxer);
    OH_AVSource_Destroy(source);
    close(srcFd);

    if (g_cancel) {
        return "cancelled";
    }
    if (!err.empty()) {
        return err;
    }
    if (written == 0) {
        return "没有写入任何数据，请检查时间区间";
    }
    return "";
}


/* ---------------- 音画合流（DASH 视频轨 + 音频轨 → 一个 MP4） ---------------- */

namespace {

struct MergePath {
    int32_t fd = -1;
    OH_AVSource *source = nullptr;
    OH_AVDemuxer *demuxer = nullptr;
    uint32_t srcTrack = 0xFFFFFFFF;
    int32_t muxTrack = -1;
    DemuxBuf *buf = nullptr;
    bool eos = false;
    bool pending = false;
    int64_t pts = 0;
    int64_t base = 0;
};

void ClosePath(MergePath &p)
{
    if (p.buf != nullptr) {
        delete p.buf;
        p.buf = nullptr;
    }
    if (p.demuxer != nullptr) {
        OH_AVDemuxer_Destroy(p.demuxer);
        p.demuxer = nullptr;
    }
    if (p.source != nullptr) {
        OH_AVSource_Destroy(p.source);
        p.source = nullptr;
    }
    if (p.fd >= 0) {
        close(p.fd);
        p.fd = -1;
    }
}

/** 打开一个源并选中指定类型的轨道；返回空串表示成功 */
std::string OpenPath(MergePath &p, const std::string &path, int32_t wantType)
{
    int64_t size = 0;
    p.fd = OpenFdRead(path, size);
    if (p.fd < 0) {
        return "无法打开 " + path;
    }
    p.source = OH_AVSource_CreateWithFD(p.fd, 0, size);
    if (p.source == nullptr) {
        return "源解析失败 " + path;
    }
    int32_t trackCount = 0;
    OH_AVFormat *sf = OH_AVSource_GetSourceFormat(p.source);
    if (sf != nullptr) {
        OH_AVFormat_GetIntValue(sf, OH_MD_KEY_TRACK_COUNT, &trackCount);
    }
    p.demuxer = OH_AVDemuxer_CreateWithSource(p.source);
    if (p.demuxer == nullptr) {
        return "解封装器创建失败 " + path;
    }
    for (int32_t i = 0; i < trackCount; i++) {
        OH_AVFormat *tf = OH_AVSource_GetTrackFormat(p.source, static_cast<uint32_t>(i));
        if (tf == nullptr) {
            continue;
        }
        int32_t type = -1;
        OH_AVFormat_GetIntValue(tf, OH_MD_KEY_TRACK_TYPE, &type);
        if (type == wantType) {
            p.srcTrack = static_cast<uint32_t>(i);
            break;
        }
    }
    if (p.srcTrack == 0xFFFFFFFF) {
        return std::string("找不到轨道(类型 ") + std::to_string(wantType) + ") " + path;
    }
    p.buf = new (std::nothrow) DemuxBuf(wantType == MEDIA_TYPE_VID ? 16 * 1024 * 1024 : 4 * 1024 * 1024);
    if (p.buf == nullptr) {
        return "内存不足";
    }
    return "";
}

/** 预读一帧；返回 -1 出错（缓冲分配失败），0 已结束，1 有新帧 */
int ReadNext(MergePath &p)
{
    if (p.eos) {
        return 0;
    }
    DemuxBuf::ReadResult rr = p.buf->ReadSample(p.demuxer, p.srcTrack);
    if (rr == DemuxBuf::READ_FATAL) {
        p.eos = true;
        return -1;
    }
    if (rr == DemuxBuf::READ_END) {
        // 读取失败按本轨结束处理，不再误报硬错误
        p.eos = true;
        return 0;
    }
    OH_AVCodecBufferAttr attr;
    OH_AVBuffer_GetBufferAttr(p.buf->Buffer(), &attr);
    if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
        p.eos = true;
        return 0;
    }
    p.pts = attr.pts;
    p.pending = true;
    return 1;
}

int WritePending(OH_AVMuxer *muxer, MergePath &p)
{
    OH_AVBuffer *avbuf = p.buf->Buffer();
    OH_AVCodecBufferAttr attr;
    OH_AVBuffer_GetBufferAttr(avbuf, &attr);
    attr.pts = p.pts - p.base;
    if (attr.pts < 0) {
        attr.pts = 0;
    }
    OH_AVBuffer_SetBufferAttr(avbuf, &attr);
    p.pending = false;
    if (OH_AVMuxer_WriteSampleBuffer(muxer, static_cast<uint32_t>(p.muxTrack), avbuf) != AV_ERR_OK) {
        return -1;
    }
    return 0;
}

} // namespace

std::string MergeMedia(const std::string &videoPath, const std::string &audioPath,
                       const std::string &dstPath, const ProgressFn &onProgress)
{
    MergePath vp;
    MergePath ap;

    std::string err = OpenPath(vp, videoPath, MEDIA_TYPE_VID);
    if (err.empty()) {
        err = OpenPath(ap, audioPath, MEDIA_TYPE_AUD);
    }
    if (!err.empty()) {
        ClosePath(vp);
        ClosePath(ap);
        return err;
    }

    // 系统封装器只认 h264/hevc：VP9（2K/4K 档）改走自写 MP4 封装，不重新编码
    {
        OH_AVFormat *vchk = OH_AVSource_GetTrackFormat(vp.source, vp.srcTrack);
        const char *vmime = nullptr;
        if (vchk != nullptr) {
            OH_AVFormat_GetStringValue(vchk, OH_MD_KEY_CODEC_MIME, &vmime);
        }
        std::string vm = vmime != nullptr ? vmime : "";
        bool platOk = vm.find("avc") != std::string::npos || vm.find("hevc") != std::string::npos ||
                      vm.find("h265") != std::string::npos;
        if (!platOk) {
            ClosePath(vp);
            ClosePath(ap);
            OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, SHIYI_TAG,
                         "video codec %{public}s -> PackVp9Mp4", vm.c_str());
            return PackVp9Mp4(videoPath, audioPath, dstPath, onProgress);
        }
    }

    int32_t dstFd = OpenFdWrite(dstPath);
    if (dstFd < 0) {
        ClosePath(vp);
        ClosePath(ap);
        return "无法创建输出文件";
    }

    OH_AVMuxer *muxer = OH_AVMuxer_Create(dstFd, AV_OUTPUT_FORMAT_MPEG_4);
    if (muxer == nullptr) {
        close(dstFd);
        ClosePath(vp);
        ClosePath(ap);
        return "封装器创建失败";
    }

    OH_AVFormat *vfmt = OH_AVSource_GetTrackFormat(vp.source, vp.srcTrack);
    OH_AVFormat *afmt = OH_AVSource_GetTrackFormat(ap.source, ap.srcTrack);
    if (vfmt == nullptr || afmt == nullptr ||
        OH_AVMuxer_AddTrack(muxer, &vp.muxTrack, vfmt) != AV_ERR_OK ||
        OH_AVMuxer_AddTrack(muxer, &ap.muxTrack, afmt) != AV_ERR_OK) {
        OH_AVMuxer_Destroy(muxer);
        close(dstFd);
        ClosePath(vp);
        ClosePath(ap);
        return "轨道映射失败";
    }

    int32_t rotation = 0;
    OH_AVFormat_GetIntValue(vfmt, OH_MD_KEY_ROTATION, &rotation);
    if (rotation != 0) {
        OH_AVMuxer_SetRotation(muxer, rotation);
    }

    OH_AVDemuxer_SelectTrackByID(vp.demuxer, vp.srcTrack);
    OH_AVDemuxer_SelectTrackByID(ap.demuxer, ap.srcTrack);

    if (OH_AVMuxer_Start(muxer) != AV_ERR_OK) {
        OH_AVMuxer_Destroy(muxer);
        close(dstFd);
        ClosePath(vp);
        ClosePath(ap);
        return "封装器启动失败";
    }

    // 两路各自预读首帧，取较小 pts 作为共同基准，保证输出从 0 开始
    ReadNext(vp);
    ReadNext(ap);
    int64_t base = 0;
    if (vp.pending && ap.pending) {
        base = vp.pts < ap.pts ? vp.pts : ap.pts;
    } else if (vp.pending) {
        base = vp.pts;
    } else if (ap.pending) {
        base = ap.pts;
    }
    vp.base = base;
    ap.base = base;

    int64_t totalUs = 0;
    OH_AVFormat *sfv = OH_AVSource_GetSourceFormat(vp.source);
    if (sfv != nullptr) {
        OH_AVFormat_GetLongValue(sfv, OH_MD_KEY_DURATION, &totalUs);
    }
    /* 以视频轨时长为准：音轨比视频长时（例如把整段音乐贴到短片），超出部分必须丢掉，
       否则产物会变成"音频 88s + 视频 1.6s"的错位文件 */
    int64_t vidDurUs = 0;
    if (vfmt != nullptr) {
        OH_AVFormat_GetLongValue(vfmt, OH_MD_KEY_DURATION, &vidDurUs);
    }
    if (vidDurUs <= 0) {
        vidDurUs = totalUs;
    }
    if (vidDurUs > 0) {
        totalUs = vidDurUs;
    }

    int64_t written = 0;
    int32_t lastProgress = -1;

    while (!g_cancel) {
        bool vReady = vp.pending;
        bool aReady = ap.pending;
        if (!vReady && !aReady) {
            break;
        }
        // 谁时间早先写谁，保证输出里音视频交错有序
        MergePath *pick = nullptr;
        if (vReady && aReady) {
            pick = (vp.pts <= ap.pts) ? &vp : &ap;
        } else {
            pick = vReady ? &vp : &ap;
        }
        if (WritePending(muxer, *pick) != 0) {
            err = "写入样本失败";
            break;
        }
        written++;
        /* 音轨超出视频时长：截断，不再往后写（视频短、音频长的情况） */
        if (vidDurUs > 0 && pick == &ap && (ap.pts - base) >= vidDurUs) {
            ap.pending = false;
            continue;
        }
        int64_t curPts = pick->pts - base;
        if (onProgress && totalUs > 0) {
            int p = static_cast<int>((curPts * 100) / totalUs);
            p = p > 100 ? 100 : p;
            if (p != lastProgress) {
                lastProgress = p;
                onProgress(p);
            }
        }
        if (ReadNext(*pick) < 0) {
            err = "读取样本失败";
            break;
        }
    }

    OH_AVMuxer_Stop(muxer);
    OH_AVMuxer_Destroy(muxer);
    close(dstFd);
    ClosePath(vp);
    ClosePath(ap);

    if (g_cancel) {
        return "cancelled";
    }
    if (!err.empty()) {
        return err;
    }
    if (written == 0) {
        return "没有读到可合成的音画数据";
    }
    return "";
}

/* ---------------- 转码压缩 ---------------- */

struct TranscodeWatcher {
    std::mutex mtx;
    std::condition_variable cv;
    bool done = false;
    bool failed = false;
    std::string msg;
    ProgressFn progress; // 进度回调随 watcher 走，不再依赖进程级全局变量
};

static void OnTranscodeState(OH_AVTranscoder *transcoder, OH_AVTranscoder_State state, void *userData)
{
    TranscodeWatcher *w = static_cast<TranscodeWatcher *>(userData);
    if (w == nullptr) {
        return;
    }
    if (state == AVTRANSCODER_COMPLETED || state == AVTRANSCODER_CANCELLED) {
        std::unique_lock<std::mutex> lock(w->mtx);
        w->done = true;
        w->cv.notify_all();
    }
}

static void OnTranscodeError(OH_AVTranscoder *transcoder, int32_t errorCode, const char *errorMsg, void *userData)
{
    TranscodeWatcher *w = static_cast<TranscodeWatcher *>(userData);
    if (w == nullptr) {
        return;
    }
    std::unique_lock<std::mutex> lock(w->mtx);
    w->failed = true;
    w->done = true;
    w->msg = std::string("转码失败(") + std::to_string(errorCode) + ") " +
             (errorMsg != nullptr ? errorMsg : "");
    w->cv.notify_all();
}

static void OnTranscodeProgress(OH_AVTranscoder *transcoder, int32_t progress, void *userData)
{
    TranscodeWatcher *w = static_cast<TranscodeWatcher *>(userData);
    if (w == nullptr) {
        return;
    }
    ProgressFn fn;
    {
        std::lock_guard<std::mutex> lock(w->mtx);
        fn = w->progress;
    }
    if (fn) {
        fn(progress);
    }
}

std::string TranscodeMedia(const std::string &srcPath, const std::string &dstPath,
                           const TranscodeOptions &opts, const ProgressFn &onProgress)
{
    int64_t srcSize = 0;
    int32_t srcFd = OpenFdRead(srcPath, srcSize);
    if (srcFd < 0) {
        return "无法打开源文件";
    }
    int32_t dstFd = OpenFdWrite(dstPath);
    if (dstFd < 0) {
        close(srcFd);
        return "无法创建输出文件";
    }

    TranscodeWatcher watcher;
    watcher.progress = onProgress;

    /* 先探源：上采样/无音轨时乱设输出参数会让 Prepare 报 INVALID_VAL(3) */
    std::string probeJson = ProbeMedia(srcPath);
    int srcW = JsonIntVal(probeJson, "width");
    int srcH = JsonIntVal(probeJson, "height");
    int srcRot = JsonIntVal(probeJson, "rotation");
    bool srcHasAudio = probeJson.find("\"hasAudio\":true") != std::string::npos;
    int dispW = (srcRot % 180 == 90) ? srcH : srcW;
    int dispH = (srcRot % 180 == 90) ? srcW : srcH;

    int dstW = opts.width;
    int dstH = opts.height;
    if (dstW > 0 && dstH > 0 && dispW > 0 && dispH > 0) {
        if (!opts.allowUpscale && (dstW > dispW || dstH > dispH)) {
            double k = std::min(static_cast<double>(dispW) / dstW, static_cast<double>(dispH) / dstH);
            dstW = static_cast<int>(dstW * k / 2.0) * 2;
            dstH = static_cast<int>(dstH * k / 2.0) * 2;
            if (dstW < 2) {
                dstW = 2;
            }
            if (dstH < 2) {
                dstH = 2;
            }
        }
        /* 转码器要的是编码方向的尺寸，旋转 90/270 的源需要换回来 */
        if (srcRot % 180 == 90) {
            int t = dstW;
            dstW = dstH;
            dstH = t;
        }
        if (dstW == srcW && dstH == srcH) {
            dstW = 0;   /* 与源一致就不设，交给转码器沿用源尺寸 */
            dstH = 0;
        }
    }

    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, SHIYI_TAG,
                 "transcode src %{public}dx%{public}d rot %{public}d audio %{public}d, dst %{public}dx%{public}d",
                 srcW, srcH, srcRot, srcHasAudio ? 1 : 0, dstW, dstH);

    OH_AVTranscoder_Config *config = OH_AVTranscoderConfig_Create();
    OH_AVTranscoderConfig_SetSrcFD(config, srcFd, 0, srcSize);
    OH_AVTranscoderConfig_SetDstFD(config, dstFd);
    OH_AVTranscoderConfig_SetDstFileType(config, static_cast<OH_AVOutputFormat>(opts.outFormat));
    if (opts.videoMime.empty()) {
        OH_AVTranscoderConfig_SetDstVideoType(config, "video/avc");
    } else {
        OH_AVTranscoderConfig_SetDstVideoType(config, opts.videoMime.c_str());
    }
    if (!opts.audioMime.empty() && srcHasAudio) {
        OH_AVTranscoderConfig_SetDstAudioType(config, opts.audioMime.c_str());
    }
    if (opts.videoBitrate > 0) {
        OH_AVTranscoderConfig_SetDstVideoBitrate(config, opts.videoBitrate);
    }
    if (opts.audioBitrate > 0) {
        OH_AVTranscoderConfig_SetDstAudioBitrate(config, opts.audioBitrate);
    }
    if (dstW > 0 && dstH > 0) {
        OH_AVTranscoderConfig_SetDstVideoResolution(config, dstW, dstH);
    }

    OH_AVTranscoder *transcoder = OH_AVTranscoder_Create();
    OH_AVTranscoder_SetStateCallback(transcoder, OnTranscodeState, &watcher);
    OH_AVTranscoder_SetErrorCallback(transcoder, OnTranscodeError, &watcher);
    OH_AVTranscoder_SetProgressUpdateCallback(transcoder, OnTranscodeProgress, &watcher);

    OH_AVErrCode ret = OH_AVTranscoder_Prepare(transcoder, config);
    if (ret != AV_ERR_OK) {
        OH_AVTranscoder_Release(transcoder);
        OH_AVTranscoderConfig_Release(config);
        close(srcFd);
        close(dstFd);
        return "转码准备失败(" + std::to_string(static_cast<int>(ret)) + ")";
    }
    ret = OH_AVTranscoder_Start(transcoder);
    if (ret != AV_ERR_OK) {
        OH_AVTranscoder_Release(transcoder);
        OH_AVTranscoderConfig_Release(config);
        close(srcFd);
        close(dstFd);
        return "转码启动失败(" + std::to_string(static_cast<int>(ret)) + ")";
    }

    std::string err;
    {
        std::unique_lock<std::mutex> lock(watcher.mtx);
        while (!watcher.done) {
            if (g_cancel) {
                OH_AVTranscoder_Cancel(transcoder);
                break;
            }
            watcher.cv.wait_for(lock, std::chrono::milliseconds(200));
        }
        if (watcher.failed) {
            err = watcher.msg;
        }
    }

    OH_AVTranscoder_Release(transcoder);
    OH_AVTranscoderConfig_Release(config);
    close(srcFd);
    close(dstFd);

    if (g_cancel) {
        return "cancelled";
    }
    return err;
}

/* ---------------- 多段拼接（单源多区间 → 一个 MP4） ---------------- */

namespace {

struct CutRange {
    int64_t startUs = 0;
    int64_t endUs = 0;
    int64_t offsetUs = 0;
};

/** 解析 "0,1200;3000,5000"（单位毫秒），按顺序去重叠 */
bool ParseCuts(const std::string &text, std::vector<CutRange> &out)
{
    out.clear();
    size_t pos = 0;
    while (pos < text.size()) {
        size_t semi = text.find(';', pos);
        std::string item = text.substr(pos, semi == std::string::npos ? std::string::npos : semi - pos);
        size_t comma = item.find(',');
        if (comma != std::string::npos) {
            std::string a = item.substr(0, comma);
            std::string b = item.substr(comma + 1);
            if (!a.empty() && !b.empty()) {
                int64_t s = std::atoll(a.c_str());
                int64_t e = std::atoll(b.c_str());
                if (e > s) {
                    CutRange r;
                    r.startUs = s * 1000;
                    r.endUs = e * 1000;
                    out.push_back(r);
                }
            }
        }
        if (semi == std::string::npos) {
            break;
        }
        pos = semi + 1;
    }
    // 保持时间轴顺序：复制的片段区间相同是合法用法，不能按重叠裁剪或重排
    int64_t acc = 0;
    for (size_t i = 0; i < out.size(); i++) {
        out[i].offsetUs = acc;
        acc += out[i].endUs - out[i].startUs;
    }
    return !out.empty();
}

} // namespace

std::string ConcatMedia(const std::string &srcPath, const std::string &dstPath,
                        const std::string &ranges, const ProgressFn &onProgress)
{
    std::vector<CutRange> cuts;
    if (!ParseCuts(ranges, cuts)) {
        return "拼接区间无效";
    }

    int64_t size = 0;
    int32_t srcFd = OpenFdRead(srcPath, size);
    if (srcFd < 0) {
        return "无法打开源文件";
    }
    OH_AVSource *source = OH_AVSource_CreateWithFD(srcFd, 0, size);
    if (source == nullptr) {
        close(srcFd);
        return "源解析失败";
    }
    OH_AVDemuxer *demuxer = OH_AVDemuxer_CreateWithSource(source);
    if (demuxer == nullptr) {
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "解封装器创建失败";
    }

    int32_t trackCount = 0;
    OH_AVFormat *sf = OH_AVSource_GetSourceFormat(source);
    if (sf != nullptr) {
        OH_AVFormat_GetIntValue(sf, OH_MD_KEY_TRACK_COUNT, &trackCount);
    }

    // 只取音视频轨（视频 + 可选音频）
    uint32_t videoTrack = 0xFFFFFFFF;
    uint32_t audioTrack = 0xFFFFFFFF;
    for (int32_t i = 0; i < trackCount; i++) {
        OH_AVFormat *tf = OH_AVSource_GetTrackFormat(source, static_cast<uint32_t>(i));
        if (tf == nullptr) {
            continue;
        }
        int32_t type = -1;
        OH_AVFormat_GetIntValue(tf, OH_MD_KEY_TRACK_TYPE, &type);
        if (type == MEDIA_TYPE_VID && videoTrack == 0xFFFFFFFF) {
            videoTrack = static_cast<uint32_t>(i);
        } else if (type == MEDIA_TYPE_AUD && audioTrack == 0xFFFFFFFF) {
            audioTrack = static_cast<uint32_t>(i);
        }
    }
    if (videoTrack == 0xFFFFFFFF) {
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "源文件没有视频轨";
    }

    std::string videoMime;
    OH_AVFormat *vfmt = OH_AVSource_GetTrackFormat(source, videoTrack);
    if (vfmt != nullptr) {
        const char *mime = nullptr;
        OH_AVFormat_GetStringValue(vfmt, OH_MD_KEY_CODEC_MIME, &mime);
        videoMime = (mime != nullptr) ? mime : "";
    }
    if (videoMime.find("vp9") != std::string::npos || videoMime.find("vp09") != std::string::npos ||
        videoMime.find("av01") != std::string::npos) {
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "VP9/AV1 暂不支持多段拼接，请单段导出或先转码";
    }

    int64_t dstFd = OpenFdWrite(dstPath);
    if (dstFd < 0) {
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "无法创建输出文件";
    }

    OH_AVMuxer *muxer = OH_AVMuxer_Create(static_cast<int32_t>(dstFd), AV_OUTPUT_FORMAT_MPEG_4);
    if (muxer == nullptr) {
        close(dstFd);
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "封装器创建失败";
    }

    std::map<uint32_t, int32_t> trackMap;
    int32_t muxV = -1;
    int32_t muxA = -1;
    if (vfmt == nullptr || OH_AVMuxer_AddTrack(muxer, &muxV, vfmt) != AV_ERR_OK || muxV < 0) {
        OH_AVMuxer_Destroy(muxer);
        close(dstFd);
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "轨道映射失败（该编码不支持无损拼接，请先转码）";
    }
    trackMap[videoTrack] = muxV;

    if (audioTrack != 0xFFFFFFFF) {
        OH_AVFormat *afmt = OH_AVSource_GetTrackFormat(source, audioTrack);
        if (afmt != nullptr && OH_AVMuxer_AddTrack(muxer, &muxA, afmt) == AV_ERR_OK && muxA >= 0) {
            trackMap[audioTrack] = muxA;
        }
    }

    int32_t rotation = 0;
    OH_AVFormat_GetIntValue(vfmt, OH_MD_KEY_ROTATION, &rotation);
    if (rotation != 0) {
        OH_AVMuxer_SetRotation(muxer, rotation);
    }

    for (const auto &kv : trackMap) {
        OH_AVDemuxer_SelectTrackByID(demuxer, kv.first);
    }

    std::map<uint32_t, DemuxBuf *> buffers;
    for (const auto &kv : trackMap) {
        size_t cap = kv.first == videoTrack ? 16 * 1024 * 1024 : 4 * 1024 * 1024;
        DemuxBuf *db = new (std::nothrow) DemuxBuf(cap);
        if (db == nullptr) {
            for (const auto &b : buffers) {
                delete b.second;
            }
            OH_AVMuxer_Destroy(muxer);
            close(dstFd);
            OH_AVDemuxer_Destroy(demuxer);
            OH_AVSource_Destroy(source);
            close(srcFd);
            return "内存不足";
        }
        buffers[kv.first] = db;
    }

    if (OH_AVMuxer_Start(muxer) != AV_ERR_OK) {
        for (const auto &b : buffers) {
            delete b.second;
        }
        OH_AVMuxer_Destroy(muxer);
        close(dstFd);
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "封装器启动失败";
    }

    int64_t totalUs = cuts.back().offsetUs + (cuts.back().endUs - cuts.back().startUs);
    int64_t written = 0;
    int32_t lastProgress = -1;
    std::string err;
    int64_t outCursor = 0; // 输出时间线游标：按每段实际裁出的时长推进，段间不留空档

    for (size_t ci = 0; ci < cuts.size() && !g_cancel && err.empty(); ci++) {
        const CutRange &cut = cuts[ci];
        // 定位到区间起点之前最近的同步帧，保证首帧可独立解码
        OH_AVDemuxer_SeekToTime(demuxer, cut.startUs / 1000, SEEK_MODE_PREVIOUS_SYNC);

        // 预扫视频轨：找到 >= 本段起点的第一个关键帧作为本段实际生效起点，
        // 音视频统一从该帧裁剪，消除段首"音频先响、视频还黑着"的错位
        int64_t effStartUs = cut.endUs;
        bool found = false;
        if (buffers.find(videoTrack) != buffers.end()) {
            DemuxBuf *vbuf = buffers[videoTrack];
            for (int i = 0; i < 2400; i++) {
                if (vbuf->ReadSample(demuxer, videoTrack) != DemuxBuf::READ_OK) {
                    break;
                }
                OH_AVCodecBufferAttr attr;
                OH_AVBuffer_GetBufferAttr(vbuf->Buffer(), &attr);
                if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
                    break;
                }
                if (attr.pts >= cut.endUs) {
                    break;
                }
                if (attr.pts >= cut.startUs && (attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME) != 0) {
                    effStartUs = attr.pts;
                    found = true;
                    break;
                }
            }
        }
        // 预扫推进了共享解封装光标，回卷重新定位
        OH_AVDemuxer_SeekToTime(demuxer, cut.startUs / 1000, SEEK_MODE_PREVIOUS_SYNC);
        if (!found || effStartUs >= cut.endUs) {
            // 本段内找不到可用关键帧（区间落在末个关键帧之后），跳过该段
            continue;
        }

        bool sawKey = false;
        int64_t deadlineUs = cut.endUs;
        std::map<uint32_t, bool> segDone;

        while (true) {
            if (g_cancel) {
                break;
            }
            bool anyActive = false;
            for (const auto &kv : trackMap) {
                uint32_t srcTrack = kv.first;
                int32_t muxTrack = kv.second;
                if (segDone[srcTrack]) {
                    continue;
                }
                DemuxBuf *db = buffers[srcTrack];
                DemuxBuf::ReadResult rr = db->ReadSample(demuxer, srcTrack);
                if (rr == DemuxBuf::READ_FATAL) {
                    err = "内存不足";
                    break;
                }
                if (rr == DemuxBuf::READ_END) {
                    // 读取失败不当作硬错误：按本轨结束处理
                    segDone[srcTrack] = true;
                    continue;
                }
                OH_AVBuffer *buffer = db->Buffer();
                OH_AVCodecBufferAttr attr;
                OH_AVBuffer_GetBufferAttr(buffer, &attr);
                if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
                    segDone[srcTrack] = true;
                    continue;
                }
                anyActive = true;

                if (attr.pts < effStartUs) {
                    continue;
                }
                if (attr.pts >= deadlineUs) {
                    // 本轨已越过本段终点
                    segDone[srcTrack] = true;
                    continue;
                }

                // 视频必须从关键帧起步，否则首帧花屏
                if (srcTrack == videoTrack && !sawKey) {
                    if ((attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME) == 0) {
                        continue;
                    }
                    sawKey = true;
                }

                // 输出时间 = 源时间 - 本段实际起点 + 前面各段累计的实际时长
                attr.pts = attr.pts - effStartUs + outCursor;
                OH_AVBuffer_SetBufferAttr(buffer, &attr);
                if (OH_AVMuxer_WriteSampleBuffer(muxer, static_cast<uint32_t>(muxTrack), buffer) != AV_ERR_OK) {
                    err = "写入样本失败";
                    break;
                }
                written++;
                if (onProgress != nullptr && totalUs > 0) {
                    int p = static_cast<int>((attr.pts * 100) / totalUs);
                    p = p > 99 ? 99 : p;
                    if (p != lastProgress) {
                        lastProgress = p;
                        onProgress(p);
                    }
                }
            }
            if (!err.empty() || !anyActive) {
                break;
            }
        }
        outCursor += cut.endUs - effStartUs;
    }

    for (const auto &b : buffers) {
        delete b.second;
    }
    buffers.clear();

    OH_AVMuxer_Stop(muxer);
    OH_AVMuxer_Destroy(muxer);
    close(dstFd);
    OH_AVDemuxer_Destroy(demuxer);
    OH_AVSource_Destroy(source);
    close(srcFd);

    if (g_cancel) {
        return "cancelled";
    }
    if (!err.empty()) {
        return err;
    }
    if (written == 0) {
        return "没有写入任何数据，请检查拼接区间";
    }
    if (onProgress != nullptr) {
        onProgress(100);
    }
    return "";
}


/* ---------------- 多段音频精确拼接（时间轴对齐，不按关键帧） ---------------- */

std::string ConcatAudioExact(const std::string &srcPath, const std::string &dstPath,
                             const std::string &ranges, const ProgressFn &onProgress)
{
    std::vector<CutRange> cuts;
    if (!ParseCuts(ranges, cuts)) {
        return "拼接区间无效";
    }
    int64_t srcSize = 0;
    int32_t srcFd = OpenFdRead(srcPath, srcSize);
    if (srcFd < 0) {
        return "无法打开源文件";
    }
    OH_AVSource *source = OH_AVSource_CreateWithFD(srcFd, 0, srcSize);
    if (source == nullptr) {
        close(srcFd);
        return "源解析失败";
    }
    int32_t trackCount = 0;
    OH_AVFormat *sf = OH_AVSource_GetSourceFormat(source);
    if (sf != nullptr) {
        OH_AVFormat_GetIntValue(sf, OH_MD_KEY_TRACK_COUNT, &trackCount);
    }
    uint32_t audioTrack = 0xFFFFFFFF;
    for (int32_t i = 0; i < trackCount; i++) {
        OH_AVFormat *tf = OH_AVSource_GetTrackFormat(source, static_cast<uint32_t>(i));
        if (tf == nullptr) {
            continue;
        }
        int32_t type = -1;
        OH_AVFormat_GetIntValue(tf, OH_MD_KEY_TRACK_TYPE, &type);
        if (type == MEDIA_TYPE_AUD) {
            audioTrack = static_cast<uint32_t>(i);
            break;
        }
    }
    if (audioTrack == 0xFFFFFFFF) {
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "源文件没有音轨";
    }
    OH_AVFormat *afmt = OH_AVSource_GetTrackFormat(source, audioTrack);
    OH_AVDemuxer *demuxer = OH_AVDemuxer_CreateWithSource(source);
    if (demuxer == nullptr || afmt == nullptr) {
        if (demuxer != nullptr) {
            OH_AVDemuxer_Destroy(demuxer);
        }
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "解封装器创建失败";
    }
    int32_t dstFd = OpenFdWrite(dstPath);
    if (dstFd < 0) {
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "无法创建输出文件";
    }
    OH_AVMuxer *muxer = OH_AVMuxer_Create(dstFd, AV_OUTPUT_FORMAT_M4A);
    int32_t muxA = -1;
    if (muxer == nullptr || OH_AVMuxer_AddTrack(muxer, &muxA, afmt) != AV_ERR_OK || muxA < 0) {
        if (muxer != nullptr) {
            OH_AVMuxer_Destroy(muxer);
        }
        close(dstFd);
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "封装器创建失败";
    }
    OH_AVDemuxer_SelectTrackByID(demuxer, audioTrack);
    if (OH_AVMuxer_Start(muxer) != AV_ERR_OK) {
        OH_AVMuxer_Destroy(muxer);
        close(dstFd);
        OH_AVDemuxer_Destroy(demuxer);
        OH_AVSource_Destroy(source);
        close(srcFd);
        return "封装器启动失败";
    }

    DemuxBuf db(4 * 1024 * 1024);
    std::string err;
    int64_t outCursor = 0;
    int64_t written = 0;
    for (size_t ci = 0; ci < cuts.size() && !g_cancel && err.empty(); ci++) {
        const CutRange &cut = cuts[ci];
        OH_AVDemuxer_SeekToTime(demuxer, cut.startUs / 1000, SEEK_MODE_PREVIOUS_SYNC);
        while (!g_cancel) {
            DemuxBuf::ReadResult rr = db.ReadSample(demuxer, audioTrack);
            if (rr != DemuxBuf::READ_OK) {
                break;
            }
            OH_AVBuffer *buffer = db.Buffer();
            OH_AVCodecBufferAttr attr;
            OH_AVBuffer_GetBufferAttr(buffer, &attr);
            if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
                break;
            }
            if (attr.pts < cut.startUs) {
                continue;
            }
            if (attr.pts >= cut.endUs) {
                break;
            }
            attr.pts = attr.pts - cut.startUs + outCursor;
            OH_AVBuffer_SetBufferAttr(buffer, &attr);
            if (OH_AVMuxer_WriteSampleBuffer(muxer, static_cast<uint32_t>(muxA), buffer) != AV_ERR_OK) {
                err = "写入样本失败";
                break;
            }
            written++;
        }
        outCursor += cut.endUs - cut.startUs;
    }

    OH_AVMuxer_Stop(muxer);
    OH_AVMuxer_Destroy(muxer);
    close(dstFd);
    OH_AVDemuxer_Destroy(demuxer);
    OH_AVSource_Destroy(source);
    close(srcFd);
    if (g_cancel) {
        return "cancelled";
    }
    if (!err.empty()) {
        return err;
    }
    if (written == 0) {
        return "没有写入任何音频数据";
    }
    if (onProgress != nullptr) {
        onProgress(100);
    }
    return "";
}

/* ---------------- 多文件首尾拼接（不同来源） ---------------- */

namespace {

/** 一段已打开的输入：source + 轨道定位（demuxer 延迟创建） */
struct OpenSeg {
    int32_t fd = -1;
    int64_t size = 0;
    OH_AVSource *source = nullptr;
    OH_AVDemuxer *demuxer = nullptr;
    uint32_t vTrack = 0xFFFFFFFF;
    uint32_t aTrack = 0xFFFFFFFF;
    OH_AVFormat *vFmt = nullptr;
    OH_AVFormat *aFmt = nullptr;

    ~OpenSeg()
    {
        Close();
    }

    void Close()
    {
        if (demuxer != nullptr) {
            OH_AVDemuxer_Destroy(demuxer);
            demuxer = nullptr;
        }
        if (source != nullptr) {
            OH_AVSource_Destroy(source);
            source = nullptr;
        }
        if (fd >= 0) {
            close(fd);
            fd = -1;
        }
        vFmt = nullptr;
        aFmt = nullptr;
        vTrack = 0xFFFFFFFF;
        aTrack = 0xFFFFFFFF;
    }

    bool Open(const std::string &path)
    {
        fd = OpenFdRead(path, size);
        if (fd < 0) {
            return false;
        }
        source = OH_AVSource_CreateWithFD(fd, 0, size);
        if (source == nullptr) {
            Close();
            return false;
        }
        int32_t trackCount = 0;
        OH_AVFormat *sf = OH_AVSource_GetSourceFormat(source);
        if (sf != nullptr) {
            OH_AVFormat_GetIntValue(sf, OH_MD_KEY_TRACK_COUNT, &trackCount);
        }
        for (int32_t i = 0; i < trackCount; i++) {
            OH_AVFormat *tf = OH_AVSource_GetTrackFormat(source, static_cast<uint32_t>(i));
            if (tf == nullptr) {
                continue;
            }
            int32_t type = -1;
            OH_AVFormat_GetIntValue(tf, OH_MD_KEY_TRACK_TYPE, &type);
            if (type == MEDIA_TYPE_VID && vTrack == 0xFFFFFFFF) {
                vTrack = static_cast<uint32_t>(i);
            } else if (type == MEDIA_TYPE_AUD && aTrack == 0xFFFFFFFF) {
                aTrack = static_cast<uint32_t>(i);
            }
        }
        if (vTrack == 0xFFFFFFFF) {
            Close();
            return false;
        }
        vFmt = OH_AVSource_GetTrackFormat(source, vTrack);
        if (aTrack != 0xFFFFFFFF) {
            aFmt = OH_AVSource_GetTrackFormat(source, aTrack);
        }
        return true;
    }

    OH_AVDemuxer *EnsureDemuxer()
    {
        if (demuxer == nullptr && source != nullptr) {
            demuxer = OH_AVDemuxer_CreateWithSource(source);
        }
        return demuxer;
    }

    std::string VideoMime()
    {
        if (vFmt == nullptr) {
            return "";
        }
        const char *mime = nullptr;
        OH_AVFormat_GetStringValue(vFmt, OH_MD_KEY_CODEC_MIME, &mime);
        return (mime != nullptr) ? std::string(mime) : std::string("");
    }
};

/** 把一段的所有音视频包按 pts 平移到 outCursor 之后写入 muxer，返回该段实际时长（微秒） */
std::string WriteSegToMuxer(OH_AVMuxer *muxer, OpenSeg &seg, OpenSeg *aseg, int32_t muxV, int32_t muxA,
                            int32_t muxSR, int32_t muxCh,
                            int64_t outCursor, int64_t frameUs, int64_t totalUs,
                            const ProgressFn &onProgress, int64_t &segDurOut)
{
    OpenSeg &asrc = (aseg != nullptr) ? *aseg : seg;
    OH_AVDemuxer *dm = seg.EnsureDemuxer();
    OH_AVDemuxer *adm = asrc.EnsureDemuxer();
    if (dm == nullptr || adm == nullptr) {
        return "解封装器创建失败";
    }
    OH_AVDemuxer_SelectTrackByID(dm, seg.vTrack);
    bool hasA = (asrc.aTrack != 0xFFFFFFFF && muxA >= 0);
    if (hasA && (muxSR > 0 || muxCh > 0) && asrc.aFmt != nullptr) {
        /* 采样率/声道与已建的音频轨不一致时硬写会失败，这一段按静音空缺处理 */
        int32_t sr = 0;
        int32_t ch = 0;
        OH_AVFormat_GetIntValue(asrc.aFmt, OH_MD_KEY_AUD_SAMPLE_RATE, &sr);
        OH_AVFormat_GetIntValue(asrc.aFmt, OH_MD_KEY_AUD_CHANNEL_COUNT, &ch);
        if ((muxSR > 0 && sr > 0 && sr != muxSR) || (muxCh > 0 && ch > 0 && ch != muxCh)) {
            hasA = false;
        }
    }
    if (hasA) {
        OH_AVDemuxer_SelectTrackByID(adm, asrc.aTrack);
    }

    DemuxBuf vb(16 * 1024 * 1024);
    DemuxBuf ab(4 * 1024 * 1024);
    bool vDone = false;
    bool aDone = !hasA;
    bool firstV = true;
    int64_t maxPts = 0;
    int32_t lastP = -1;

    while (!g_cancel && (!vDone || !aDone)) {
        if (!vDone) {
            DemuxBuf::ReadResult rr = vb.ReadSample(dm, seg.vTrack);
            if (rr != DemuxBuf::READ_OK) {
                vDone = true;
            } else {
                OH_AVBuffer *b = vb.Buffer();
                OH_AVCodecBufferAttr attr;
                OH_AVBuffer_GetBufferAttr(b, &attr);
                if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
                    vDone = true;
                } else if (firstV && (attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME) == 0) {
                    // 段首第一个包不是关键帧，丢掉，避免拼接点花屏
                } else {
                    firstV = false;
                    int64_t rel = attr.pts;
                    attr.pts = rel + outCursor;
                    OH_AVBuffer_SetBufferAttr(b, &attr);
                    if (OH_AVMuxer_WriteSampleBuffer(muxer, static_cast<uint32_t>(muxV), b) != AV_ERR_OK) {
                        return "写入视频样本失败";
                    }
                    if (rel > maxPts) {
                        maxPts = rel;
                    }
                    if (onProgress != nullptr && totalUs > 0) {
                        int p = static_cast<int>(((outCursor + rel) * 100) / totalUs);
                        p = p > 99 ? 99 : p;
                        if (p != lastP) {
                            lastP = p;
                            onProgress(p);
                        }
                    }
                }
            }
        }
        if (!aDone) {
            DemuxBuf::ReadResult rr = ab.ReadSample(adm, asrc.aTrack);
            if (rr != DemuxBuf::READ_OK) {
                aDone = true;
            } else {
                OH_AVBuffer *b = ab.Buffer();
                OH_AVCodecBufferAttr attr;
                OH_AVBuffer_GetBufferAttr(b, &attr);
                if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
                    aDone = true;
                } else {
                    attr.pts = attr.pts + outCursor;
                    OH_AVBuffer_SetBufferAttr(b, &attr);
                    if (OH_AVMuxer_WriteSampleBuffer(muxer, static_cast<uint32_t>(muxA), b) != AV_ERR_OK) {
                        return "写入音频样本失败";
                    }
                }
            }
        }
    }
    if (g_cancel) {
        return "cancelled";
    }
    segDurOut = maxPts + frameUs;
    return "";
}

} // namespace

std::string ConcatFiles(const std::string &pathsJoined, const std::string &dstPath,
                        const ProgressFn &onProgress)
{
    // 每行 "videoPath|audioPath"（audioPath 可省略，表示音频就取视频文件自身）
    std::vector<std::string> paths;
    std::vector<std::string> audioPaths;
    {
        std::string cur;
        auto pushLine = [&]() {
            if (cur.empty()) {
                return;
            }
            size_t bar = cur.find('|');
            if (bar == std::string::npos) {
                paths.push_back(cur);
                audioPaths.push_back(cur);
            } else {
                paths.push_back(cur.substr(0, bar));
                std::string a = cur.substr(bar + 1);
                audioPaths.push_back(a.empty() ? cur.substr(0, bar) : a);
            }
            cur.clear();
        };
        for (size_t i = 0; i < pathsJoined.size(); i++) {
            char c = pathsJoined[i];
            if (c == '\n') {
                pushLine();
            } else if (c != '\r') {
                cur.push_back(c);
            }
        }
        pushLine();
    }
    if (paths.size() < 2) {
        return "至少需要两段视频";
    }

    // 第一遍：规格一致性校验 + 总时长
    std::string refMime;
    int32_t refW = 0;
    int32_t refH = 0;
    bool refHasAudio = false;
    int64_t totalUs = 0;
    for (size_t i = 0; i < paths.size(); i++) {
        OpenSeg s;
        if (!s.Open(paths[i])) {
            return "第 " + std::to_string(i + 1) + " 段无法解析或没有视频轨";
        }
        std::string mime = s.VideoMime();
        if (mime.find("vp9") != std::string::npos || mime.find("vp09") != std::string::npos ||
            mime.find("av01") != std::string::npos) {
            return "VP9/AV1 暂不支持拼接，请先转码";
        }
        int32_t w = 0;
        int32_t h = 0;
        if (s.vFmt != nullptr) {
            OH_AVFormat_GetIntValue(s.vFmt, OH_MD_KEY_WIDTH, &w);
            OH_AVFormat_GetIntValue(s.vFmt, OH_MD_KEY_HEIGHT, &h);
        }
        OpenSeg as;
        OpenSeg *asrc = &s;
        if (audioPaths[i] != paths[i]) {
            if (!as.Open(audioPaths[i])) {
                return "第 " + std::to_string(i + 1) + " 段音频源无法解析";
            }
            asrc = &as;
        }
        bool hasAudio = (asrc->aTrack != 0xFFFFFFFF);
        if (i == 0) {
            refMime = mime;
            refW = w;
            refH = h;
            refHasAudio = hasAudio;
        } else if (mime != refMime || w != refW || h != refH) {
            return "第 " + std::to_string(i + 1) + " 段规格不一致（" + std::to_string(w) + "×" +
                   std::to_string(h) + "），需先转码统一";
        }
        int64_t durUs = 0;
        OH_AVFormat *sf = OH_AVSource_GetSourceFormat(s.source);
        if (sf != nullptr) {
            OH_AVFormat_GetLongValue(sf, OH_MD_KEY_DURATION, &durUs);
        }
        totalUs += durUs;
    }
    if (totalUs <= 0) {
        totalUs = 1;
    }

    // 第二遍：用首段格式建 muxer，逐段写包
    OpenSeg first;
    if (!first.Open(paths[0])) {
        return "首段无法解析";
    }
    int64_t dstFd = OpenFdWrite(dstPath);
    if (dstFd < 0) {
        return "无法创建输出文件";
    }
    OH_AVMuxer *muxer = OH_AVMuxer_Create(static_cast<int32_t>(dstFd), AV_OUTPUT_FORMAT_MPEG_4);
    if (muxer == nullptr) {
        close(dstFd);
        return "封装器创建失败";
    }
    int32_t muxV = -1;
    int32_t muxA = -1;
    if (first.vFmt == nullptr || OH_AVMuxer_AddTrack(muxer, &muxV, first.vFmt) != AV_ERR_OK || muxV < 0) {
        OH_AVMuxer_Destroy(muxer);
        close(dstFd);
        return "轨道映射失败（该编码不支持无损拼接，请先转码）";
    }
    OpenSeg firstAudio;
    OpenSeg *firstASrc = &first;
    if (audioPaths[0] != paths[0]) {
        if (!firstAudio.Open(audioPaths[0])) {
            OH_AVMuxer_Destroy(muxer);
            close(dstFd);
            return "首段音频源无法解析";
        }
        firstASrc = &firstAudio;
    }
    /* 音频轨不能只按首段建：首段可能是无声视频、后面几段有声，
       那样整条会变成无声。取第一个「有音轨」的段来建这条轨。 */
    std::deque<OpenSeg> audioProbes;
    OpenSeg *aFmtSrc = nullptr;
    if (firstASrc->aTrack != 0xFFFFFFFF && firstASrc->aFmt != nullptr) {
        aFmtSrc = firstASrc;
    } else {
        for (size_t i = 1; i < paths.size() && aFmtSrc == nullptr; i++) {
            audioProbes.emplace_back();
            OpenSeg &ps = audioProbes.back();
            if (ps.Open(audioPaths[i]) && ps.aTrack != 0xFFFFFFFF && ps.aFmt != nullptr) {
                aFmtSrc = &ps;
            }
        }
    }
    int32_t muxSR = 0;
    int32_t muxCh = 0;
    if (aFmtSrc != nullptr) {
        OH_AVFormat_GetIntValue(aFmtSrc->aFmt, OH_MD_KEY_AUD_SAMPLE_RATE, &muxSR);
        OH_AVFormat_GetIntValue(aFmtSrc->aFmt, OH_MD_KEY_AUD_CHANNEL_COUNT, &muxCh);
        if (OH_AVMuxer_AddTrack(muxer, &muxA, aFmtSrc->aFmt) != AV_ERR_OK) {
            muxA = -1;
        }
    }
    int32_t rotation = 0;
    OH_AVFormat_GetIntValue(first.vFmt, OH_MD_KEY_ROTATION, &rotation);
    if (rotation != 0) {
        OH_AVMuxer_SetRotation(muxer, rotation);
    }
    double fps = 30.0;
    OH_AVFormat_GetDoubleValue(first.vFmt, OH_MD_KEY_FRAME_RATE, &fps);
    if (!(fps > 1.0 && fps < 240.0)) {
        fps = 30.0;
    }
    int64_t frameUs = static_cast<int64_t>(1000000.0 / fps);

    if (OH_AVMuxer_Start(muxer) != AV_ERR_OK) {
        OH_AVMuxer_Destroy(muxer);
        close(dstFd);
        return "封装器启动失败";
    }

    std::string err;
    int64_t outCursor = 0;
    for (size_t i = 0; i < paths.size() && err.empty(); i++) {
        OpenSeg seg;
        OpenSeg *cur = nullptr;
        if (i == 0) {
            cur = &first;
        } else {
            if (!seg.Open(paths[i])) {
                err = "第 " + std::to_string(i + 1) + " 段无法解析";
                break;
            }
            cur = &seg;
        }
        OpenSeg aseg;
        OpenSeg *acur = cur;
        if (i == 0 && firstASrc != &first) {
            acur = firstASrc;
        } else if (i > 0 && audioPaths[i] != paths[i]) {
            if (!aseg.Open(audioPaths[i])) {
                err = "第 " + std::to_string(i + 1) + " 段音频源无法解析";
                break;
            }
            acur = &aseg;
        }
        int64_t segDur = 0;
        err = WriteSegToMuxer(muxer, *cur, acur, muxV, muxA, muxSR, muxCh, outCursor, frameUs, totalUs,
                              onProgress, segDur);
        outCursor += segDur;
        OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, SHIYI_TAG,
                     "concatFiles seg %{public}zu dur %{public}lld cursor %{public}lld",
                     i, static_cast<long long>(segDur), static_cast<long long>(outCursor));
    }

    if (err == "cancelled") {
        OH_AVMuxer_Stop(muxer);
        OH_AVMuxer_Destroy(muxer);
        close(dstFd);
        return "cancelled";
    }
    if (!err.empty()) {
        OH_AVMuxer_Stop(muxer);
        OH_AVMuxer_Destroy(muxer);
        close(dstFd);
        return err;
    }
    if (OH_AVMuxer_Stop(muxer) != AV_ERR_OK) {
        OH_AVMuxer_Destroy(muxer);
        close(dstFd);
        return "封装器收尾失败";
    }
    OH_AVMuxer_Destroy(muxer);
    close(dstFd);
    if (onProgress != nullptr) {
        onProgress(100);
    }
    return "";
}
