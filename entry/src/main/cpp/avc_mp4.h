#ifndef AVC_MP4_H
#define AVC_MP4_H

#include <cstdint>
#include <string>
#include <vector>

/* Annex-B（00 00 01 起始码）→ AVCC（4 字节长度前缀）；返回新的字节数，失败返回 -1 */
int32_t AnnexBToAvcc(uint8_t *buf, int32_t size);

/* Annex-B 切出 NAL，按类型收集 SPS/PPS */
void SplitNal(const std::vector<uint8_t> &in, std::vector<uint8_t> &sps, std::vector<uint8_t> &pps);

/* 自写 AVC MP4 封装（绕开系统 muxer 的 EOS 竞态）：
   - csd 为编码器首帧 CSD（Annex-B，含 SPS/PPS）；
   - 样本本体在 mdatPath 文件里（已是 AVCC 形态），流式搬入，不在内存里整存；
   - sampleSizes / samplePtsUs / keyFlags 为样本索引（pts 单位微秒），
     stts 按真实 PTS 差值多 run 写入，可变帧率不漂移；
   - 成功返回空字符串。 */
std::string AvcMp4Write(const std::string &path, int32_t width, int32_t height, double fps,
                        const std::vector<uint8_t> &csdAnnexB,
                        const std::string &mdatPath,
                        const std::vector<uint32_t> &sampleSizes,
                        const std::vector<int64_t> &samplePtsUs,
                        const std::vector<uint8_t> &keyFlags);

#endif
