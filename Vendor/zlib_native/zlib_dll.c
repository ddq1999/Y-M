// zlib_dll.c —— LenoZlib 的原生层：zlib 1.3.1 的极薄封装
//
// 为什么单独一个共享库：LenoCompress / LenoZip / LenoXLSX / 将来的 LenoTar 都要
//   deflate/inflate，写四份必然在边界（wbits、cap、错误码）上不一致。
//
// 接口约定（Leno 侧只用这几个）：
//   · zl_compress(level, wbits, in, n, out, cap) → 写入字节数；失败 -1
//        wbits: 15 = zlib，-15 = raw deflate，31 = gzip
//   · zl_decompress(wbits, in, n, out, cap) → 写入字节数；
//        失败 -1；**输出不够时 -2**（Leno 侧按 -2 把缓冲翻倍重试）
//   · zl_bound(n) → 压缩输出上界（compressBound + 64）
//   · zl_crc32(crc, data, n)
#include <stdint.h>
#include <string.h>
#include "zlib.h"

#ifdef _WIN32
#define EXPORT __declspec(dllexport)
#else
#define EXPORT __attribute__((visibility("default")))
#endif

EXPORT int zl_version(void) { return 1; }

EXPORT int zl_bound(int n) {
    return (int)compressBound((uLong)n) + 64;
}

EXPORT int zl_compress(int level, int wbits, const char* in, int n, char* out, int cap) {
    z_stream s;
    memset(&s, 0, sizeof(s));
    if (deflateInit2(&s, level, Z_DEFLATED, wbits, 8, Z_DEFAULT_STRATEGY) != Z_OK) return -1;
    s.next_in = (Bytef*)in;
    s.avail_in = (uInt)n;
    s.next_out = (Bytef*)out;
    s.avail_out = (uInt)cap;
    int rc = deflate(&s, Z_FINISH);
    int total = (int)s.total_out;
    deflateEnd(&s);
    if (rc != Z_STREAM_END) return -1;
    return total;
}

EXPORT int zl_decompress(int wbits, const char* in, int n, char* out, int cap) {
    z_stream s;
    memset(&s, 0, sizeof(s));
    if (inflateInit2(&s, wbits) != Z_OK) return -1;
    s.next_in = (Bytef*)in;
    s.avail_in = (uInt)n;
    s.next_out = (Bytef*)out;
    s.avail_out = (uInt)cap;
    int rc = inflate(&s, Z_FINISH);
    int total = (int)s.total_out;
    // 输出缓冲写满时 zlib 可能给 Z_OK 或 Z_BUF_ERROR —— 两者都表示"需要更大缓冲"
    int need_more = (s.avail_out == 0 && (rc == Z_OK || rc == Z_BUF_ERROR));
    int ok = (rc == Z_STREAM_END) || (rc == Z_OK && s.avail_in == 0);
    inflateEnd(&s);
    if (need_more) return -2;
    return ok ? total : -1;
}

EXPORT unsigned int zl_crc32(unsigned int crc, const char* data, int n) {
    return (unsigned int)crc32((uLong)crc, (const Bytef*)data, (uInt)n);
}
