#include "media_tool.h"
#include "demux_buf.h"

#include <cmath>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <utility>
#include <vector>

#include <hilog/log.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avsource.h>
#include <multimedia/player_framework/native_avdemuxer.h>

using shiyi::DemuxBuf;

#define WLOG_DOMAIN 0x3200
#define WLOG_TAG "ShiYiMp4"

/* 系统封装器 OH_AVMuxer 只接受 h264/hevc + aac 进 MP4，把 VP9 挡在门外。
 * 这里自己写 MP4 封装：从分片里原样取出压缩样本（不重新编码），
 * 视频按 vp09、音频按 mp4a 写进标准 MP4，画质无损、耗时接近纯 IO。 */

namespace {

/* 每 256 个样本切一个 chunk：stco 表体积可控，播放器 seek 粒度也够细 */
const uint32_t kMp4SamplesPerChunk = 256;

static void Put8(std::string &b, uint32_t v)
{
    b.push_back(static_cast<char>(v & 0xFF));
}

static void Put16(std::string &b, uint32_t v)
{
    Put8(b, v >> 8);
    Put8(b, v);
}

static void Put24(std::string &b, uint32_t v)
{
    Put8(b, v >> 16);
    Put8(b, v >> 8);
    Put8(b, v);
}

static void Put32(std::string &b, uint32_t v)
{
    Put8(b, v >> 24);
    Put8(b, v >> 16);
    Put8(b, v >> 8);
    Put8(b, v);
}

static void Put64(std::string &b, uint64_t v)
{
    Put32(b, static_cast<uint32_t>(v >> 32));
    Put32(b, static_cast<uint32_t>(v));
}

static std::string Box(const char *type, const std::string &body)
{
    std::string out;
    Put32(out, static_cast<uint32_t>(body.size() + 8));
    out.append(type, 4);
    out += body;
    return out;
}

static std::string FullBox(const char *type, uint8_t ver, uint32_t flags, const std::string &body)
{
    std::string head;
    Put8(head, ver);
    Put24(head, flags);
    return Box(type, head + body);
}

struct Track {
    bool ok = false;
    uint32_t srcTrack = 0;
    std::string mime;
    uint32_t timescale = 10000;
    int32_t width = 0;
    int32_t height = 0;
    int32_t rotation = 0;
    int32_t sampleRate = 0;
    int32_t channels = 2;
    std::vector<uint32_t> sizes;
    std::vector<int64_t> pts;
    std::vector<uint8_t> keys;
    std::vector<int64_t> deltas;
    std::vector<uint64_t> chunkOffsets; // 每个 chunk 的起始文件偏移（每 256 样本一块）
    int64_t totalDur = 0;
};

static int32_t FdWriteAll(int32_t fd, const void *data, int32_t len)
{
    const uint8_t *p = static_cast<const uint8_t *>(data);
    int32_t left = len;
    while (left > 0) {
        ssize_t w = write(fd, p, static_cast<size_t>(left));
        if (w <= 0) {
            return -1;
        }
        p += w;
        left -= static_cast<int32_t>(w);
    }
    return 0;
}

static bool ReadTrackSamples(OH_AVDemuxer *demuxer, Track &t, int32_t fd, uint64_t &pos,
                             const ProgressFn &onProgress, int64_t &done, int64_t totalHint)
{
    // 可增长缓冲：大关键帧容量不足自动翻倍重试，读取失败按流结束处理
    DemuxBuf buf(16 * 1024 * 1024);
    OH_AVDemuxer_SelectTrackByID(demuxer, t.srcTrack);
    while (!IsCancelRequested()) {
        DemuxBuf::ReadResult rr = buf.ReadSample(demuxer, t.srcTrack);
        if (rr == DemuxBuf::READ_FATAL) {
            return false;
        }
        if (rr == DemuxBuf::READ_END) {
            break;
        }
        OH_AVBuffer *avbuf = buf.Buffer();
        OH_AVCodecBufferAttr attr;
        memset(&attr, 0, sizeof(attr));
        if (OH_AVBuffer_GetBufferAttr(avbuf, &attr) != AV_ERR_OK) {
            break;
        }
        if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
            break;
        }
        if (attr.size <= 0) {
            continue;
        }
        uint8_t *data = OH_AVBuffer_GetAddr(avbuf);
        if (data == nullptr) {
            break;
        }
        if (t.sizes.size() % kMp4SamplesPerChunk == 0) {
            t.chunkOffsets.push_back(pos); // 新 chunk 起点
        }
        if (FdWriteAll(fd, data + attr.offset, attr.size) != 0) {
            OH_LOG_Print(LOG_APP, LOG_ERROR, WLOG_DOMAIN, WLOG_TAG, "sample write failed");
            return false;
        }
        pos += static_cast<uint64_t>(attr.size);
        t.sizes.push_back(static_cast<uint32_t>(attr.size));
        t.pts.push_back(attr.pts);
        t.keys.push_back(static_cast<uint8_t>((attr.flags & 0x1) != 0 ? 1 : 0));
        done++;
        if (onProgress && totalHint > 0) {
            int p = static_cast<int>((done * 90) / totalHint);
            onProgress(p > 90 ? 90 : p);
        }
    }
    return !t.sizes.empty();
}

static void BuildDeltas(Track &t, double scalePerUs)
{
    size_t n = t.pts.size();
    t.deltas.clear();
    int64_t prev = 0;
    for (size_t i = 0; i < n; i++) {
        int64_t d = 0;
        if (i + 1 < n) {
            d = static_cast<int64_t>(std::llround(static_cast<double>(t.pts[i + 1] - t.pts[i]) * scalePerUs));
        } else {
            d = prev;
        }
        if (d <= 0) {
            d = prev > 0 ? prev : 1;
        }
        prev = d;
        t.deltas.push_back(d);
        t.totalDur += d;
    }
}

static void PutDesc(std::string &b, uint8_t tag, const std::string &body)
{
    Put8(b, tag);
    if (body.size() < 0x80) {
        Put8(b, static_cast<uint32_t>(body.size()));
    } else {
        Put8(b, 0x80);
        Put8(b, 0x80);
        Put8(b, 0x80);
        Put8(b, static_cast<uint32_t>(body.size()));
    }
    b += body;
}

static int AacRateIndex(int rate)
{
    static const int kRate[12] = {96000, 88200, 48000, 44100, 32000, 24000,
                                 22050, 16000, 12000, 11025, 8000, 7350};
    for (int i = 0; i < 12; i++) {
        if (kRate[i] == rate) {
            return i;
        }
    }
    return 4;
}

static std::string StsdVideo(const Track &t)
{
    std::string body;
    Put8(body, 0);          // version
    Put24(body, 0);         // flags
    Put32(body, 1);         // entry_count

    // vp09 VisualSampleEntry
    std::string se;
    for (int i = 0; i < 6; i++) {
        Put8(se, 0);        // reserved
    }
    Put16(se, 1);           // data_reference_index
    Put16(se, 0);           // pre_defined
    Put16(se, 0);           // reserved
    Put32(se, 0);           // pre_defined[0..1]
    Put32(se, 0);           // pre_defined[2..3]
    Put32(se, 0);           // pre_defined[4..5]
    Put16(se, static_cast<uint32_t>(t.width));
    Put16(se, static_cast<uint32_t>(t.height));
    Put32(se, 0x00480000);  // 72 dpi
    Put32(se, 0x00480000);
    Put32(se, 0);
    Put16(se, 1);           // frame_count
    std::string cname(31, '\0'); // compressorname（Pascal 风格，首字节为长度）
    se.push_back(static_cast<char>(0));
    se += cname;
    Put16(se, 0x0018);      // depth
    Put16(se, 0xFFFF);      // pre_defined = -1

    // vpcC：profile / level / bitDepth / chroma / 全范围 + 色彩参数
    int level = 40;
    if (t.height >= 2160) {
        level = 51;
    } else if (t.height >= 1440) {
        level = 50;
    } else if (t.height >= 1080) {
        level = 40;
    } else if (t.height >= 720) {
        level = 31;
    }
    std::string vpc;
    Put8(vpc, 1);
    Put24(vpc, 0);
    Put8(vpc, 0);           // profile 0
    Put8(vpc, static_cast<uint32_t>(level)); // vpcC 的 level 直接用 40/50/51 这种编码
    Put8(vpc, 0x82);        // bitDepth=8, chromaSubsampling=2
    Put8(vpc, 0x01);        // fullRange=0, colourPrimaries=1 (BT.709)
    Put8(vpc, 1);           // transferCharacteristics
    Put8(vpc, 1);           // matrixCoefficients
    Put16(vpc, 0);          // codecInitializationDataSize
    se += Box("vpcC", vpc);

    std::string btrt;
    Put32(btrt, 0);
    Put32(btrt, 0);
    Put32(btrt, 0);
    se += Box("btrt", btrt);

    std::string pasp;
    Put32(pasp, 1);
    Put32(pasp, 1);
    se += Box("pasp", pasp);

    body += Box("vp09", se);
    return FullBox("stsd", 0, 0, body);
}

static std::string StsdAudio(const Track &t, const std::string &esds)
{
    std::string body;
    Put8(body, 0);
    Put24(body, 0);
    Put32(body, 1);

    std::string se;
    for (int i = 0; i < 6; i++) {
        Put8(se, 0);
    }
    Put16(se, 1);
    Put16(se, 0);                       // version
    Put16(se, 0);                       // revision
    Put32(se, 0);                       // vendor
    Put16(se, static_cast<uint32_t>(t.channels <= 0 ? 2 : t.channels));
    Put16(se, 16);                      // sample size
    Put16(se, 0);
    Put16(se, 0);
    Put32(se, static_cast<uint32_t>((t.sampleRate <= 0 ? 44100 : t.sampleRate) << 16));
    se += esds;

    body += Box("mp4a", se);
    return FullBox("stsd", 0, 0, body);
}

static std::string BuildEsds(const Track &t)
{
    std::string asc;
    int idx = AacRateIndex(t.sampleRate);
    int ch = t.channels <= 0 ? 2 : t.channels;
    uint32_t bits = (2u << 11) | (static_cast<uint32_t>(idx) << 7) | (static_cast<uint32_t>(ch) << 3);
    Put16(asc, bits);

    std::string dsi;
    PutDesc(dsi, 0x05, asc);

    std::string dcd;
    Put8(dcd, 0x40);                    // MPEG-4 audio
    Put8(dcd, 0x15);                    // audio stream
    Put24(dcd, 0);                      // buffer size
    Put32(dcd, 0);                      // max bitrate
    Put32(dcd, 0);                      // avg bitrate
    dcd += dsi;

    std::string es;
    Put16(es, 0);                       // ES_ID
    Put8(es, 0);                        // flags
    PutDesc(es, 0x04, dcd);
    std::string sl;
    Put8(sl, 0x02);
    PutDesc(es, 0x06, sl);

    std::string body;
    Put8(body, 0);
    Put24(body, 0);
    PutDesc(body, 0x03, es);
    return FullBox("esds", 0, 0, body);
}

/* 从系统封装出来的 m4a 里把 esds 原样抠出来（保证 AAC 配置完全正确） */
static bool FindEsdsBox(const std::string &path, std::string &out)
{
    int64_t size = 0;
    int32_t fd = open(path.c_str(), O_RDONLY);
    if (fd < 0) {
        return false;
    }
    struct stat st;
    if (fstat(fd, &st) != 0) {
        close(fd);
        return false;
    }
    size = static_cast<int64_t>(st.st_size);
    if (size <= 0 || size > 64 * 1024 * 1024) {
        close(fd);
        return false;
    }
    std::vector<uint8_t> data(static_cast<size_t>(size));
    int64_t got = 0;
    while (got < size) {
        ssize_t r = read(fd, data.data() + got, static_cast<size_t>(size - got));
        if (r <= 0) {
            break;
        }
        got += r;
    }
    close(fd);
    for (size_t i = 4; i + 4 <= data.size(); i++) {
        if (data[i] == 'e' && data[i + 1] == 's' && data[i + 2] == 'd' && data[i + 3] == 's') {
            uint32_t sz = (static_cast<uint32_t>(data[i - 4]) << 24) |
                          (static_cast<uint32_t>(data[i - 3]) << 16) |
                          (static_cast<uint32_t>(data[i - 2]) << 8) |
                          static_cast<uint32_t>(data[i - 1]);
            if (sz >= 12 && i - 4 + sz <= data.size()) {
                out.assign(reinterpret_cast<const char *>(data.data() + i - 4), sz);
                return true;
            }
        }
    }
    return false;
}

static std::string MakeStts(const Track &t)
{
    std::string body;
    Put8(body, 0);
    Put24(body, 0);
    // 合并相同 delta
    std::vector<std::pair<uint32_t, int64_t>> runs;
    for (size_t i = 0; i < t.deltas.size(); i++) {
        if (!runs.empty() && runs.back().second == t.deltas[i]) {
            runs.back().first++;
        } else {
            runs.push_back(std::make_pair(1u, t.deltas[i]));
        }
    }
    Put32(body, static_cast<uint32_t>(runs.size()));
    for (const auto &r : runs) {
        Put32(body, r.first);
        Put32(body, static_cast<uint32_t>(r.second));
    }
    return FullBox("stts", 0, 0, body);
}

static std::string MakeStbl(const Track &t, const std::string &stsd, bool video)
{
    std::string stts = MakeStts(t);

    // stsc：均匀分 chunk（每 kMp4SamplesPerChunk 个样本一块，末块可少），单条规则即可描述
    std::string stscBody;
    Put8(stscBody, 0);
    Put24(stscBody, 0);
    Put32(stscBody, 1);                                   // entry_count
    Put32(stscBody, 1);                                   // first_chunk
    Put32(stscBody, kMp4SamplesPerChunk);                 // samples_per_chunk
    Put32(stscBody, 1);                                   // sample_description_index
    std::string stsc = FullBox("stsc", 0, 0, stscBody);

    std::string stszBody;
    Put8(stszBody, 0);
    Put24(stszBody, 0);
    Put32(stszBody, 0);
    Put32(stszBody, static_cast<uint32_t>(t.sizes.size()));
    for (uint32_t s : t.sizes) {
        Put32(stszBody, s);
    }
    std::string stsz = FullBox("stsz", 0, 0, stszBody);

    bool needCo64 = false;
    for (uint64_t off : t.chunkOffsets) {
        if (off > 0xFFFFFFFFull) {
            needCo64 = true;
            break;
        }
    }
    std::string coBody;
    Put8(coBody, 0);
    Put24(coBody, 0);
    Put32(coBody, static_cast<uint32_t>(t.chunkOffsets.size()));
    if (needCo64) {
        for (uint64_t off : t.chunkOffsets) {
            Put64(coBody, off);
        }
    } else {
        for (uint64_t off : t.chunkOffsets) {
            Put32(coBody, static_cast<uint32_t>(off));
        }
    }
    std::string stco = FullBox(needCo64 ? "co64" : "stco", 0, 0, coBody);

    std::string stss;
    if (video) {
        std::string b;
        Put8(b, 0);
        Put24(b, 0);
        std::vector<uint32_t> idx;
        for (size_t i = 0; i < t.keys.size(); i++) {
            if (t.keys[i]) {
                idx.push_back(static_cast<uint32_t>(i + 1));
            }
        }
        Put32(b, static_cast<uint32_t>(idx.size()));
        for (uint32_t i : idx) {
            Put32(b, i);
        }
        stss = FullBox("stss", 0, 0, b);
    }

    return Box("stbl", stsd + stts + stsc + stsz + stco + stss);
}

static std::string MakeTrak(const Track &t, uint32_t trackId, uint32_t timeScaleMvhd, bool video,
                            const std::string &stsd)
{
    int64_t durMvhd = 0;
    if (t.timescale > 0) {
        durMvhd = static_cast<int64_t>(static_cast<double>(t.totalDur) * timeScaleMvhd / t.timescale);
    }

    // ---- tkhd ----
    std::string tk;
    Put8(tk, 0);
    Put24(tk, 3);                       // enabled + in movie
    Put32(tk, 0);                       // creation
    Put32(tk, 0);                       // modification
    Put32(tk, trackId);
    Put32(tk, 0);                       // reserved
    Put32(tk, static_cast<uint32_t>(durMvhd));
    Put32(tk, 0);                       // reserved[0]
    Put32(tk, 0);                       // reserved[1]
    Put16(tk, 0);                       // layer
    Put16(tk, 0);                       // alternate group
    Put16(tk, video ? 0 : 0x0100);      // volume
    Put16(tk, 0);                       // reserved
    // matrix
    int32_t w = t.width;
    int32_t h = t.height;
    int32_t rot = ((t.rotation % 360) + 360) % 360;
    if (rot == 90 || rot == 270) {
        int32_t tmp = w;
        w = h;
        h = tmp;
        if (rot == 90) {
            Put32(tk, 0); Put32(tk, 0x00010000); Put32(tk, 0);
            Put32(tk, 0xFFFF0000u); Put32(tk, 0); Put32(tk, 0);
        } else {
            Put32(tk, 0); Put32(tk, 0xFFFF0000u); Put32(tk, 0);
            Put32(tk, 0x00010000); Put32(tk, 0); Put32(tk, 0);
        }
    } else if (rot == 180) {
        Put32(tk, 0xFFFF0000u); Put32(tk, 0); Put32(tk, 0);
        Put32(tk, 0); Put32(tk, 0xFFFF0000u); Put32(tk, 0);
    } else {
        Put32(tk, 0x00010000); Put32(tk, 0); Put32(tk, 0);
        Put32(tk, 0); Put32(tk, 0x00010000); Put32(tk, 0);
    }
    Put32(tk, 0); Put32(tk, 0); Put32(tk, 0x40000000);
    Put32(tk, static_cast<uint32_t>(video ? (w > 0 ? w : 0) * 65536 : 0));
    Put32(tk, static_cast<uint32_t>(video ? (h > 0 ? h : 0) * 65536 : 0));
    std::string tkhd = FullBox("tkhd", 0, 3, tk);

    // ---- mdhd ----
    std::string md;
    Put8(md, 0);
    Put24(md, 0);
    Put32(md, 0);
    Put32(md, 0);
    Put32(md, t.timescale);
    Put32(md, static_cast<uint32_t>(t.totalDur));
    Put16(md, 0x55C4);                  // und
    Put16(md, 0);
    std::string mdhd = FullBox("mdhd", 0, 0, md);

    // ---- hdlr ----
    std::string hd;
    Put8(hd, 0);
    Put24(hd, 0);
    Put32(hd, 0);
    hd.append(video ? "vide" : "soun", 4);
    Put32(hd, 0);
    Put32(hd, 0);
    Put32(hd, 0);
    const char *name = video ? "VideoHandler" : "SoundHandler";
    hd.append(name, strlen(name));
    Put8(hd, 0);
    std::string hdlr = FullBox("hdlr", 0, 0, hd);

    // ---- minf ----
    std::string vmhd;
    if (video) {
        std::string b;
        Put8(b, 0);
        Put24(b, 1);
        Put16(b, 0);
        Put16(b, 0); Put16(b, 0); Put16(b, 0);
        vmhd = FullBox("vmhd", 0, 1, b);
    } else {
        std::string b;
        Put8(b, 0);
        Put24(b, 0);
        Put16(b, 0);
        Put16(b, 0);
        vmhd = FullBox("smhd", 0, 0, b);
    }

    std::string drefBody;
    Put8(drefBody, 0);
    Put24(drefBody, 0);
    Put32(drefBody, 1);
    drefBody += FullBox("url ", 0, 1, "");
    std::string dref = FullBox("dref", 0, 0, drefBody);
    std::string dinf = Box("dinf", dref);

    std::string minf = Box("minf", vmhd + dinf + MakeStbl(t, stsd, video));
    std::string mdia = Box("mdia", mdhd + hdlr + minf);
    return Box("trak", tkhd + mdia);
}

static std::string MakeMvhd(uint32_t timescale, int64_t duration, uint32_t nextTrack)
{
    std::string b;
    Put8(b, 0);
    Put24(b, 0);
    Put32(b, 0);
    Put32(b, 0);
    Put32(b, timescale);
    Put32(b, static_cast<uint32_t>(duration));
    Put32(b, 0x00010000);               // rate
    Put16(b, 0x0100);                   // volume
    Put16(b, 0);
    Put32(b, 0);
    Put32(b, 0);
    Put32(b, 0x00010000); Put32(b, 0); Put32(b, 0);
    Put32(b, 0); Put32(b, 0x00010000); Put32(b, 0);
    Put32(b, 0); Put32(b, 0); Put32(b, 0x40000000);
    for (int i = 0; i < 6; i++) {
        Put32(b, 0);
    }
    Put32(b, nextTrack);
    return FullBox("mvhd", 0, 0, b);
}

} // namespace

std::string PackVp9Mp4(const std::string &videoPath, const std::string &audioPath,
                       const std::string &dstPath, const ProgressFn &onProgress)
{
    Track vt;
    Track at;

    /* ---- 1. 打开视频分片，拿视频轨 ---- */
    int64_t vSize = 0;
    int32_t vFd = open(videoPath.c_str(), O_RDONLY);
    if (vFd < 0) {
        return "无法打开视频分片";
    }
    struct stat st;
    if (fstat(vFd, &st) != 0) {
        close(vFd);
        return "无法读取视频分片";
    }
    vSize = static_cast<int64_t>(st.st_size);
    OH_AVSource *vSource = OH_AVSource_CreateWithFD(vFd, 0, vSize);
    if (vSource == nullptr) {
        close(vFd);
        return "视频分片解析失败";
    }
    int32_t trackCount = 0;
    OH_AVFormat *sf = OH_AVSource_GetSourceFormat(vSource);
    if (sf != nullptr) {
        OH_AVFormat_GetIntValue(sf, OH_MD_KEY_TRACK_COUNT, &trackCount);
    }
    for (int32_t i = 0; i < trackCount; i++) {
        OH_AVFormat *tf = OH_AVSource_GetTrackFormat(vSource, static_cast<uint32_t>(i));
        if (tf == nullptr) {
            continue;
        }
        int32_t tt = -1;
        OH_AVFormat_GetIntValue(tf, OH_MD_KEY_TRACK_TYPE, &tt);
        if (tt == MEDIA_TYPE_VID && !vt.ok) {
            vt.ok = true;
            vt.srcTrack = static_cast<uint32_t>(i);
            OH_AVFormat_GetIntValue(tf, OH_MD_KEY_WIDTH, &vt.width);
            OH_AVFormat_GetIntValue(tf, OH_MD_KEY_HEIGHT, &vt.height);
            OH_AVFormat_GetIntValue(tf, OH_MD_KEY_ROTATION, &vt.rotation);
            const char *mime = nullptr;
            OH_AVFormat_GetStringValue(tf, OH_MD_KEY_CODEC_MIME, &mime);
            vt.mime = mime != nullptr ? mime : "";
        }
    }
    if (!vt.ok) {
        OH_AVSource_Destroy(vSource);
        close(vFd);
        return "视频分片里没有视频轨";
    }
    vt.timescale = 10000;
    OH_AVDemuxer *vDem = OH_AVDemuxer_CreateWithSource(vSource);
    if (vDem == nullptr) {
        OH_AVSource_Destroy(vSource);
        close(vFd);
        return "视频解封装器创建失败";
    }

    /* ---- 2. 先把音频用系统封装器写成 m4a，保证 AAC 配置正确 ---- */
    std::string tmpM4a = dstPath + ".a.m4a";
    std::string aErr = RemuxMedia(audioPath, tmpM4a, 0, 0, AV_OUTPUT_FORMAT_M4A, 2, nullptr);
    if (!aErr.empty()) {
        OH_AVDemuxer_Destroy(vDem);
        OH_AVSource_Destroy(vSource);
        close(vFd);
        unlink(tmpM4a.c_str());
        return "音频封装失败: " + aErr;
    }
    int64_t aSize = 0;
    int32_t aFdM4a = open(tmpM4a.c_str(), O_RDONLY);
    if (aFdM4a < 0) {
        OH_AVDemuxer_Destroy(vDem);
        OH_AVSource_Destroy(vSource);
        close(vFd);
        unlink(tmpM4a.c_str());
        return "音频中间文件打不开";
    }
    struct stat ast;
    if (fstat(aFdM4a, &ast) != 0) {
        close(aFdM4a);
        OH_AVDemuxer_Destroy(vDem);
        OH_AVSource_Destroy(vSource);
        close(vFd);
        unlink(tmpM4a.c_str());
        return "音频中间文件读取失败";
    }
    aSize = static_cast<int64_t>(ast.st_size);
    OH_AVSource *aSource = OH_AVSource_CreateWithFD(aFdM4a, 0, aSize);
    if (aSource == nullptr) {
        close(aFdM4a);
        OH_AVDemuxer_Destroy(vDem);
        OH_AVSource_Destroy(vSource);
        close(vFd);
        unlink(tmpM4a.c_str());
        return "音频中间文件解析失败";
    }
    int32_t aTrackCount = 0;
    OH_AVFormat *asf = OH_AVSource_GetSourceFormat(aSource);
    if (asf != nullptr) {
        OH_AVFormat_GetIntValue(asf, OH_MD_KEY_TRACK_COUNT, &aTrackCount);
    }
    for (int32_t i = 0; i < aTrackCount; i++) {
        OH_AVFormat *tf = OH_AVSource_GetTrackFormat(aSource, static_cast<uint32_t>(i));
        if (tf == nullptr) {
            continue;
        }
        int32_t tt = -1;
        OH_AVFormat_GetIntValue(tf, OH_MD_KEY_TRACK_TYPE, &tt);
        if (tt == MEDIA_TYPE_AUD && !at.ok) {
            at.ok = true;
            at.srcTrack = static_cast<uint32_t>(i);
            OH_AVFormat_GetIntValue(tf, OH_MD_KEY_AUD_SAMPLE_RATE, &at.sampleRate);
            OH_AVFormat_GetIntValue(tf, OH_MD_KEY_AUD_CHANNEL_COUNT, &at.channels);
        }
    }
    if (!at.ok) {
        OH_AVSource_Destroy(aSource);
        close(aFdM4a);
        OH_AVDemuxer_Destroy(vDem);
        OH_AVSource_Destroy(vSource);
        close(vFd);
        unlink(tmpM4a.c_str());
        return "音频分片里没有音频轨";
    }
    if (at.sampleRate <= 0) {
        at.sampleRate = 44100;
    }
    at.timescale = static_cast<uint32_t>(at.sampleRate);
    std::string esds;
    bool hasEsds = FindEsdsBox(tmpM4a, esds);

    OH_AVDemuxer *aDem = OH_AVDemuxer_CreateWithSource(aSource);
    if (aDem == nullptr) {
        OH_AVSource_Destroy(aSource);
        close(aFdM4a);
        OH_AVDemuxer_Destroy(vDem);
        OH_AVSource_Destroy(vSource);
        close(vFd);
        unlink(tmpM4a.c_str());
        return "音频解封装器创建失败";
    }

    /* ---- 3. 建目标文件：ftyp + mdat（64 位大小，先占位） ---- */
    int32_t outFd = open(dstPath.c_str(), O_RDWR | O_CREAT | O_TRUNC, 0666);
    if (outFd < 0) {
        OH_AVDemuxer_Destroy(aDem);
        OH_AVSource_Destroy(aSource);
        close(aFdM4a);
        OH_AVDemuxer_Destroy(vDem);
        OH_AVSource_Destroy(vSource);
        close(vFd);
        unlink(tmpM4a.c_str());
        return "无法创建输出文件";
    }

    std::string ftyp;
    Put32(ftyp, 32);
    ftyp.append("ftyp", 4);
    ftyp.append("isom", 4);
    Put32(ftyp, 512);
    ftyp.append("isom", 4);
    ftyp.append("iso2", 4);
    ftyp.append("mp41", 4);
    ftyp.append("vp09", 4);
    if (FdWriteAll(outFd, ftyp.data(), static_cast<int32_t>(ftyp.size())) != 0) {
        close(outFd);
        unlink(dstPath.c_str());
        OH_AVDemuxer_Destroy(aDem);
        OH_AVSource_Destroy(aSource);
        close(aFdM4a);
        OH_AVDemuxer_Destroy(vDem);
        OH_AVSource_Destroy(vSource);
        close(vFd);
        unlink(tmpM4a.c_str());
        return "写入失败";
    }
    uint64_t pos = ftyp.size() + 16;
    uint64_t mdatStart = ftyp.size();
    std::string mdatHead;
    Put32(mdatHead, 1);                 // 1 表示后面跟 64 位 largesize
    mdatHead.append("mdat", 4);
    Put64(mdatHead, 0);                 // 占位
    if (FdWriteAll(outFd, mdatHead.data(), 16) != 0) {
        close(outFd);
        unlink(dstPath.c_str());
        return "写入失败";
    }

    /* ---- 4. 取样本：先视频后音频，各成一块连续 chunk ---- */
    int64_t totalHint = 0;
    OH_AVFormat *vsf = OH_AVSource_GetSourceFormat(vSource);
    int64_t vDurUs = 0;
    if (vsf != nullptr) {
        OH_AVFormat_GetLongValue(vsf, OH_MD_KEY_DURATION, &vDurUs);
    }
    double vFps = 30.0;
    OH_AVFormat *vtf = OH_AVSource_GetTrackFormat(vSource, vt.srcTrack);
    if (vtf != nullptr) {
        OH_AVFormat_GetDoubleValue(vtf, OH_MD_KEY_FRAME_RATE, &vFps);
    }
    if (vFps < 1) {
        vFps = 30.0;
    }
    totalHint = static_cast<int64_t>(vDurUs > 0 ? (static_cast<double>(vDurUs) / 1000000.0) * vFps : 1000);
    int64_t done = 0;
    if (!ReadTrackSamples(vDem, vt, outFd, pos, onProgress, done, totalHint)) {
        OH_AVDemuxer_Destroy(aDem);
        OH_AVSource_Destroy(aSource);
        close(aFdM4a);
        OH_AVDemuxer_Destroy(vDem);
        OH_AVSource_Destroy(vSource);
        close(vFd);
        close(outFd);
        unlink(dstPath.c_str());
        unlink(tmpM4a.c_str());
        return "读取视频样本失败";
    }
    if (!ReadTrackSamples(aDem, at, outFd, pos, nullptr, done, 0)) {
        OH_AVDemuxer_Destroy(aDem);
        OH_AVSource_Destroy(aSource);
        close(aFdM4a);
        OH_AVDemuxer_Destroy(vDem);
        OH_AVSource_Destroy(vSource);
        close(vFd);
        close(outFd);
        unlink(dstPath.c_str());
        unlink(tmpM4a.c_str());
        return "读取音频样本失败";
    }

    /* ---- 5. 时间轴 ---- */
    BuildDeltas(vt, 10000.0 / 1000000.0);
    BuildDeltas(at, static_cast<double>(at.sampleRate) / 1000000.0);
    pos = lseek(outFd, 0, SEEK_END);

    /* ---- 6. moov ---- */
    if (!hasEsds) {
        esds = BuildEsds(at);
        OH_LOG_Print(LOG_APP, LOG_WARN, WLOG_DOMAIN, WLOG_TAG, "esds not found, built by self");
    }
    std::string vStsd = StsdVideo(vt);
    std::string aStsd = StsdAudio(at, esds);

    int64_t durVs = static_cast<int64_t>(static_cast<double>(vt.totalDur) * 1000 / vt.timescale);
    int64_t durAs = static_cast<int64_t>(static_cast<double>(at.totalDur) * 1000 / at.timescale);
    int64_t durMvhd = durVs > durAs ? durVs : durAs;
    std::string mvhd = MakeMvhd(1000, durMvhd, 3);
    std::string trak1 = MakeTrak(vt, 1, 1000, true, vStsd);
    std::string trak2 = MakeTrak(at, 2, 1000, false, aStsd);
    std::string moov = Box("moov", mvhd + trak1 + trak2);

    int32_t rc = FdWriteAll(outFd, moov.data(), static_cast<int32_t>(moov.size()));
    if (rc != 0) {
        close(outFd);
        OH_AVDemuxer_Destroy(aDem);
        OH_AVSource_Destroy(aSource);
        close(aFdM4a);
        OH_AVDemuxer_Destroy(vDem);
        OH_AVSource_Destroy(vSource);
        close(vFd);
        unlink(tmpM4a.c_str());
        return "写入索引失败";
    }

    /* ---- 7. 回填 mdat 实际大小 ---- */
    uint64_t payload = pos - (mdatStart + 16);
    uint64_t mdatTotal = payload + 16;
    std::string patch;
    Put64(patch, mdatTotal);
    if (pwrite(outFd, patch.data(), 8, static_cast<off_t>(mdatStart + 8)) != 8) {
        OH_LOG_Print(LOG_APP, LOG_WARN, WLOG_DOMAIN, WLOG_TAG, "mdat size patch failed");
    }
    fsync(outFd);
    close(outFd);

    OH_AVDemuxer_Destroy(aDem);
    OH_AVSource_Destroy(aSource);
    close(aFdM4a);
    OH_AVDemuxer_Destroy(vDem);
    OH_AVSource_Destroy(vSource);
    close(vFd);
    unlink(tmpM4a.c_str());

    if (onProgress) {
        onProgress(100);
    }
    if (IsCancelRequested()) {
        unlink(dstPath.c_str());
        return "cancelled";
    }
    OH_LOG_Print(LOG_APP, LOG_INFO, WLOG_DOMAIN, WLOG_TAG,
                 "vp9 mp4 done: v=%{public}d a=%{public}d size=%{public}lld mime=%{public}s",
                 static_cast<int>(vt.sizes.size()), static_cast<int>(at.sizes.size()),
                 static_cast<long long>(mdatTotal), vt.mime.c_str());
    return "";
}
