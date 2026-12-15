#include "avc_mp4.h"

#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

#include <cmath>
#include <cstring>
#include <cstdio>

namespace {

void Put8(std::string &b, uint32_t v)
{
    b.push_back(static_cast<char>(v & 0xFF));
}

void Put16(std::string &b, uint32_t v)
{
    Put8(b, (v >> 8) & 0xFF);
    Put8(b, v & 0xFF);
}

void Put24(std::string &b, uint32_t v)
{
    Put8(b, (v >> 16) & 0xFF);
    Put8(b, (v >> 8) & 0xFF);
    Put8(b, v & 0xFF);
}

void Put32(std::string &b, uint32_t v)
{
    Put8(b, (v >> 24) & 0xFF);
    Put8(b, (v >> 16) & 0xFF);
    Put8(b, (v >> 8) & 0xFF);
    Put8(b, v & 0xFF);
}

void Put64(std::string &b, uint64_t v)
{
    Put32(b, static_cast<uint32_t>(v >> 32));
    Put32(b, static_cast<uint32_t>(v));
}

std::string Box(const char *type, const std::string &body)
{
    std::string out;
    Put32(out, static_cast<uint32_t>(body.size() + 8));
    out.append(type, 4);
    out += body;
    return out;
}

std::string FullBox(const char *type, uint8_t ver, uint32_t flags, const std::string &body)
{
    std::string h;
    Put8(h, ver);
    Put24(h, flags);
    return Box(type, h + body);
}

void PutMatrix(std::string &b)
{
    Put32(b, 0x00010000);
    Put32(b, 0);
    Put32(b, 0);
    Put32(b, 0);
    Put32(b, 0x00010000);
    Put32(b, 0);
    Put32(b, 0);
    Put32(b, 0);
    Put32(b, 0x40000000);
}

int WriteAll(int fd, const std::string &data)
{
    const char *p = data.data();
    size_t left = data.size();
    while (left > 0) {
        ssize_t w = write(fd, p, left);
        if (w <= 0) {
            return -1;
        }
        p += w;
        left -= static_cast<size_t>(w);
    }
    return 0;
}

/* 每 256 个样本一个 chunk，兼顾 stco 体积与播放器 seek 粒度 */
const uint32_t kSamplesPerChunk = 256;

struct SttsRun {
    uint32_t count;
    uint32_t delta;
};

}  // namespace

void SplitNal(const std::vector<uint8_t> &in, std::vector<uint8_t> &sps, std::vector<uint8_t> &pps)
{
    std::vector<size_t> starts;
    size_t i = 0;
    while (i + 2 < in.size()) {
        if (in[i] == 0 && in[i + 1] == 0 && in[i + 2] == 1) {
            starts.push_back(i + 3);
            i += 3;
        } else if (i + 3 < in.size() && in[i] == 0 && in[i + 1] == 0 && in[i + 2] == 0 && in[i + 3] == 1) {
            starts.push_back(i + 4);
            i += 4;
        } else {
            i++;
        }
    }
    for (size_t k = 0; k < starts.size(); k++) {
        size_t b = starts[k];
        size_t e = (k + 1 < starts.size()) ? starts[k + 1] : in.size();
        if (k + 1 < starts.size()) {
            e = starts[k + 1] - ((starts[k + 1] >= 4 && in[starts[k + 1] - 4] == 0 &&
                in[starts[k + 1] - 3] == 0 && in[starts[k + 1] - 2] == 0) ? 4 : 3);
        }
        if (e <= b) {
            continue;
        }
        uint8_t type = in[b] & 0x1F;
        if (type == 7 && sps.empty()) {
            sps.assign(in.begin() + b, in.begin() + e);
        } else if (type == 8 && pps.empty()) {
            pps.assign(in.begin() + b, in.begin() + e);
        }
    }
}

int32_t AnnexBToAvcc(uint8_t *buf, int32_t size)
{
    std::vector<uint8_t> tmp(buf, buf + size);
    int32_t outLen = 0;
    int32_t i = 0;
    std::vector<int32_t> starts;
    while (i + 3 < size) {
        if (tmp[i] == 0 && tmp[i + 1] == 0 && tmp[i + 2] == 1) {
            starts.push_back(i + 3);
            i += 3;
        } else if (i + 4 < size && tmp[i] == 0 && tmp[i + 1] == 0 && tmp[i + 2] == 0 && tmp[i + 3] == 1) {
            starts.push_back(i + 4);
            i += 4;
        } else {
            i++;
        }
    }
    if (starts.empty()) {
        return -1; /* 已经是长度前缀格式 */
    }
    for (size_t k = 0; k < starts.size(); k++) {
        int32_t b = starts[k];
        int32_t e = (k + 1 < starts.size() ? starts[k + 1] : size);
        /* 去掉下一段起始码占的字节 */
        if (k + 1 < starts.size()) {
            e = starts[k + 1] - ((starts[k + 1] >= 4 && tmp[starts[k + 1] - 4] == 0 &&
                tmp[starts[k + 1] - 3] == 0 && tmp[starts[k + 1] - 2] == 0) ? 4 : 3);
        }
        int32_t len = e - b;
        if (len <= 0 || outLen + 4 + len > size) {
            return -1;
        }
        buf[outLen++] = static_cast<uint8_t>((len >> 24) & 0xFF);
        buf[outLen++] = static_cast<uint8_t>((len >> 16) & 0xFF);
        buf[outLen++] = static_cast<uint8_t>((len >> 8) & 0xFF);
        buf[outLen++] = static_cast<uint8_t>(len & 0xFF);
        std::memcpy(buf + outLen, tmp.data() + b, len);
        outLen += len;
    }
    return outLen;
}

std::string AvcMp4Write(const std::string &path, int32_t width, int32_t height, double fps,
                        const std::vector<uint8_t> &csdAnnexB,
                        const std::string &mdatPath,
                        const std::vector<uint32_t> &sampleSizes,
                        const std::vector<int64_t> &samplePtsUs,
                        const std::vector<uint8_t> &keyFlags)
{
    if (width <= 0 || height <= 0 || sampleSizes.empty()) {
        return "no samples";
    }
    std::vector<uint8_t> sps;
    std::vector<uint8_t> pps;
    SplitNal(csdAnnexB, sps, pps);
    if (sps.size() < 4 || pps.empty()) {
        return "bad csd sps=" + std::to_string(sps.size()) + " pps=" + std::to_string(pps.size());
    }
    const uint32_t n = static_cast<uint32_t>(sampleSizes.size());
    const double rate = fps > 0 ? fps : 30.0;
    /* 轨道时基取 90000（MPEG 常规），32 位时长可覆盖约 13 小时 */
    const uint32_t timescale = 90000;
    uint32_t defDelta = static_cast<uint32_t>(std::llround(static_cast<double>(timescale) / rate));
    if (defDelta == 0) {
        defDelta = 1;
    }

    /* ---- stts：按真实 PTS 差值计算（可变帧率安全），异常跳变收敛到 10 帧内 ---- */
    std::vector<uint32_t> deltas(n, defDelta);
    uint32_t prevDelta = defDelta;
    const bool havePts = samplePtsUs.size() == n;
    uint64_t duration = 0;
    for (uint32_t i = 0; i < n; i++) {
        uint32_t d = defDelta;
        if (havePts && i + 1 < n && samplePtsUs[i + 1] >= samplePtsUs[i]) {
            int64_t diffUs = samplePtsUs[i + 1] - samplePtsUs[i];
            d = static_cast<uint32_t>(std::llround(static_cast<double>(diffUs) * timescale / 1000000.0));
            if (d == 0) {
                d = 1;
            }
            uint32_t cap = defDelta * 10;
            if (d > cap) {
                d = cap;
            }
        } else if (havePts && n >= 2 && i + 1 == n) {
            d = prevDelta; /* 末帧沿用前一帧间隔 */
        }
        deltas[i] = d;
        prevDelta = d;
        duration += d;
    }
    std::vector<SttsRun> runs;
    for (uint32_t d : deltas) {
        if (!runs.empty() && runs.back().delta == d) {
            runs.back().count++;
        } else {
            SttsRun r;
            r.count = 1;
            r.delta = d;
            runs.push_back(r);
        }
    }

    /* ---- avcC ---- */
    std::string avcc;
    Put8(avcc, 1);
    Put8(avcc, sps[1]);
    Put8(avcc, sps[2]);
    Put8(avcc, sps[3]);
    Put8(avcc, 0xFF);
    Put8(avcc, 0xE1);
    Put16(avcc, static_cast<uint32_t>(sps.size()));
    avcc.append(reinterpret_cast<const char *>(sps.data()), sps.size());
    Put8(avcc, 1);
    Put16(avcc, static_cast<uint32_t>(pps.size()));
    avcc.append(reinterpret_cast<const char *>(pps.data()), pps.size());
    /* ---- avc1 ---- */
    std::string avc1;
    for (int i = 0; i < 6; i++) {
        Put8(avc1, 0);
    }
    Put16(avc1, 1);
    for (int i = 0; i < 16; i++) {
        Put8(avc1, 0);
    }
    Put16(avc1, static_cast<uint32_t>(width));
    Put16(avc1, static_cast<uint32_t>(height));
    Put32(avc1, 0x00480000);
    Put32(avc1, 0x00480000);
    Put32(avc1, 0);
    Put16(avc1, 1);
    for (int i = 0; i < 32; i++) {
        Put8(avc1, 0); // compressorname 空
    }
    Put16(avc1, 0x0018);
    Put16(avc1, 0xFFFF);
    avc1 += Box("avcC", avcc);
    std::string stsdBody;
    Put32(stsdBody, 1);
    stsdBody += Box("avc1", avc1);

    /* ---- stts ---- */
    std::string sttsBody;
    Put32(sttsBody, static_cast<uint32_t>(runs.size()));
    for (const SttsRun &r : runs) {
        Put32(sttsBody, r.count);
        Put32(sttsBody, r.delta);
    }

    /* ---- stsc：均匀分 chunk（每 kSamplesPerChunk 个样本一块，末块可少） ---- */
    const uint32_t chunkCount = (n + kSamplesPerChunk - 1) / kSamplesPerChunk;
    std::string stscBody;
    if (chunkCount <= 1) {
        /* 只有一个 chunk：samples_per_chunk 必须写实际样本数，不能写 256 */
        Put32(stscBody, 1);
        Put32(stscBody, 1);
        Put32(stscBody, n);
        Put32(stscBody, 1);
    } else {
        const uint32_t lastChunk = n - (chunkCount - 1) * kSamplesPerChunk;
        if (lastChunk == kSamplesPerChunk) {
            Put32(stscBody, 1);
            Put32(stscBody, 1);
            Put32(stscBody, kSamplesPerChunk);
            Put32(stscBody, 1);
        } else {
            Put32(stscBody, 2);
            Put32(stscBody, 1);
            Put32(stscBody, kSamplesPerChunk);
            Put32(stscBody, 1);
            Put32(stscBody, chunkCount);
            Put32(stscBody, lastChunk);
            Put32(stscBody, 1);
        }
    }

    /* ---- stsz ---- */
    uint64_t payloadBytes = 0;
    std::string stszBody;
    Put32(stszBody, 0);
    Put32(stszBody, n);
    for (uint32_t i = 0; i < n; i++) {
        Put32(stszBody, sampleSizes[i]);
        payloadBytes += sampleSizes[i];
    }

    /* ---- stss ---- */
    size_t allKey = 0;
    for (size_t i = 0; i < keyFlags.size(); i++) {
        if (keyFlags[i] != 0) {
            allKey++;
        }
    }
    std::string stssBox;
    if (allKey < n) {
        std::string stssBody;
        Put32(stssBody, static_cast<uint32_t>(allKey));
        for (size_t i = 0; i < keyFlags.size() && i < n; i++) {
            if (keyFlags[i] != 0) {
                Put32(stssBody, static_cast<uint32_t>(i + 1));
            }
        }
        stssBox = FullBox("stss", 0, 0, stssBody);
    }

    /* ---- ftyp / mdat 布局 ---- */
    std::string ftypBody;
    ftypBody.append("isom", 4);
    Put32(ftypBody, 512);
    ftypBody.append("isom", 4);
    ftypBody.append("iso2", 4);
    ftypBody.append("avc1", 4);
    ftypBody.append("mp41", 4);
    std::string ftyp = Box("ftyp", ftypBody);

    /* mdat 头用 64 位 largesize（size=1），大小已知无需回填 */
    const uint64_t ftypSize = ftyp.size();
    const uint64_t chunkBase = ftypSize + 16;
    std::vector<uint64_t> chunkOff(chunkCount, 0);
    bool needCo64 = false;
    {
        uint64_t off = chunkBase;
        for (uint32_t i = 0; i < n; i++) {
            if (i % kSamplesPerChunk == 0) {
                chunkOff[i / kSamplesPerChunk] = off;
                if (off > 0xFFFFFFFFull) {
                    needCo64 = true;
                }
            }
            off += sampleSizes[i];
        }
    }
    std::string stcoBody;
    if (needCo64) {
        Put32(stcoBody, chunkCount);
        for (uint32_t c = 0; c < chunkCount; c++) {
            Put64(stcoBody, chunkOff[c]);
        }
    } else {
        Put32(stcoBody, chunkCount);
        for (uint32_t c = 0; c < chunkCount; c++) {
            Put32(stcoBody, static_cast<uint32_t>(chunkOff[c]));
        }
    }

    std::string stblBody = FullBox("stsd", 0, 0, stsdBody) + FullBox("stts", 0, 0, sttsBody) +
        stssBox + FullBox("stsc", 0, 0, stscBody) + FullBox("stsz", 0, 0, stszBody) +
        FullBox(needCo64 ? "co64" : "stco", 0, 0, stcoBody);

    std::string drefBody;
    Put32(drefBody, 1);
    std::string urlBody;
    urlBody.append("url ", 4);
    Put8(urlBody, 0);
    Put24(urlBody, 1);
    drefBody += Box("url ", urlBody);
    std::string dinfBody = FullBox("dref", 0, 0, drefBody);

    std::string vmhdBody;
    Put16(vmhdBody, 0);
    Put16(vmhdBody, 0);
    Put16(vmhdBody, 0);
    Put16(vmhdBody, 0);
    std::string minfBody = FullBox("vmhd", 0, 1, vmhdBody) + Box("dinf", dinfBody) +
        Box("stbl", stblBody);

    std::string hdlrBody;
    Put32(hdlrBody, 0);
    hdlrBody.append("vide", 4);
    Put32(hdlrBody, 0);
    Put32(hdlrBody, 0);
    Put32(hdlrBody, 0);
    hdlrBody.push_back(0);
    hdlrBody.append("VideoHandler", 13);

    const uint64_t durMs = (duration * 1000 + timescale / 2) / timescale;
    std::string mdhdBody;
    Put32(mdhdBody, 0);
    Put32(mdhdBody, 0);
    Put32(mdhdBody, timescale);
    Put32(mdhdBody, static_cast<uint32_t>(duration));
    Put16(mdhdBody, 0x55C4);
    Put16(mdhdBody, 0);
    std::string mdiaBody = FullBox("mdhd", 0, 0, mdhdBody) + FullBox("hdlr", 0, 0, hdlrBody) +
        Box("minf", minfBody);

    std::string tkhdBody;
    Put32(tkhdBody, 0);
    Put32(tkhdBody, 0);
    Put32(tkhdBody, 1);
    Put32(tkhdBody, 0);
    Put32(tkhdBody, static_cast<uint32_t>(durMs));
    Put32(tkhdBody, 0);
    Put32(tkhdBody, 0);
    Put16(tkhdBody, 0);
    Put16(tkhdBody, 0);
    Put16(tkhdBody, 0);
    Put16(tkhdBody, 0);
    PutMatrix(tkhdBody);
    Put32(tkhdBody, static_cast<uint32_t>(width) << 16);
    Put32(tkhdBody, static_cast<uint32_t>(height) << 16);
    std::string trakBody = FullBox("tkhd", 0, 7, tkhdBody) + Box("mdia", mdiaBody);

    std::string mvhdBody;
    Put32(mvhdBody, 0);
    Put32(mvhdBody, 0);
    Put32(mvhdBody, 1000);
    Put32(mvhdBody, static_cast<uint32_t>(durMs));
    Put32(mvhdBody, 0x00010000);
    Put16(mvhdBody, 0x0100);
    Put16(mvhdBody, 0);
    for (int i = 0; i < 8; i++) {
        Put8(mvhdBody, 0);
    }
    PutMatrix(mvhdBody);
    for (int i = 0; i < 24; i++) {
        Put8(mvhdBody, 0);
    }
    Put32(mvhdBody, 2);

    std::string moovBody = FullBox("mvhd", 0, 0, mvhdBody) + Box("trak", trakBody);
    std::string moov = Box("moov", moovBody);

    /* ---- 落盘：先校验样本文件与索引一致，再流式搬 mdat ---- */
    struct stat mst;
    if (stat(mdatPath.c_str(), &mst) != 0) {
        return "mdat stat fail";
    }
    if (static_cast<uint64_t>(mst.st_size) != payloadBytes) {
        return "mdat size mismatch " + std::to_string(mst.st_size) + " vs " + std::to_string(payloadBytes);
    }
    int fd = open(path.c_str(), O_CREAT | O_WRONLY | O_TRUNC, 0644);
    if (fd < 0) {
        return "open fail";
    }
    if (WriteAll(fd, ftyp) != 0) {
        close(fd);
        return "write fail";
    }
    std::string mdatHead;
    Put32(mdatHead, 1); // largesize 标记
    mdatHead.append("mdat", 4);
    Put64(mdatHead, payloadBytes + 16);
    if (WriteAll(fd, mdatHead) != 0) {
        close(fd);
        return "write fail";
    }
    {
        int mfd = open(mdatPath.c_str(), O_RDONLY);
        if (mfd < 0) {
            close(fd);
            return "mdat open fail";
        }
        std::vector<char> tmp(1024 * 1024);
        ssize_t r = 0;
        while ((r = read(mfd, tmp.data(), tmp.size())) > 0) {
            ssize_t off = 0;
            while (off < r) {
                ssize_t w = write(fd, tmp.data() + off, r - off);
                if (w <= 0) {
                    close(mfd);
                    close(fd);
                    return "write fail";
                }
                off += w;
            }
        }
        close(mfd);
        if (r < 0) {
            close(fd);
            return "mdat read fail";
        }
    }
    if (WriteAll(fd, moov) != 0) {
        close(fd);
        return "write fail";
    }
    close(fd);
    return "";
}
