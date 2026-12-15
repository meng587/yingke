#ifndef SHIYI_NATIVE_SELFTEST_H
#define SHIYI_NATIVE_SELFTEST_H

#include <string>

/**
 * 原生层自测：校验 AnnexB→AVCC 转换、NAL 切分与自写 AVC MP4 封装的正确性。
 * workDir 为可写临时目录。返回空字符串表示全部通过，否则返回失败项描述。
 */
std::string NativeSelfTest(const std::string &workDir);

#endif // SHIYI_NATIVE_SELFTEST_H
