#ifndef SHIYI_AUDIO_PEAKS_H
#define SHIYI_AUDIO_PEAKS_H

#include <cstdint>
#include <string>
#include <vector>

/** 解出文件首条音轨的峰值包络，返回 buckets 个 0..100 的整数；失败返回空并置 err */
bool AudioPeaks(const std::string &path, int32_t buckets, std::vector<int32_t> &out,
                std::string &err);

#endif
