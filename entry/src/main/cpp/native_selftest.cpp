#include "native_selftest.h"

#include <cstdint>
#include <cstring>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

#include "avc_mp4.h"

namespace {

uint32_t Be32(const uint8_t *p)
{
    return (static_cast<uint32_t>(p[0]) << 24) | (static_cast<uint32_t>(p[1]) << 16) |
           (static_cast<uint32_t>(p[2]) << 8) | static_cast<uint32_t>(p[3]);
}

bool ReadFileAll(const std::string &path, std::vector<uint8_t> &out, size_t maxLen)
{
    int fd = open(path.c_str(), O_RDONLY);
    if (fd < 0) {
        return false;
    }
    out.resize(maxLen);
    ssize_t r = read(fd, out.data(), maxLen);
    close(fd);
    if (r <= 0) {
        return false;
    }
    out.resize(static_cast<size_t>(r));
    return true;
}

}  // namespace

std::string NativeSelfTest(const std::string &workDir)
{
    // 1. AnnexBToAvcc：3 字节起始码
    {
        uint8_t annexb[] = {0x00, 0x00, 0x01, 0x67, 0x12, 0x34, 0x00, 0x00, 0x01, 0x68, 0x56, 0x78};
        int32_t n = AnnexBToAvcc(annexb, sizeof(annexb));
        if (n != 14) {
            return "selftest: AnnexBToAvcc(3byte) len=" + std::to_string(n);
        }
        if (Be32(annexb) != 3 || annexb[4] != 0x67) {
            return "selftest: AnnexBToAvcc(3byte) nal1";
        }
        if (Be32(annexb + 7) != 3 || annexb[11] != 0x68) {
            return "selftest: AnnexBToAvcc(3byte) nal2";
        }
    }
    // 2. AnnexBToAvcc：4 字节起始码
    {
        uint8_t annexb[] = {0x00, 0x00, 0x00, 0x01, 0x65, 0xAA, 0x00, 0x00, 0x00, 0x01, 0x65, 0xBB};
        int32_t n = AnnexBToAvcc(annexb, sizeof(annexb));
        if (n != 10) {
            return "selftest: AnnexBToAvcc(4byte) len=" + std::to_string(n);
        }
        if (Be32(annexb) != 2 || annexb[4] != 0x65 || annexb[10] != 0xBB) {
            return "selftest: AnnexBToAvcc(4byte) payload";
        }
    }
    // 3. AnnexBToAvcc：已是 AVCC 应返回 -1
    {
        uint8_t avcc[] = {0x00, 0x00, 0x00, 0x02, 0x65, 0xAA};
        if (AnnexBToAvcc(avcc, sizeof(avcc)) != -1) {
            return "selftest: AnnexBToAvcc(avcc) should be -1";
        }
    }
    // 4. SplitNal：切出 SPS(0x67) 与 PPS(0x68)
    {
        std::vector<uint8_t> csd = {0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E, 0x8C,
                                    0x00, 0x00, 0x01, 0x68, 0xCE, 0x06, 0xE2};
        std::vector<uint8_t> sps;
        std::vector<uint8_t> pps;
        SplitNal(csd, sps, pps);
        if (sps.size() != 5 || sps[0] != 0x67) {
            return "selftest: SplitNal sps";
        }
        if (pps.size() != 4 || pps[0] != 0x68) {
            return "selftest: SplitNal pps";
        }
    }
    // 5. AvcMp4Write：写 3 帧后回读校验 box 布局
    std::string mdatPath = workDir + "/selftest.mdat.tmp";
    std::string outPath = workDir + "/selftest.mp4";
    {
        int fd = open(mdatPath.c_str(), O_CREAT | O_WRONLY | O_TRUNC, 0644);
        if (fd < 0) {
            return "selftest: open mdat fail";
        }
        uint8_t sample[10] = {0x00, 0x00, 0x00, 0x06, 0x65, 0x01, 0x02, 0x03, 0x04, 0x05};
        for (int i = 0; i < 3; i++) {
            sample[4] = static_cast<uint8_t>(0x65 + i); // 区分帧内容
            if (write(fd, sample, sizeof(sample)) != static_cast<ssize_t>(sizeof(sample))) {
                close(fd);
                return "selftest: write mdat fail";
            }
        }
        close(fd);
    }
    {
        std::vector<uint8_t> csd = {0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E, 0x8C,
                                    0x00, 0x00, 0x01, 0x68, 0xCE, 0x06, 0xE2};
        std::vector<uint32_t> sizes = {10, 10, 10};
        std::vector<int64_t> ptsUs = {0, 33333, 66666};
        std::vector<uint8_t> keys = {1, 0, 0};
        std::string err = AvcMp4Write(outPath, 64, 64, 30.0, csd, mdatPath, sizes, ptsUs, keys);
        if (!err.empty()) {
            unlink(mdatPath.c_str());
            unlink(outPath.c_str());
            return "selftest: AvcMp4Write " + err;
        }
    }
    {
        std::vector<uint8_t> data;
        if (!ReadFileAll(outPath, data, 4096)) {
            unlink(mdatPath.c_str());
            unlink(outPath.c_str());
            return "selftest: read output fail";
        }
        // ftyp：size=32
        if (data.size() < 32 + 8 || Be32(data.data()) != 32 ||
            std::memcmp(data.data() + 4, "ftyp", 4) != 0) {
            unlink(mdatPath.c_str());
            unlink(outPath.c_str());
            return "selftest: ftyp layout";
        }
        // mdat：size=1 + largesize=16+30=46
        const uint8_t *mdat = data.data() + 32;
        if (Be32(mdat) != 1 || std::memcmp(mdat + 4, "mdat", 4) != 0 ||
            Be32(mdat + 8) != 0 || Be32(mdat + 12) != 46) {
            unlink(mdatPath.c_str());
            unlink(outPath.c_str());
            return "selftest: mdat layout";
        }
        // moov：紧跟在 ftyp + mdat 之后
        const uint8_t *moov = data.data() + 32 + 46;
        if (data.size() < 32 + 46 + 8 || Be32(moov) < 8 ||
            std::memcmp(moov + 4, "moov", 4) != 0) {
            unlink(mdatPath.c_str());
            unlink(outPath.c_str());
            return "selftest: moov layout";
        }
    }
    unlink(mdatPath.c_str());
    unlink(outPath.c_str());
    return "";
}
