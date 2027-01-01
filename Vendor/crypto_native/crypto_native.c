// ============================================================================
// crypto_native.c —— LenoCrypto 的原生加速库（DLL/SO），不依赖任何系统加密库
//
// 为什么单独一个动态库（而不是塞进 VM）：
//   · 不侵入运行时：只在 LenoCrypto 里 `ffi.load`，模块缺失时纯 Leno 版照常工作；
//   · 与 LenoMusic / LenoQR 同一套模式：源码在 LenoMoudleSrc\LenoCrypto\src，
//     产物放 build\leno_module\LenoCrypto\lib\win\crypto_native.dll（linux 同名 .so）；
//   · 不引 BCrypt / OpenSSL：全部自带实现，裁剪过的系统上也能跑，跨平台行为一致。
//
// 约定：
//   · 所有函数只吃 (const char*, int) 的字节缓冲，写出到调用方给的 out；
//   · 返回**写入字节数**；失败返回负数（Leno 侧统一抛错）；
//   · 不做内存分配返回给调用方（避免跨 CRT 释放）。
//
// 与 LenoCrypto 纯 Leno 版的关系：那份是参考实现，本库必须与它逐字节一致
//   —— 验收脚本 test/test_crypto_diff.leno（固定用例）就是干这个的。
// ============================================================================
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

#ifdef _WIN32
#define EXPORT __declspec(dllexport)
#else
#define EXPORT __attribute__((visibility("default")))
#endif

// ==================== 基础哈希 ====================
static uint32_t rol32(uint32_t x, int n) { return (x << n) | (x >> (32 - n)); }
static uint32_t ror32(uint32_t x, int n) { return (x >> n) | (x << (32 - n)); }
static uint64_t ror64(uint64_t x, int n) { return (x >> n) | (x << (64 - n)); }

// ---- SHA-1 ----
static void sha1_block(uint32_t h[5], const uint8_t* p) {
    uint32_t w[80];
    for (int i = 0; i < 16; i++)
        w[i] = ((uint32_t)p[i*4] << 24) | ((uint32_t)p[i*4+1] << 16) | ((uint32_t)p[i*4+2] << 8) | p[i*4+3];
    for (int i = 16; i < 80; i++) w[i] = rol32(w[i-3] ^ w[i-8] ^ w[i-14] ^ w[i-16], 1);
    uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
    for (int i = 0; i < 80; i++) {
        uint32_t f, k;
        if (i < 20) { f = (b & c) | ((~b) & d); k = 0x5A827999u; }
        else if (i < 40) { f = b ^ c ^ d; k = 0x6ED9EBA1u; }
        else if (i < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDCu; }
        else { f = b ^ c ^ d; k = 0xCA62C1D6u; }
        uint32_t t = rol32(a, 5) + f + e + k + w[i];
        e = d; d = c; c = rol32(b, 30); b = a; a = t;
    }
    h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e;
}

static void sha1_calc(const uint8_t* data, size_t len, uint8_t out[20]) {
    uint32_t h[5] = {0x67452301u, 0xEFCDAB89u, 0x98BADCFEu, 0x10325476u, 0xC3D2E1F0u};
    size_t full = len / 64;
    for (size_t i = 0; i < full; i++) sha1_block(h, data + i * 64);
    uint8_t tail[128];
    size_t rem = len % 64;
    memset(tail, 0, sizeof(tail));
    memcpy(tail, data + full * 64, rem);
    tail[rem] = 0x80;
    size_t tl = (rem + 9 <= 64) ? 64 : 128;
    uint64_t bits = (uint64_t)len * 8;
    for (int i = 0; i < 8; i++) tail[tl - 1 - i] = (uint8_t)(bits >> (8 * i));
    sha1_block(h, tail);
    if (tl == 128) sha1_block(h, tail + 64);
    for (int i = 0; i < 5; i++) {
        out[i*4] = (uint8_t)(h[i] >> 24); out[i*4+1] = (uint8_t)(h[i] >> 16);
        out[i*4+2] = (uint8_t)(h[i] >> 8); out[i*4+3] = (uint8_t)h[i];
    }
}

// ---- SHA-256 ----
static const uint32_t K256[64] = {
    0x428a2f98u,0x71374491u,0xb5c0fbcfu,0xe9b5dba5u,0x3956c25bu,0x59f111f1u,0x923f82a4u,0xab1c5ed5u,
    0xd807aa98u,0x12835b01u,0x243185beu,0x550c7dc3u,0x72be5d74u,0x80deb1feu,0x9bdc06a7u,0xc19bf174u,
    0xe49b69c1u,0xefbe4786u,0x0fc19dc6u,0x240ca1ccu,0x2de92c6fu,0x4a7484aau,0x5cb0a9dcu,0x76f988dau,
    0x983e5152u,0xa831c66du,0xb00327c8u,0xbf597fc7u,0xc6e00bf3u,0xd5a79147u,0x06ca6351u,0x14292967u,
    0x27b70a85u,0x2e1b2138u,0x4d2c6dfcu,0x53380d13u,0x650a7354u,0x766a0abbu,0x81c2c92eu,0x92722c85u,
    0xa2bfe8a1u,0xa81a664bu,0xc24b8b70u,0xc76c51a3u,0xd192e819u,0xd6990624u,0xf40e3585u,0x106aa070u,
    0x19a4c116u,0x1e376c08u,0x2748774cu,0x34b0bcb5u,0x391c0cb3u,0x4ed8aa4au,0x5b9cca4fu,0x682e6ff3u,
    0x748f82eeu,0x78a5636fu,0x84c87814u,0x8cc70208u,0x90befffau,0xa4506cebu,0xbef9a3f7u,0xc67178f2u
};

static void sha256_block(uint32_t h[8], const uint8_t* p) {
    uint32_t w[64];
    for (int i = 0; i < 16; i++)
        w[i] = ((uint32_t)p[i*4] << 24) | ((uint32_t)p[i*4+1] << 16) | ((uint32_t)p[i*4+2] << 8) | p[i*4+3];
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = ror32(w[i-15], 7) ^ ror32(w[i-15], 18) ^ (w[i-15] >> 3);
        uint32_t s1 = ror32(w[i-2], 17) ^ ror32(w[i-2], 19) ^ (w[i-2] >> 10);
        w[i] = w[i-16] + s0 + w[i-7] + s1;
    }
    uint32_t a=h[0],b=h[1],c=h[2],d=h[3],e=h[4],f=h[5],g=h[6],hh=h[7];
    for (int i = 0; i < 64; i++) {
        uint32_t S1 = ror32(e,6) ^ ror32(e,11) ^ ror32(e,25);
        uint32_t ch = (e & f) ^ ((~e) & g);
        uint32_t t1 = hh + S1 + ch + K256[i] + w[i];
        uint32_t S0 = ror32(a,2) ^ ror32(a,13) ^ ror32(a,22);
        uint32_t mj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2 = S0 + mj;
        hh=g; g=f; f=e; e=d+t1; d=c; c=b; b=a; a=t1+t2;
    }
    h[0]+=a; h[1]+=b; h[2]+=c; h[3]+=d; h[4]+=e; h[5]+=f; h[6]+=g; h[7]+=hh;
}

static void sha256_calc(const uint8_t* data, size_t len, uint8_t out[32]) {
    uint32_t h[8] = {0x6a09e667u,0xbb67ae85u,0x3c6ef372u,0xa54ff53au,
                     0x510e527fu,0x9b05688cu,0x1f83d9abu,0x5be0cd19u};
    size_t full = len / 64;
    for (size_t i = 0; i < full; i++) sha256_block(h, data + i * 64);
    uint8_t tail[128];
    size_t rem = len % 64;
    memset(tail, 0, sizeof(tail));
    memcpy(tail, data + full * 64, rem);
    tail[rem] = 0x80;
    size_t tl = (rem + 9 <= 64) ? 64 : 128;
    uint64_t bits = (uint64_t)len * 8;
    for (int i = 0; i < 8; i++) tail[tl - 1 - i] = (uint8_t)(bits >> (8 * i));
    sha256_block(h, tail);
    if (tl == 128) sha256_block(h, tail + 64);
    for (int i = 0; i < 8; i++) {
        out[i*4] = (uint8_t)(h[i] >> 24); out[i*4+1] = (uint8_t)(h[i] >> 16);
        out[i*4+2] = (uint8_t)(h[i] >> 8); out[i*4+3] = (uint8_t)h[i];
    }
}

// ---- SHA-512 ----
static const uint64_t K512[80] = {
    0x428a2f98d728ae22ULL,0x7137449123ef65cdULL,0xb5c0fbcfec4d3b2fULL,0xe9b5dba58189dbbcULL,
    0x3956c25bf348b538ULL,0x59f111f1b605d019ULL,0x923f82a4af194f9bULL,0xab1c5ed5da6d8118ULL,
    0xd807aa98a3030242ULL,0x12835b0145706fbeULL,0x243185be4ee4b28cULL,0x550c7dc3d5ffb4e2ULL,
    0x72be5d74f27b896fULL,0x80deb1fe3b1696b1ULL,0x9bdc06a725c71235ULL,0xc19bf174cf692694ULL,
    0xe49b69c19ef14ad2ULL,0xefbe4786384f25e3ULL,0x0fc19dc68b8cd5b5ULL,0x240ca1cc77ac9c65ULL,
    0x2de92c6f592b0275ULL,0x4a7484aa6ea6e483ULL,0x5cb0a9dcbd41fbd4ULL,0x76f988da831153b5ULL,
    0x983e5152ee66dfabULL,0xa831c66d2db43210ULL,0xb00327c898fb213fULL,0xbf597fc7beef0ee4ULL,
    0xc6e00bf33da88fc2ULL,0xd5a79147930aa725ULL,0x06ca6351e003826fULL,0x142929670a0e6e70ULL,
    0x27b70a8546d22ffcULL,0x2e1b21385c26c926ULL,0x4d2c6dfc5ac42aedULL,0x53380d139d95b3dfULL,
    0x650a73548baf63deULL,0x766a0abb3c77b2a8ULL,0x81c2c92e47edaee6ULL,0x92722c851482353bULL,
    0xa2bfe8a14cf10364ULL,0xa81a664bbc423001ULL,0xc24b8b70d0f89791ULL,0xc76c51a30654be30ULL,
    0xd192e819d6ef5218ULL,0xd69906245565a910ULL,0xf40e35855771202aULL,0x106aa07032bbd1b8ULL,
    0x19a4c116b8d2d0c8ULL,0x1e376c085141ab53ULL,0x2748774cdf8eeb99ULL,0x34b0bcb5e19b48a8ULL,
    0x391c0cb3c5c95a63ULL,0x4ed8aa4ae3418acbULL,0x5b9cca4f7763e373ULL,0x682e6ff3d6b2b8a3ULL,
    0x748f82ee5defb2fcULL,0x78a5636f43172f60ULL,0x84c87814a1f0ab72ULL,0x8cc702081a6439ecULL,
    0x90befffa23631e28ULL,0xa4506cebde82bde9ULL,0xbef9a3f7b2c67915ULL,0xc67178f2e372532bULL,
    0xca273eceea26619cULL,0xd186b8c721c0c207ULL,0xeada7dd6cde0eb1eULL,0xf57d4f7fee6ed178ULL,
    0x06f067aa72176fbaULL,0x0a637dc5a2c898a6ULL,0x113f9804bef90daeULL,0x1b710b35131c471bULL,
    0x28db77f523047d84ULL,0x32caab7b40c72493ULL,0x3c9ebe0a15c9bebcULL,0x431d67c49c100d4cULL,
    0x4cc5d4becb3e42b6ULL,0x597f299cfc657e2aULL,0x5fcb6fab3ad6faecULL,0x6c44198c4a475817ULL
};

static void sha512_block(uint64_t h[8], const uint8_t* p) {
    uint64_t w[80];
    for (int i = 0; i < 16; i++) {
        w[i] = 0;
        for (int j = 0; j < 8; j++) w[i] = (w[i] << 8) | p[i*8 + j];
    }
    for (int i = 16; i < 80; i++) {
        uint64_t s0 = ror64(w[i-15], 1) ^ ror64(w[i-15], 8) ^ (w[i-15] >> 7);
        uint64_t s1 = ror64(w[i-2], 19) ^ ror64(w[i-2], 61) ^ (w[i-2] >> 6);
        w[i] = w[i-16] + s0 + w[i-7] + s1;
    }
    uint64_t a=h[0],b=h[1],c=h[2],d=h[3],e=h[4],f=h[5],g=h[6],hh=h[7];
    for (int i = 0; i < 80; i++) {
        uint64_t S1 = ror64(e,14) ^ ror64(e,18) ^ ror64(e,41);
        uint64_t ch = (e & f) ^ ((~e) & g);
        uint64_t t1 = hh + S1 + ch + K512[i] + w[i];
        uint64_t S0 = ror64(a,28) ^ ror64(a,34) ^ ror64(a,39);
        uint64_t mj = (a & b) ^ (a & c) ^ (b & c);
        uint64_t t2 = S0 + mj;
        hh=g; g=f; f=e; e=d+t1; d=c; c=b; b=a; a=t1+t2;
    }
    h[0]+=a; h[1]+=b; h[2]+=c; h[3]+=d; h[4]+=e; h[5]+=f; h[6]+=g; h[7]+=hh;
}

static void sha512_calc(const uint8_t* data, size_t len, uint8_t out[64]) {
    uint64_t h[8] = {0x6a09e667f3bcc908ULL,0xbb67ae8584caa73bULL,0x3c6ef372fe94f82bULL,
                     0xa54ff53a5f1d36f1ULL,0x510e527fade682d1ULL,0x9b05688c2b3e6c1fULL,
                     0x1f83d9abfb41bd6bULL,0x5be0cd19137e2179ULL};
    size_t full = len / 128;
    for (size_t i = 0; i < full; i++) sha512_block(h, data + i * 128);
    uint8_t tail[256];
    size_t rem = len % 128;
    memset(tail, 0, sizeof(tail));
    memcpy(tail, data + full * 128, rem);
    tail[rem] = 0x80;
    size_t tl = (rem + 17 <= 128) ? 128 : 256;
    uint64_t bits = (uint64_t)len * 8;
    for (int i = 0; i < 8; i++) tail[tl - 1 - i] = (uint8_t)(bits >> (8 * i));
    sha512_block(h, tail);
    if (tl == 256) sha512_block(h, tail + 128);
    for (int i = 0; i < 8; i++)
        for (int j = 0; j < 8; j++) out[i*8+j] = (uint8_t)(h[i] >> (56 - 8*j));
}

// ==================== HMAC ====================
static size_t hash_len(int alg) { return alg == 1 ? 20 : (alg == 3 ? 64 : 32); }
static size_t block_len(int alg) { return alg == 3 ? 128 : 64; }

static void hash_calc(int alg, const uint8_t* d, size_t n, uint8_t* out, size_t* olen) {
    if (alg == 1) { sha1_calc(d, n, out); *olen = 20; }
    else if (alg == 3) { sha512_calc(d, n, out); *olen = 64; }
    else { sha256_calc(d, n, out); *olen = 32; }
}

static void hmac_calc(int alg, const uint8_t* key, size_t klen,
                      const uint8_t* msg, size_t mlen, uint8_t* out, size_t* olen) {
    size_t bl = block_len(alg), hl = hash_len(alg);
    uint8_t k[128];
    memset(k, 0, sizeof(k));
    if (klen > bl) { size_t t; hash_calc(alg, key, klen, k, &t); }
    else if (klen) memcpy(k, key, klen);

    uint8_t ipad[128], opad[192];   // opad 要能放下 bl(max 128) + 内层哈希(max 64)
    for (size_t i = 0; i < bl; i++) { ipad[i] = k[i] ^ 0x36; opad[i] = k[i] ^ 0x5C; }
    uint8_t* inner = (uint8_t*)malloc(bl + mlen);
    if (!inner) { *olen = 0; return; }
    memcpy(inner, ipad, bl);
    if (mlen) memcpy(inner + bl, msg, mlen);
    uint8_t ih[64]; size_t ihlen = 0;
    hash_calc(alg, inner, bl + mlen, ih, &ihlen);
    free(inner);

    memcpy(opad + bl, ih, ihlen);
    hash_calc(alg, opad, bl + ihlen, out, olen);
    *olen = hl;
}

// ==================== ChaCha20（RFC 8439）====================
static uint32_t ld32(const uint8_t* p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static void st32(uint8_t* p, uint32_t v) {
    p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}
#define QR(a,b,c,d) \
    a += b; d ^= a; d = rol32(d,16); \
    c += d; b ^= c; b = rol32(b,12); \
    a += b; d ^= a; d = rol32(d,8);  \
    c += d; b ^= c; b = rol32(b,7)

static void chacha_block(const uint8_t* key, const uint8_t* nonce, uint32_t counter, uint8_t out[64]) {
    uint32_t st[16], w[16];
    st[0]=0x61707865u; st[1]=0x3320646eu; st[2]=0x79622d32u; st[3]=0x6b206574u;
    for (int i = 0; i < 8; i++) st[4+i] = ld32(key + i*4);
    st[12] = counter;
    for (int i = 0; i < 3; i++) st[13+i] = ld32(nonce + i*4);
    memcpy(w, st, sizeof(st));
    for (int i = 0; i < 10; i++) {
        QR(w[0],w[4],w[8],w[12]);  QR(w[1],w[5],w[9],w[13]);
        QR(w[2],w[6],w[10],w[14]); QR(w[3],w[7],w[11],w[15]);
        QR(w[0],w[5],w[10],w[15]); QR(w[1],w[6],w[11],w[12]);
        QR(w[2],w[7],w[8],w[13]);  QR(w[3],w[4],w[9],w[14]);
    }
    for (int i = 0; i < 16; i++) st32(out + i*4, w[i] + st[i]);
}

static void chacha_xor(const uint8_t* key, const uint8_t* nonce, uint32_t counter,
                       const uint8_t* in, size_t n, uint8_t* out) {
    uint8_t ks[64];
    size_t off = 0;
    while (off < n) {
        chacha_block(key, nonce, counter, ks);
        size_t take = n - off < 64 ? n - off : 64;
        for (size_t i = 0; i < take; i++) out[off + i] = in[off + i] ^ ks[i];
        off += take;
        counter++;
    }
}

// ==================== Poly1305（26 位 × 5 肢，全文 uint64）====================
static void poly1305_calc(const uint8_t* key, const uint8_t* msg, size_t len, uint8_t out[16]) {
    uint32_t r0,r1,r2,r3,r4;
    // clamp + 26 位拆分
    r0 = (ld32(key)      ) & 0x3ffffffu;
    r1 = (ld32(key + 3) >> 2) & 0x3ffff03u;
    r2 = (ld32(key + 6) >> 4) & 0x3ffc0ffu;
    r3 = (ld32(key + 9) >> 6) & 0x3f03fffu;
    r4 = (ld32(key + 12) >> 8) & 0x00fffffu;

    uint32_t s1 = r1 * 5, s2 = r2 * 5, s3 = r3 * 5, s4 = r4 * 5;
    uint32_t h0 = 0, h1 = 0, h2 = 0, h3 = 0, h4 = 0;

    while (len > 0) {
        uint8_t blk[17];
        size_t take = len < 16 ? len : 16;
        memset(blk, 0, sizeof(blk));
        memcpy(blk, msg, take);
        blk[take] = 0x01;                          // 满块 ⇒ 第 17 字节（即 2^128）；残块 ⇒ 2^(8*take)
        uint32_t n0 = (ld32(blk)      ) & 0x3ffffffu;
        uint32_t n1 = (ld32(blk + 3) >> 2) & 0x3ffffffu;
        uint32_t n2 = (ld32(blk + 6) >> 4) & 0x3ffffffu;
        uint32_t n3 = (ld32(blk + 9) >> 6) & 0x3ffffffu;
        uint32_t n4 = ((ld32(blk + 12) >> 8) | ((uint32_t)blk[16] << 24)) & 0x3ffffffu;

        h0 += n0; h1 += n1; h2 += n2; h3 += n3; h4 += n4;

        uint64_t d0 = (uint64_t)h0*r0 + (uint64_t)h1*s4 + (uint64_t)h2*s3 + (uint64_t)h3*s2 + (uint64_t)h4*s1;
        uint64_t d1 = (uint64_t)h0*r1 + (uint64_t)h1*r0 + (uint64_t)h2*s4 + (uint64_t)h3*s3 + (uint64_t)h4*s2;
        uint64_t d2 = (uint64_t)h0*r2 + (uint64_t)h1*r1 + (uint64_t)h2*r0 + (uint64_t)h3*s4 + (uint64_t)h4*s3;
        uint64_t d3 = (uint64_t)h0*r3 + (uint64_t)h1*r2 + (uint64_t)h2*r1 + (uint64_t)h3*r0 + (uint64_t)h4*s4;
        uint64_t d4 = (uint64_t)h0*r4 + (uint64_t)h1*r3 + (uint64_t)h2*r2 + (uint64_t)h3*r1 + (uint64_t)h4*r0;

        uint32_t c;
        c = (uint32_t)(d0 >> 26); h0 = (uint32_t)d0 & 0x3ffffffu; d1 += c;
        c = (uint32_t)(d1 >> 26); h1 = (uint32_t)d1 & 0x3ffffffu; d2 += c;
        c = (uint32_t)(d2 >> 26); h2 = (uint32_t)d2 & 0x3ffffffu; d3 += c;
        c = (uint32_t)(d3 >> 26); h3 = (uint32_t)d3 & 0x3ffffffu; d4 += c;
        c = (uint32_t)(d4 >> 26); h4 = (uint32_t)d4 & 0x3ffffffu; h0 += c * 5;
        c = h0 >> 26; h0 &= 0x3ffffffu; h1 += c;

        msg += take;
        len -= take;
        if (take < 16) break;
    }

    // 最终约减：h + (2^130 - 5) 的进位处理
    uint32_t c;
    c = h1 >> 26; h1 &= 0x3ffffffu; h2 += c;
    c = h2 >> 26; h2 &= 0x3ffffffu; h3 += c;
    c = h3 >> 26; h3 &= 0x3ffffffu; h4 += c;
    c = h4 >> 26; h4 &= 0x3ffffffu; h0 += c * 5;
    c = h0 >> 26; h0 &= 0x3ffffffu; h1 += c;

    // 计算 h + 5 并判断是否 >= 2^130
    uint32_t g0 = h0 + 5; c = g0 >> 26; g0 &= 0x3ffffffu;
    uint32_t g1 = h1 + c; c = g1 >> 26; g1 &= 0x3ffffffu;
    uint32_t g2 = h2 + c; c = g2 >> 26; g2 &= 0x3ffffffu;
    uint32_t g3 = h3 + c; c = g3 >> 26; g3 &= 0x3ffffffu;
    uint32_t g4 = h4 + c - (1u << 26);

    uint32_t mask = (g4 >> 31) - 1;   // g4 为负（无进位）时 mask = 0
    g0 &= mask; g1 &= mask; g2 &= mask; g3 &= mask; g4 &= mask;
    mask = ~mask;
    h0 = (h0 & mask) | g0;
    h1 = (h1 & mask) | g1;
    h2 = (h2 & mask) | g2;
    h3 = (h3 & mask) | g3;
    h4 = (h4 & mask) | g4;

    // h += s（key 后 16 字节）
    uint64_t f;
    uint32_t s0 = ld32(key + 16), s1b = ld32(key + 20), s2b = ld32(key + 24), s3b = ld32(key + 28);
    f = (uint64_t)(h0 | (h1 << 26)) + s0; st32(out, (uint32_t)f);
    f = (uint64_t)((h1 >> 6) | (h2 << 20)) + s1b + (f >> 32); st32(out + 4, (uint32_t)f);
    f = (uint64_t)((h2 >> 12) | (h3 << 14)) + s2b + (f >> 32); st32(out + 8, (uint32_t)f);
    f = (uint64_t)((h3 >> 18) | (h4 << 8)) + s3b + (f >> 32); st32(out + 12, (uint32_t)f);
}

// ==================== 导出函数 ====================
EXPORT int cn_version(void) { return 1; }

EXPORT int cn_sha1(const char* in, int n, char* out) {
    sha1_calc((const uint8_t*)in, (size_t)n, (uint8_t*)out);
    return 20;
}
EXPORT int cn_sha256(const char* in, int n, char* out) {
    sha256_calc((const uint8_t*)in, (size_t)n, (uint8_t*)out);
    return 32;
}
EXPORT int cn_sha512(const char* in, int n, char* out) {
    sha512_calc((const uint8_t*)in, (size_t)n, (uint8_t*)out);
    return 64;
}

// alg: 1=sha1 2=sha256 3=sha512
EXPORT int cn_hmac(int alg, const char* key, int klen, const char* msg, int mlen, char* out) {
    size_t olen = 0;
    hmac_calc(alg, (const uint8_t*)key, (size_t)klen, (const uint8_t*)msg, (size_t)mlen,
              (uint8_t*)out, &olen);
    return (int)olen;
}

EXPORT int cn_chacha20(const char* key, const char* nonce, int counter,
                       const char* in, int n, char* out) {
    chacha_xor((const uint8_t*)key, (const uint8_t*)nonce, (uint32_t)counter,
               (const uint8_t*)in, (size_t)n, (uint8_t*)out);
    return n;
}

EXPORT int cn_poly1305(const char* key, const char* msg, int n, char* out) {
    poly1305_calc((const uint8_t*)key, (const uint8_t*)msg, (size_t)n, (uint8_t*)out);
    return 16;
}

EXPORT int cn_aead_seal(const char* key, const char* nonce,
                        const char* aad, int alen, const char* pt, int n, char* out) {
    uint8_t otk[64];
    chacha_block((const uint8_t*)key, (const uint8_t*)nonce, 0, otk);
    chacha_xor((const uint8_t*)key, (const uint8_t*)nonce, 1, (const uint8_t*)pt, (size_t)n,
               (uint8_t*)out);

    size_t pad_a = (16 - ((size_t)alen % 16)) % 16;
    size_t pad_c = (16 - ((size_t)n % 16)) % 16;
    size_t maclen = (size_t)alen + pad_a + (size_t)n + pad_c + 16;
    uint8_t* mac = (uint8_t*)calloc(1, maclen);
    if (!mac) return -1;
    size_t off = 0;
    memcpy(mac + off, aad, (size_t)alen); off += (size_t)alen + pad_a;
    memcpy(mac + off, out, (size_t)n); off += (size_t)n + pad_c;
    uint64_t la = (uint64_t)alen, lc = (uint64_t)n;
    for (int i = 0; i < 8; i++) mac[off + i] = (uint8_t)(la >> (8*i));
    for (int i = 0; i < 8; i++) mac[off + 8 + i] = (uint8_t)(lc >> (8*i));

    poly1305_calc(otk, mac, maclen, (uint8_t*)(out + n));
    free(mac);
    return n + 16;
}

EXPORT int cn_aead_open(const char* key, const char* nonce,
                        const char* aad, int alen, const char* sealed, int n, char* out) {
    if (n < 16) return -1;
    int clen = n - 16;
    uint8_t otk[64];
    chacha_block((const uint8_t*)key, (const uint8_t*)nonce, 0, otk);

    size_t pad_a = (16 - ((size_t)alen % 16)) % 16;
    size_t pad_c = (16 - ((size_t)clen % 16)) % 16;
    size_t maclen = (size_t)alen + pad_a + (size_t)clen + pad_c + 16;
    uint8_t* mac = (uint8_t*)calloc(1, maclen);
    if (!mac) return -1;
    size_t off = 0;
    memcpy(mac + off, aad, (size_t)alen); off += (size_t)alen + pad_a;
    memcpy(mac + off, sealed, (size_t)clen); off += (size_t)clen + pad_c;
    uint64_t la = (uint64_t)alen, lc = (uint64_t)clen;
    for (int i = 0; i < 8; i++) mac[off + i] = (uint8_t)(la >> (8*i));
    for (int i = 0; i < 8; i++) mac[off + 8 + i] = (uint8_t)(lc >> (8*i));

    uint8_t tag[16];
    poly1305_calc(otk, mac, maclen, tag);
    free(mac);

    uint8_t diff = 0;
    for (int i = 0; i < 16; i++) diff |= (uint8_t)(tag[i] ^ sealed[clen + i]);
    if (diff != 0) return -1;

    chacha_xor((const uint8_t*)key, (const uint8_t*)nonce, 1, (const uint8_t*)sealed, (size_t)clen,
               (uint8_t*)out);
    return clen;
}

// ==================== MD5 ====================
static const uint32_t MD5_K[64] = {
    0xd76aa478,0xe8c7b756,0x242070db,0xc1bdceee,0xf57c0faf,0x4787c62a,0xa8304613,0xfd469501,
    0x698098d8,0x8b44f7af,0xffff5bb1,0x895cd7be,0x6b901122,0xfd987193,0xa679438e,0x49b40821,
    0xf61e2562,0xc040b340,0x265e5a51,0xe9b6c7aa,0xd62f105d,0x02441453,0xd8a1e681,0xe7d3fbc8,
    0x21e1cde6,0xc33707d6,0xf4d50d87,0x455a14ed,0xa9e3e905,0xfcefa3f8,0x676f02d9,0x8d2a4c8a,
    0xfffa3942,0x8771f681,0x6d9d6122,0xfde5380c,0xa4beea44,0x4bdecfa9,0xf6bb4b60,0xbebfbc70,
    0x289b7ec6,0xeaa127fa,0xd4ef3085,0x04881d05,0xd9d4d039,0xe6db99e5,0x1fa27cf8,0xc4ac5665,
    0xf4292244,0x432aff97,0xab9423a7,0xfc93a039,0x655b59c3,0x8f0ccc92,0xffeff47d,0x85845dd1,
    0x6fa87e4f,0xfe2ce6e0,0xa3014314,0x4e0811a1,0xf7537e82,0xbd3af235,0x2ad7d2bb,0xeb86d391
};
static const int MD5_S[64] = {
    7,12,17,22,7,12,17,22,7,12,17,22,7,12,17,22,
    5,9,14,20,5,9,14,20,5,9,14,20,5,9,14,20,
    4,11,16,23,4,11,16,23,4,11,16,23,4,11,16,23,
    6,10,15,21,6,10,15,21,6,10,15,21,6,10,15,21
};

static void md5_calc(const uint8_t* data, size_t len, uint8_t out[16]) {
    uint32_t a0 = 0x67452301u, b0 = 0xefcdab89u, c0 = 0x98badcfeu, d0 = 0x10325476u;
    size_t total = ((len + 8) / 64 + 1) * 64;
    uint8_t* msg = (uint8_t*)calloc(1, total);
    if (!msg) return;
    memcpy(msg, data, len);
    msg[len] = 0x80;
    uint64_t bits = (uint64_t)len * 8;
    for (int i = 0; i < 8; i++) msg[total - 8 + i] = (uint8_t)(bits >> (8 * i));

    for (size_t off = 0; off < total; off += 64) {
        uint32_t m[16];
        for (int i = 0; i < 16; i++)
            m[i] = (uint32_t)msg[off+i*4] | ((uint32_t)msg[off+i*4+1] << 8)
                 | ((uint32_t)msg[off+i*4+2] << 16) | ((uint32_t)msg[off+i*4+3] << 24);
        uint32_t A = a0, B = b0, C = c0, D = d0;
        for (int i = 0; i < 64; i++) {
            uint32_t f; int g;
            if (i < 16) { f = (B & C) | ((~B) & D); g = i; }
            else if (i < 32) { f = (D & B) | ((~D) & C); g = (5*i + 1) % 16; }
            else if (i < 48) { f = B ^ C ^ D; g = (3*i + 5) % 16; }
            else { f = C ^ (B | (~D)); g = (7*i) % 16; }
            uint32_t tmp = D;
            D = C; C = B;
            uint32_t x = A + f + MD5_K[i] + m[g];
            B = B + rol32(x, MD5_S[i]);
            A = tmp;
        }
        a0 += A; b0 += B; c0 += C; d0 += D;
    }
    free(msg);
    uint32_t h[4] = {a0, b0, c0, d0};
    for (int i = 0; i < 4; i++) {
        out[i*4] = (uint8_t)h[i]; out[i*4+1] = (uint8_t)(h[i] >> 8);
        out[i*4+2] = (uint8_t)(h[i] >> 16); out[i*4+3] = (uint8_t)(h[i] >> 24);
    }
}

// ==================== AES（128/256，ECB 块、CBC/PKCS7、GCM）====================
static uint8_t AES_S[256];
static uint8_t AES_SI[256];
static int AES_TABLES_READY = 0;

static uint8_t gf_mul(uint8_t a, uint8_t b) {
    uint8_t p = 0;
    for (int i = 0; i < 8; i++) {
        if (b & 1) p ^= a;
        uint8_t hi = a & 0x80;
        a <<= 1;
        if (hi) a ^= 0x1b;
        b >>= 1;
    }
    return p;
}

static void aes_init_tables(void) {
    if (AES_TABLES_READY) return;
    for (int x = 0; x < 256; x++) {
        uint8_t inv = 0;
        if (x != 0) {
            for (int y = 1; y < 256; y++) {
                if (gf_mul((uint8_t)x, (uint8_t)y) == 1) { inv = (uint8_t)y; break; }
            }
        }
        uint8_t b = inv;
        uint8_t s = b ^ (uint8_t)((b << 1) | (b >> 7)) ^ (uint8_t)((b << 2) | (b >> 6))
                     ^ (uint8_t)((b << 3) | (b >> 5)) ^ (uint8_t)((b << 4) | (b >> 4)) ^ 0x63;
        AES_S[x] = s;
    }
    for (int i = 0; i < 256; i++) AES_SI[AES_S[i]] = (uint8_t)i;
    AES_TABLES_READY = 1;
}

#define AES_NB 4
static int aes_expand(const uint8_t* key, int klen, uint8_t* rk) {
    aes_init_tables();
    if (klen != 16 && klen != 32) return 0;
    int nk = klen / 4;
    int nr = nk + 6;
    int total = AES_NB * (nr + 1) * 4;
    memcpy(rk, key, (size_t)klen);
    uint8_t temp[4];
    uint8_t rcon = 1;
    for (int i = klen; i < total; i += 4) {
        memcpy(temp, rk + i - 4, 4);
        if (i % klen == 0) {
            uint8_t t0 = temp[0];
            temp[0] = AES_S[temp[1]]; temp[1] = AES_S[temp[2]];
            temp[2] = AES_S[temp[3]]; temp[3] = AES_S[t0];
            temp[0] ^= rcon;
            rcon = gf_mul(rcon, 2);
        } else if (nk > 6 && (i % klen) == 16) {
            for (int j = 0; j < 4; j++) temp[j] = AES_S[temp[j]];
        }
        for (int j = 0; j < 4; j++) rk[i + j] = (uint8_t)(rk[i - klen + j] ^ temp[j]);
    }
    return nr;
}

static void aes_add_round_key(uint8_t* s, const uint8_t* rk, int round) {
    for (int i = 0; i < 16; i++) s[i] ^= rk[round * 16 + i];
}

static void aes_sub_bytes(uint8_t* s) { for (int i = 0; i < 16; i++) s[i] = AES_S[s[i]]; }
static void aes_inv_sub_bytes(uint8_t* s) { for (int i = 0; i < 16; i++) s[i] = AES_SI[s[i]]; }

static void aes_shift_rows(uint8_t* s) {
    uint8_t t[16];
    // state 是**列优先**：s[c*4 + r]
    for (int c = 0; c < 4; c++)
        for (int r = 0; r < 4; r++) t[c*4 + r] = s[((c + r) % 4) * 4 + r];
    memcpy(s, t, 16);
}

static void aes_inv_shift_rows(uint8_t* s) {
    uint8_t t[16];
    for (int c = 0; c < 4; c++)
        for (int r = 0; r < 4; r++) t[((c + r) % 4) * 4 + r] = s[c*4 + r];
    memcpy(s, t, 16);
}

static void aes_mix_columns(uint8_t* s) {
    for (int c = 0; c < 4; c++) {
        uint8_t a0 = s[c*4+0], a1 = s[c*4+1], a2 = s[c*4+2], a3 = s[c*4+3];
        s[c*4+0] = gf_mul(a0,2) ^ gf_mul(a1,3) ^ a2 ^ a3;
        s[c*4+1] = a0 ^ gf_mul(a1,2) ^ gf_mul(a2,3) ^ a3;
        s[c*4+2] = a0 ^ a1 ^ gf_mul(a2,2) ^ gf_mul(a3,3);
        s[c*4+3] = gf_mul(a0,3) ^ a1 ^ a2 ^ gf_mul(a3,2);
    }
}

static void aes_inv_mix_columns(uint8_t* s) {
    for (int c = 0; c < 4; c++) {
        uint8_t a0 = s[c*4+0], a1 = s[c*4+1], a2 = s[c*4+2], a3 = s[c*4+3];
        s[c*4+0] = gf_mul(a0,14) ^ gf_mul(a1,11) ^ gf_mul(a2,13) ^ gf_mul(a3,9);
        s[c*4+1] = gf_mul(a0,9) ^ gf_mul(a1,14) ^ gf_mul(a2,11) ^ gf_mul(a3,13);
        s[c*4+2] = gf_mul(a0,13) ^ gf_mul(a1,9) ^ gf_mul(a2,14) ^ gf_mul(a3,11);
        s[c*4+3] = gf_mul(a0,11) ^ gf_mul(a1,13) ^ gf_mul(a2,9) ^ gf_mul(a3,14);
    }
}

static void aes_encrypt_block_raw(const uint8_t* in, uint8_t* out, const uint8_t* rk, int nr) {
    uint8_t s[16];
    memcpy(s, in, 16);
    aes_add_round_key(s, rk, 0);
    for (int r = 1; r < nr; r++) {
        aes_sub_bytes(s); aes_shift_rows(s); aes_mix_columns(s); aes_add_round_key(s, rk, r);
    }
    aes_sub_bytes(s); aes_shift_rows(s); aes_add_round_key(s, rk, nr);
    memcpy(out, s, 16);
}

static void aes_decrypt_block_raw(const uint8_t* in, uint8_t* out, const uint8_t* rk, int nr) {
    uint8_t s[16];
    memcpy(s, in, 16);
    aes_add_round_key(s, rk, nr);
    for (int r = nr - 1; r >= 1; r--) {
        aes_inv_shift_rows(s); aes_inv_sub_bytes(s); aes_add_round_key(s, rk, r); aes_inv_mix_columns(s);
    }
    aes_inv_shift_rows(s); aes_inv_sub_bytes(s); aes_add_round_key(s, rk, 0);
    memcpy(out, s, 16);
}

// 128 位 GF 乘法（GHASH）：MSB-first，多项式 0xE1
static void gf128_mul(uint8_t* x, const uint8_t* h) {
    uint8_t z[16], v[16];
    memset(z, 0, 16);
    memcpy(v, h, 16);
    for (int i = 0; i < 128; i++) {
        if (x[i / 8] & (0x80 >> (i % 8))) {
            for (int j = 0; j < 16; j++) z[j] ^= v[j];
        }
        int lsb = v[15] & 1;
        for (int j = 15; j > 0; j--) v[j] = (uint8_t)((v[j] >> 1) | (v[j-1] << 7));
        v[0] >>= 1;
        if (lsb) v[0] ^= 0xE1;
    }
    memcpy(x, z, 16);
}

static void ghash(uint8_t* y, const uint8_t* h, const uint8_t* data, size_t len) {
    size_t off = 0;
    while (off < len) {
        uint8_t blk[16];
        memset(blk, 0, 16);
        size_t take = (len - off) < 16 ? (len - off) : 16;
        memcpy(blk, data + off, take);
        for (int j = 0; j < 16; j++) y[j] ^= blk[j];
        gf128_mul(y, h);
        off += 16;
    }
}

static void ghash_len_block(uint8_t* y, const uint8_t* h, uint64_t alen, uint64_t clen) {
    uint8_t blk[16];
    for (int i = 0; i < 8; i++) blk[i] = (uint8_t)(alen * 8 >> (8 * (7 - i)));
    for (int i = 0; i < 8; i++) blk[8+i] = (uint8_t)(clen * 8 >> (8 * (7 - i)));
    for (int j = 0; j < 16; j++) y[j] ^= blk[j];
    gf128_mul(y, h);
}

static void gcm_ctr_crypt(const uint8_t* rk, int nr, const uint8_t* j0,
                          const uint8_t* in, size_t n, uint8_t* out) {
    uint8_t ctr[16];
    memcpy(ctr, j0, 16);
    size_t off = 0;
    while (off < n) {
        for (int i = 15; i >= 12; i--) {          // inc32
            if (++ctr[i] != 0) break;
        }
        uint8_t ks[16];
        aes_encrypt_block_raw(ctr, ks, rk, nr);
        size_t take = (n - off) < 16 ? (n - off) : 16;
        for (size_t i = 0; i < take; i++) out[off + i] = in[off + i] ^ ks[i];
        off += take;
    }
}

static void gcm_j0(const uint8_t* h, const uint8_t* nonce, size_t nlen, uint8_t j0[16]) {
    if (nlen == 12) {
        memcpy(j0, nonce, 12);
        j0[12] = 0; j0[13] = 0; j0[14] = 0; j0[15] = 1;
        return;
    }
    uint8_t y[16];
    memset(y, 0, 16);
    ghash(y, h, nonce, nlen);
    ghash_len_block(y, h, 0, nlen);
    memcpy(j0, y, 16);
}

// ==================== TEA / XTEA / XXTEA ====================
static uint32_t rd_be32(const uint8_t* p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}
static uint32_t rd_le32(const uint8_t* p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static void wr_be32(uint8_t* p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24); p[1] = (uint8_t)(v >> 16); p[2] = (uint8_t)(v >> 8); p[3] = (uint8_t)v;
}
static void wr_le32(uint8_t* p, uint32_t v) {
    p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}

static void tea_enc(uint32_t* v0, uint32_t* v1, const uint32_t k[4]) {
    uint32_t sum = 0;
    for (int i = 0; i < 32; i++) {
        sum += 0x9E3779B9u;
        *v0 += (((*v1 << 4) + k[0]) ^ (*v1 + sum) ^ ((*v1 >> 5) + k[1]));
        *v1 += (((*v0 << 4) + k[2]) ^ (*v0 + sum) ^ ((*v0 >> 5) + k[3]));
    }
}
static void tea_dec(uint32_t* v0, uint32_t* v1, const uint32_t k[4]) {
    uint32_t sum = 0x9E3779B9u * 32;
    for (int i = 0; i < 32; i++) {
        *v1 -= (((*v0 << 4) + k[2]) ^ (*v0 + sum) ^ ((*v0 >> 5) + k[3]));
        *v0 -= (((*v1 << 4) + k[0]) ^ (*v1 + sum) ^ ((*v1 >> 5) + k[1]));
        sum -= 0x9E3779B9u;
    }
}
static void xtea_enc(uint32_t* v0, uint32_t* v1, const uint32_t k[4]) {
    uint32_t sum = 0;
    for (int i = 0; i < 32; i++) {
        *v0 += (((*v1 << 4) ^ (*v1 >> 5)) + *v1) ^ (sum + k[sum & 3]);
        sum += 0x9E3779B9u;
        *v1 += (((*v0 << 4) ^ (*v0 >> 5)) + *v0) ^ (sum + k[(sum >> 11) & 3]);
    }
}
static void xtea_dec(uint32_t* v0, uint32_t* v1, const uint32_t k[4]) {
    uint32_t sum = 0x9E3779B9u * 32;
    for (int i = 0; i < 32; i++) {
        *v1 -= (((*v0 << 4) ^ (*v0 >> 5)) + *v0) ^ (sum + k[(sum >> 11) & 3]);
        sum -= 0x9E3779B9u;
        *v0 -= (((*v1 << 4) ^ (*v1 >> 5)) + *v1) ^ (sum + k[sum & 3]);
    }
}

static uint32_t xxtea_mx(uint32_t z, uint32_t y, uint32_t sum, int p, int e, const uint32_t k[4]) {
    return (((z >> 5) ^ (y << 2)) + ((y >> 3) ^ (z << 4))) ^ ((sum ^ y) + (k[(p & 3) ^ e] ^ z));
}
static void xxtea_enc(uint32_t* v, int n, const uint32_t k[4]) {
    int rounds = 6 + 52 / n;
    uint32_t sum = 0, z = v[n - 1];
    for (int r = 0; r < rounds; r++) {
        sum += 0x9E3779B9u;
        int e = (int)((sum >> 2) & 3);
        int p = 0;
        for (; p < n - 1; p++) {
            uint32_t y = v[p + 1];
            v[p] += xxtea_mx(z, y, sum, p, e, k);
            z = v[p];
        }
        uint32_t y0 = v[0];
        v[n - 1] += xxtea_mx(z, y0, sum, n - 1, e, k);
        z = v[n - 1];
    }
}
static void xxtea_dec(uint32_t* v, int n, const uint32_t k[4]) {
    int rounds = 6 + 52 / n;
    uint32_t sum = 0x9E3779B9u * (uint32_t)rounds;
    uint32_t y = v[0];
    for (int r = 0; r < rounds; r++) {
        int e = (int)((sum >> 2) & 3);
        int p = n - 1;
        for (; p > 0; p--) {
            uint32_t z = v[p - 1];
            v[p] -= xxtea_mx(z, y, sum, p, e, k);
            y = v[p];
        }
        uint32_t zl = v[n - 1];
        v[0] -= xxtea_mx(zl, y, sum, 0, e, k);
        y = v[0];
        sum -= 0x9E3779B9u;
    }
}

// ==================== RC4 / RC5 / Speck / Vigenère ====================
static void rc4_calc(const uint8_t* key, size_t klen, const uint8_t* in, size_t n, uint8_t* out) {
    uint8_t s[256];
    for (int i = 0; i < 256; i++) s[i] = (uint8_t)i;
    int j = 0;
    for (int i = 0; i < 256; i++) {
        j = (j + s[i] + key[i % klen]) & 0xFF;
        uint8_t t = s[i]; s[i] = s[j]; s[j] = t;
    }
    int a = 0, b = 0;
    for (size_t i = 0; i < n; i++) {
        a = (a + 1) & 0xFF;
        b = (b + s[a]) & 0xFF;
        uint8_t t = s[a]; s[a] = s[b]; s[b] = t;
        out[i] = in[i] ^ s[(s[a] + s[b]) & 0xFF];
    }
}

static uint32_t rc5_rotl(uint32_t x, uint32_t n) {
    n &= 31;
    if (n == 0) return x;
    return (x << n) | (x >> (32 - n));
}

static void rc5_schedule(const uint32_t k[4], uint32_t s[26]) {
    s[0] = 0xB7E15163u;
    for (int i = 1; i < 26; i++) s[i] = s[i - 1] + 0x9E3779B9u;
    uint32_t l[4] = {k[0], k[1], k[2], k[3]};
    uint32_t A = 0, B = 0;
    int i = 0, j = 0;
    for (int step = 0; step < 78; step++) {
        A = s[i] = rc5_rotl(s[i] + A + B, 3);
        uint32_t ab = A + B;
        B = l[j] = rc5_rotl(l[j] + A + B, ab);
        i = (i + 1) % 26;
        j = (j + 1) % 4;
    }
}
static void rc5_enc(uint32_t* a, uint32_t* b, const uint32_t s[26]) {
    *a += s[0]; *b += s[1];
    for (int i = 1; i <= 12; i++) {
        *a = rc5_rotl(*a ^ *b, *b) + s[2*i];
        *b = rc5_rotl(*b ^ *a, *a) + s[2*i + 1];
    }
}
static void rc5_dec(uint32_t* a, uint32_t* b, const uint32_t s[26]) {
    for (int i = 12; i >= 1; i--) {
        *b = rc5_rotl(*b - s[2*i + 1], 32 - (*a & 31)) ^ *a;
        *a = rc5_rotl(*a - s[2*i], 32 - (*b & 31)) ^ *b;
    }
    *b -= s[1]; *a -= s[0];
}

static void speck_expand(const uint32_t key[4], uint32_t rk[27]) {
    uint32_t k[27];
    uint32_t l[32];                     // 需要到 l[28] ⇒ 留足
    memset(l, 0, sizeof(l));
    k[0] = key[0];
    l[0] = key[1]; l[1] = key[2]; l[2] = key[3];
    rk[0] = k[0];
    for (int i = 0; i < 26; i++) {      // T-1 次：l[i+3] / k[i+1]
        uint32_t li = ((k[i] + ror32(l[i], 8)) ^ (uint32_t)i);
        l[i + 3] = li;
        k[i + 1] = rol32(k[i], 3) ^ li;
        rk[i + 1] = k[i + 1];
    }
}
static void speck_enc(uint32_t* x, uint32_t* y, const uint32_t rk[27]) {
    for (int i = 0; i < 27; i++) {
        *x = ((ror32(*x, 8) + *y) ^ rk[i]);
        *y = rol32(*y, 3) ^ *x;
    }
}
static void speck_dec(uint32_t* x, uint32_t* y, const uint32_t rk[27]) {
    for (int i = 26; i >= 0; i--) {
        *y = ror32(*y ^ *x, 3);
        *x = rol32((*x ^ rk[i]) - *y, 8);
    }
}

// ==================== PBKDF2 / HKDF（复用上面的 HMAC）====================
static void pbkdf2_calc(int alg, const uint8_t* pw, size_t plen, const uint8_t* salt, size_t slen,
                        int iters, int dklen, uint8_t* out) {
    size_t hl = hash_len(alg);
    int blocks = (dklen + (int)hl - 1) / (int)hl;
    uint8_t* u = (uint8_t*)malloc(hl);
    uint8_t* t = (uint8_t*)malloc(hl);
    uint8_t* msg = (uint8_t*)malloc(slen + 4);
    if (!u || !t || !msg) { free(u); free(t); free(msg); return; }
    for (int i = 1; i <= blocks; i++) {
        memcpy(msg, salt, slen);
        msg[slen] = (uint8_t)(i >> 24); msg[slen+1] = (uint8_t)(i >> 16);
        msg[slen+2] = (uint8_t)(i >> 8); msg[slen+3] = (uint8_t)i;
        size_t olen = 0;
        hmac_calc(alg, pw, plen, msg, slen + 4, u, &olen);
        memcpy(t, u, hl);
        for (int j = 1; j < iters; j++) {
            hmac_calc(alg, pw, plen, u, hl, u, &olen);
            for (size_t k = 0; k < hl; k++) t[k] ^= u[k];
        }
        int off = (i - 1) * (int)hl;
        int n = (int)hl;
        if (off + n > dklen) n = dklen - off;
        memcpy(out + off, t, (size_t)n);
    }
    free(u); free(t); free(msg);
}

static void hkdf_calc(const uint8_t* salt, size_t slen, const uint8_t* ikm, size_t ilen,
                      const uint8_t* info, size_t inflen, int outlen, uint8_t* out) {
    uint8_t prk[32];
    size_t plen = 0;
    hmac_calc(2, salt, slen, ikm, ilen, prk, &plen);
    uint8_t t[32];
    size_t tlen = 0;
    int done = 0;
    uint8_t counter = 1;
    while (done < outlen) {
        uint8_t* msg = (uint8_t*)malloc(tlen + inflen + 1);
        if (!msg) return;
        memcpy(msg, t, tlen);
        memcpy(msg + tlen, info, inflen);
        msg[tlen + inflen] = counter;
        size_t olen = 0;
        hmac_calc(2, prk, plen, msg, tlen + inflen + 1, t, &olen);
        free(msg);
        tlen = olen;
        int n = outlen - done;
        if (n > (int)olen) n = (int)olen;
        memcpy(out + done, t, (size_t)n);
        done += n;
        counter++;
    }
}

// ==================== 系统随机 ====================
#if defined(_WIN32)
#include <windows.h>
#include <bcrypt.h>
EXPORT int cn_random(char* out, int n) {
    if (n <= 0) return 0;
    return BCryptGenRandom(NULL, (PUCHAR)out, (ULONG)n, BCRYPT_USE_SYSTEM_PREFERRED_RNG) == 0 ? n : -1;
}
#else
EXPORT int cn_random(char* out, int n) {
    FILE* f = fopen("/dev/urandom", "rb");
    if (!f) return -1;
    size_t got = fread(out, 1, (size_t)n, f);
    fclose(f);
    return got == (size_t)n ? n : -1;
}
#endif

// ==================== 导出：MD5 / AES / TEA 家族 / RC4 / RC5 / Speck / Vigenère / KDF ====

EXPORT int cn_md5(const char* in, int n, char* out) {
    md5_calc((const uint8_t*)in, (size_t)n, (uint8_t*)out);
    return 16;
}

EXPORT int cn_aes_encrypt_block(const char* key, int klen, const char* in, char* out) {
    uint8_t rk[240];
    int nr = aes_expand((const uint8_t*)key, klen, rk);
    if (!nr) return -1;
    aes_encrypt_block_raw((const uint8_t*)in, (uint8_t*)out, rk, nr);
    return 16;
}

EXPORT int cn_aes_decrypt_block(const char* key, int klen, const char* in, char* out) {
    uint8_t rk[240];
    int nr = aes_expand((const uint8_t*)key, klen, rk);
    if (!nr) return -1;
    aes_decrypt_block_raw((const uint8_t*)in, (uint8_t*)out, rk, nr);
    return 16;
}

// CBC + PKCS7：返回密文长度（n 向上取整到 16 的倍数）
EXPORT int cn_aes_cbc_encrypt(const char* key, int klen, const char* iv,
                              const char* data, int n, char* out) {
    uint8_t rk[240];
    int nr = aes_expand((const uint8_t*)key, klen, rk);
    if (!nr) return -1;
    int pad = 16 - (n % 16);
    int total = n + pad;
    uint8_t* buf = (uint8_t*)malloc((size_t)total);
    if (!buf) return -1;
    memcpy(buf, data, (size_t)n);
    for (int i = 0; i < pad; i++) buf[n + i] = (uint8_t)pad;

    uint8_t prev[16];
    memcpy(prev, iv, 16);
    for (int off = 0; off < total; off += 16) {
        uint8_t blk[16];
        for (int i = 0; i < 16; i++) blk[i] = buf[off + i] ^ prev[i];
        aes_encrypt_block_raw(blk, (uint8_t*)out + off, rk, nr);
        memcpy(prev, out + off, 16);
    }
    free(buf);
    return total;
}

EXPORT int cn_aes_cbc_decrypt(const char* key, int klen, const char* iv,
                              const char* data, int n, char* out) {
    if (n <= 0 || n % 16 != 0) return -1;
    uint8_t rk[240];
    int nr = aes_expand((const uint8_t*)key, klen, rk);
    if (!nr) return -1;
    uint8_t prev[16];
    memcpy(prev, iv, 16);
    for (int off = 0; off < n; off += 16) {
        uint8_t blk[16];
        aes_decrypt_block_raw((const uint8_t*)data + off, blk, rk, nr);
        for (int i = 0; i < 16; i++) out[off + i] = (char)(blk[i] ^ prev[i]);
        memcpy(prev, data + off, 16);
    }
    int pad = (uint8_t)out[n - 1];
    if (pad < 1 || pad > 16) return -1;
    return n - pad;
}

EXPORT int cn_aes_gcm_seal(const char* key, int klen, const char* nonce, int nlen,
                           const char* aad, int alen, const char* pt, int n, char* out) {
    uint8_t rk[240];
    int nr = aes_expand((const uint8_t*)key, klen, rk);
    if (!nr) return -1;

    uint8_t zero[16]; memset(zero, 0, 16);
    uint8_t h[16]; aes_encrypt_block_raw(zero, h, rk, nr);
    uint8_t j0[16]; gcm_j0(h, (const uint8_t*)nonce, (size_t)nlen, j0);

    gcm_ctr_crypt(rk, nr, j0, (const uint8_t*)pt, (size_t)n, (uint8_t*)out);

    uint8_t s[16]; memset(s, 0, 16);
    ghash(s, h, (const uint8_t*)aad, (size_t)alen);
    ghash(s, h, (const uint8_t*)out, (size_t)n);
    ghash_len_block(s, h, (uint64_t)alen, (uint64_t)n);

    uint8_t ej0[16]; aes_encrypt_block_raw(j0, ej0, rk, nr);
    for (int i = 0; i < 16; i++) out[n + i] = (char)(s[i] ^ ej0[i]);
    return n + 16;
}

EXPORT int cn_aes_gcm_open(const char* key, int klen, const char* nonce, int nlen,
                           const char* aad, int alen, const char* sealed, int n, char* out) {
    if (n < 16) return -1;
    int clen = n - 16;
    uint8_t rk[240];
    int nr = aes_expand((const uint8_t*)key, klen, rk);
    if (!nr) return -1;

    uint8_t zero[16]; memset(zero, 0, 16);
    uint8_t h[16]; aes_encrypt_block_raw(zero, h, rk, nr);
    uint8_t j0[16]; gcm_j0(h, (const uint8_t*)nonce, (size_t)nlen, j0);

    uint8_t s[16]; memset(s, 0, 16);
    ghash(s, h, (const uint8_t*)aad, (size_t)alen);
    ghash(s, h, (const uint8_t*)sealed, (size_t)clen);
    ghash_len_block(s, h, (uint64_t)alen, (uint64_t)clen);
    uint8_t ej0[16]; aes_encrypt_block_raw(j0, ej0, rk, nr);

    uint8_t diff = 0;
    for (int i = 0; i < 16; i++) diff |= (uint8_t)((s[i] ^ ej0[i]) ^ (uint8_t)sealed[clen + i]);
    if (diff) return -1;

    gcm_ctr_crypt(rk, nr, j0, (const uint8_t*)sealed, (size_t)clen, (uint8_t*)out);
    return clen;
}

// TEA / XTEA：ECB + PKCS7（8 字节块）
static int tea_like_ecb(int mode, const uint8_t* key, const uint8_t* data, int n, uint8_t* out) {
    uint32_t k[4];
    for (int i = 0; i < 4; i++) k[i] = rd_be32(key + i*4);
    if (mode == 0) {                                  // 加密：补 PKCS7
        int pad = 8 - (n % 8);
        int total = n + pad;
        for (int off = 0; off < total; off += 8) {
            uint8_t blk[8];
            for (int i = 0; i < 8; i++) blk[i] = (off + i < n) ? data[off + i] : (uint8_t)pad;
            uint32_t v0 = rd_be32(blk), v1 = rd_be32(blk + 4);
            tea_enc(&v0, &v1, k);
            wr_be32(out + off, v0); wr_be32(out + off + 4, v1);
        }
        return total;
    }
    if (n % 8 != 0 || n == 0) return -1;
    for (int off = 0; off < n; off += 8) {
        uint32_t v0 = rd_be32(data + off), v1 = rd_be32(data + off + 4);
        tea_dec(&v0, &v1, k);
        wr_be32(out + off, v0); wr_be32(out + off + 4, v1);
    }
    int pad = (uint8_t)out[n - 1];
    if (pad < 1 || pad > 8) return -1;
    return n - pad;
}

static int xtea_like_ecb(int mode, const uint8_t* key, const uint8_t* data, int n, uint8_t* out) {
    uint32_t k[4];
    for (int i = 0; i < 4; i++) k[i] = rd_be32(key + i*4);
    if (mode == 0) {
        int pad = 8 - (n % 8);
        int total = n + pad;
        for (int off = 0; off < total; off += 8) {
            uint8_t blk[8];
            for (int i = 0; i < 8; i++) blk[i] = (off + i < n) ? data[off + i] : (uint8_t)pad;
            uint32_t v0 = rd_be32(blk), v1 = rd_be32(blk + 4);
            xtea_enc(&v0, &v1, k);
            wr_be32(out + off, v0); wr_be32(out + off + 4, v1);
        }
        return total;
    }
    if (n % 8 != 0 || n == 0) return -1;
    for (int off = 0; off < n; off += 8) {
        uint32_t v0 = rd_be32(data + off), v1 = rd_be32(data + off + 4);
        xtea_dec(&v0, &v1, k);
        wr_be32(out + off, v0); wr_be32(out + off + 4, v1);
    }
    int pad = (uint8_t)out[n - 1];
    if (pad < 1 || pad > 8) return -1;
    return n - pad;
}

EXPORT int cn_tea_encrypt(const char* key, const char* data, int n, char* out) {
    return tea_like_ecb(0, (const uint8_t*)key, (const uint8_t*)data, n, (uint8_t*)out);
}
EXPORT int cn_tea_decrypt(const char* key, const char* data, int n, char* out) {
    return tea_like_ecb(1, (const uint8_t*)key, (const uint8_t*)data, n, (uint8_t*)out);
}
EXPORT int cn_xtea_encrypt(const char* key, const char* data, int n, char* out) {
    return xtea_like_ecb(0, (const uint8_t*)key, (const uint8_t*)data, n, (uint8_t*)out);
}
EXPORT int cn_xtea_decrypt(const char* key, const char* data, int n, char* out) {
    return xtea_like_ecb(1, (const uint8_t*)key, (const uint8_t*)data, n, (uint8_t*)out);
}

// XXTEA：整段字混合（n 必须是 4 的整数倍且 ≥ 8）
EXPORT int cn_xxtea_encrypt(const char* key, const char* data, int n, char* out) {
    if (n < 8 || n % 4 != 0) return -1;
    uint32_t k[4];
    for (int i = 0; i < 4; i++) k[i] = rd_be32((const uint8_t*)key + i*4);
    int words = n / 4;
    uint32_t* v = (uint32_t*)malloc(sizeof(uint32_t) * (size_t)words);
    if (!v) return -1;
    for (int i = 0; i < words; i++) v[i] = rd_be32((const uint8_t*)data + i*4);
    xxtea_enc(v, words, k);
    for (int i = 0; i < words; i++) wr_be32((uint8_t*)out + i*4, v[i]);
    free(v);
    return n;
}
EXPORT int cn_xxtea_decrypt(const char* key, const char* data, int n, char* out) {
    if (n < 8 || n % 4 != 0) return -1;
    uint32_t k[4];
    for (int i = 0; i < 4; i++) k[i] = rd_be32((const uint8_t*)key + i*4);
    int words = n / 4;
    uint32_t* v = (uint32_t*)malloc(sizeof(uint32_t) * (size_t)words);
    if (!v) return -1;
    for (int i = 0; i < words; i++) v[i] = rd_be32((const uint8_t*)data + i*4);
    xxtea_dec(v, words, k);
    for (int i = 0; i < words; i++) wr_be32((uint8_t*)out + i*4, v[i]);
    free(v);
    return n;
}

EXPORT int cn_rc4(const char* key, int klen, const char* data, int n, char* out) {
    if (klen <= 0) return -1;
    rc4_calc((const uint8_t*)key, (size_t)klen, (const uint8_t*)data, (size_t)n, (uint8_t*)out);
    return n;
}

static int rc5_like_ecb(int mode, const uint8_t* key, const uint8_t* data, int n, uint8_t* out) {
    uint32_t k[4], s[26];
    for (int i = 0; i < 4; i++) k[i] = rd_be32(key + i*4);
    rc5_schedule(k, s);
    if (mode == 0) {
        int pad = 8 - (n % 8);
        int total = n + pad;
        for (int off = 0; off < total; off += 8) {
            uint8_t blk[8];
            for (int i = 0; i < 8; i++) blk[i] = (off + i < n) ? data[off + i] : (uint8_t)pad;
            uint32_t a = rd_be32(blk), b = rd_be32(blk + 4);
            rc5_enc(&a, &b, s);
            wr_be32(out + off, a); wr_be32(out + off + 4, b);
        }
        return total;
    }
    if (n % 8 != 0 || n == 0) return -1;
    for (int off = 0; off < n; off += 8) {
        uint32_t a = rd_be32(data + off), b = rd_be32(data + off + 4);
        rc5_dec(&a, &b, s);
        wr_be32(out + off, a); wr_be32(out + off + 4, b);
    }
    int pad = (uint8_t)out[n - 1];
    if (pad < 1 || pad > 8) return -1;
    return n - pad;
}

EXPORT int cn_rc5_encrypt(const char* key, const char* data, int n, char* out) {
    return rc5_like_ecb(0, (const uint8_t*)key, (const uint8_t*)data, n, (uint8_t*)out);
}
EXPORT int cn_rc5_decrypt(const char* key, const char* data, int n, char* out) {
    return rc5_like_ecb(1, (const uint8_t*)key, (const uint8_t*)data, n, (uint8_t*)out);
}

EXPORT int cn_speck_encrypt(const char* key, const char* data, int n, char* out) {
    if (n != 8) return -1;
    uint32_t k[4], rk[27];
    for (int i = 0; i < 4; i++) k[i] = rd_le32((const uint8_t*)key + i*4);
    speck_expand(k, rk);
    uint32_t x = rd_le32((const uint8_t*)data), y = rd_le32((const uint8_t*)data + 4);
    speck_enc(&x, &y, rk);
    wr_le32((uint8_t*)out, x); wr_le32((uint8_t*)out + 4, y);
    return 8;
}
EXPORT int cn_speck_decrypt(const char* key, const char* data, int n, char* out) {
    if (n != 8) return -1;
    uint32_t k[4], rk[27];
    for (int i = 0; i < 4; i++) k[i] = rd_le32((const uint8_t*)key + i*4);
    speck_expand(k, rk);
    uint32_t x = rd_le32((const uint8_t*)data), y = rd_le32((const uint8_t*)data + 4);
    speck_dec(&x, &y, rk);
    wr_le32((uint8_t*)out, x); wr_le32((uint8_t*)out + 4, y);
    return 8;
}

// Vigenère：只处理 ASCII 字母，非字母原样；dir=1 加密，-1 解密
EXPORT int cn_vigenere(const char* key, int klen, const char* text, int n, char* out, int dir) {
    int shifts[256];
    int kn = 0;
    for (int i = 0; i < klen; i++) {
        int c = key[i] | 32;
        if (c >= 'a' && c <= 'z') shifts[kn++] = c - 'a';
    }
    if (kn == 0) return -1;
    int ki = 0;
    for (int i = 0; i < n; i++) {
        int b = (uint8_t)text[i];
        int lower = b | 32;
        if (lower >= 'a' && lower <= 'z') {
            int base = (b >= 'A' && b <= 'Z') ? 'A' : 'a';
            int off = (b - base + dir * shifts[ki % kn]) % 26;
            if (off < 0) off += 26;
            out[i] = (char)(base + off);
            ki++;
        } else {
            out[i] = (char)b;
        }
    }
    return n;
}

// PBKDF2：alg 1=sha1 2=sha256
EXPORT int cn_pbkdf2(int alg, const char* pw, int plen, const char* salt, int slen,
                     int iters, int dklen, char* out) {
    if (iters < 1 || dklen < 1) return -1;
    pbkdf2_calc(alg, (const uint8_t*)pw, (size_t)plen, (const uint8_t*)salt, (size_t)slen,
                iters, dklen, (uint8_t*)out);
    return dklen;
}

EXPORT int cn_hkdf(const char* salt, int slen, const char* ikm, int ilen,
                   const char* info, int inflen, int outlen, char* out) {
    if (outlen < 1) return -1;
    hkdf_calc((const uint8_t*)salt, (size_t)slen, (const uint8_t*)ikm, (size_t)ilen,
              (const uint8_t*)info, (size_t)inflen, outlen, (uint8_t*)out);
    return outlen;
}

// ==================== 块级 / 辅助导出（Leno 侧 block API 直接映射）====================
EXPORT int cn_chacha20_block(const char* key, const char* nonce, int counter, char* out) {
    chacha_block((const uint8_t*)key, (const uint8_t*)nonce, (uint32_t)counter, (uint8_t*)out);
    return 64;
}

EXPORT int cn_aes_gcm_tag(const char* key, int klen, const char* nonce, int nlen,
                          const char* aad, int alen, const char* ct, int n, char* out) {
    uint8_t rk[240];
    int nr = aes_expand((const uint8_t*)key, klen, rk);
    if (!nr) return -1;
    uint8_t zero[16]; memset(zero, 0, 16);
    uint8_t h[16]; aes_encrypt_block_raw(zero, h, rk, nr);
    uint8_t j0[16]; gcm_j0(h, (const uint8_t*)nonce, (size_t)nlen, j0);
    uint8_t s[16]; memset(s, 0, 16);
    ghash(s, h, (const uint8_t*)aad, (size_t)alen);
    ghash(s, h, (const uint8_t*)ct, (size_t)n);
    ghash_len_block(s, h, (uint64_t)alen, (uint64_t)n);
    uint8_t ej0[16]; aes_encrypt_block_raw(j0, ej0, rk, nr);
    for (int i = 0; i < 16; i++) out[i] = (char)(s[i] ^ ej0[i]);
    return 16;
}

// enc=1 加密 / 0 解密；key 为 16 字节（4 个 BE 字），in 为 8 字节块
EXPORT int cn_tea_block(int enc, const char* key, const char* in, char* out) {
    uint32_t k[4];
    for (int i = 0; i < 4; i++) k[i] = rd_be32((const uint8_t*)key + i*4);
    uint32_t v0 = rd_be32((const uint8_t*)in), v1 = rd_be32((const uint8_t*)in + 4);
    if (enc) tea_enc(&v0, &v1, k); else tea_dec(&v0, &v1, k);
    wr_be32((uint8_t*)out, v0); wr_be32((uint8_t*)out + 4, v1);
    return 8;
}

EXPORT int cn_xtea_block(int enc, const char* key, const char* in, char* out) {
    uint32_t k[4];
    for (int i = 0; i < 4; i++) k[i] = rd_be32((const uint8_t*)key + i*4);
    uint32_t v0 = rd_be32((const uint8_t*)in), v1 = rd_be32((const uint8_t*)in + 4);
    if (enc) xtea_enc(&v0, &v1, k); else xtea_dec(&v0, &v1, k);
    wr_be32((uint8_t*)out, v0); wr_be32((uint8_t*)out + 4, v1);
    return 8;
}

EXPORT int cn_rc5_block(int enc, const char* key, const char* in, char* out) {
    uint32_t k[4], s[26];
    for (int i = 0; i < 4; i++) k[i] = rd_be32((const uint8_t*)key + i*4);
    rc5_schedule(k, s);
    uint32_t a = rd_be32((const uint8_t*)in), b = rd_be32((const uint8_t*)in + 4);
    if (enc) rc5_enc(&a, &b, s); else rc5_dec(&a, &b, s);
    wr_be32((uint8_t*)out, a); wr_be32((uint8_t*)out + 4, b);
    return 8;
}

// 26 个轮密钥，按小端 4 字节写（Leno 侧按 int 读，与端序无关，只是搬运）
EXPORT int cn_rc5_schedule(const char* key, char* out) {
    uint32_t k[4], s[26];
    for (int i = 0; i < 4; i++) k[i] = rd_be32((const uint8_t*)key + i*4);
    rc5_schedule(k, s);
    for (int i = 0; i < 26; i++) wr_le32((uint8_t*)out + i*4, s[i]);
    return 104;
}

EXPORT int cn_speck_schedule(const char* key, char* out) {
    uint32_t k[4], rk[27];
    for (int i = 0; i < 4; i++) k[i] = rd_le32((const uint8_t*)key + i*4);
    speck_expand(k, rk);
    for (int i = 0; i < 27; i++) wr_le32((uint8_t*)out + i*4, rk[i]);
    return 108;
}

EXPORT int cn_speck_block(int enc, const char* rk_bytes, const char* in, char* out) {
    uint32_t rk[27];
    for (int i = 0; i < 27; i++) rk[i] = rd_le32((const uint8_t*)rk_bytes + i*4);
    uint32_t x = rd_le32((const uint8_t*)in), y = rd_le32((const uint8_t*)in + 4);
    if (enc) speck_enc(&x, &y, rk); else speck_dec(&x, &y, rk);
    wr_le32((uint8_t*)out, x); wr_le32((uint8_t*)out + 4, y);
    return 8;
}
