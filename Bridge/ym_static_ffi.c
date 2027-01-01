// ym_static_ffi.c — Static FFI symbol resolver & Darwin ARM64 libcurl wrappers for iOS.
// Avoids dlopen/dlsym of unsigned .dylib files and avoids variadic/W^X callback traps.

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <iconv.h>
#include <curl/curl.h>

// Global CA bundle path set by Swift on launch (inside app bundle).
static char g_ym_ca_bundle[1024] = {0};

void ym_static_set_ca_bundle(const char* path) {
    if (!path) {
        g_ym_ca_bundle[0] = '\0';
        return;
    }
    strncpy(g_ym_ca_bundle, path, sizeof(g_ym_ca_bundle) - 1);
    g_ym_ca_bundle[sizeof(g_ym_ca_bundle) - 1] = '\0';
}

// ---------- Darwin ARM64 fixed-signature curl wrappers ----------
// Matches LenoWeb/native/macos/curl_variadic_wrappers.c & callback_wx_workarounds.c

int l3_curl_setopt_long(void* h, int o, long v) {
    return h ? (int)curl_easy_setopt((CURL*)h, (CURLoption)o, v) : -1;
}

int l3_curl_setopt_str(void* h, int o, const char* v) {
    return h ? (int)curl_easy_setopt((CURL*)h, (CURLoption)o, v) : -1;
}

int l3_curl_setopt_ptr(void* h, int o, void* v) {
    return h ? (int)curl_easy_setopt((CURL*)h, (CURLoption)o, v) : -1;
}

int l3_curl_setopt_double(void* h, int o, double v) {
    return h ? (int)curl_easy_setopt((CURL*)h, (CURLoption)o, v) : -1;
}

int l3_curl_getinfo_ptr(void* h, int o, void* v) {
    return h ? (int)curl_easy_getinfo((CURL*)h, (CURLINFO)o, v) : -1;
}

static _Thread_local char* g_body = NULL;
static _Thread_local size_t g_body_len = 0, g_body_cap = 0;
static _Thread_local char* g_hdr = NULL;
static _Thread_local size_t g_hdr_len = 0, g_hdr_cap = 0;

// Diagnostic state for last curl request (guarded lazily / atomic-safe single bridge queue)
static int g_last_curl_rc = -999;
static long g_last_http_code = 0;
static size_t g_last_resp_bytes = 0;
static char g_last_curl_err[160] = {0};
static char g_last_eff_url[256] = {0};
static char g_diag_buf[512] = {0};

void ym_static_reset_diag(void) {
    g_last_curl_rc = -999;
    g_last_http_code = 0;
    g_last_resp_bytes = 0;
    g_last_curl_err[0] = '\0';
    g_last_eff_url[0] = '\0';
    g_diag_buf[0] = '\0';
}

const char* ym_static_last_diag(void) {
    if (g_last_curl_rc == -999) {
        return "尚未发起网络请求";
    }
    snprintf(g_diag_buf, sizeof(g_diag_buf),
             "curl=%d(%s) http=%ld bytes=%zu url=%.120s",
             g_last_curl_rc,
             g_last_curl_err[0] ? g_last_curl_err : "ok",
             g_last_http_code,
             g_last_resp_bytes,
             g_last_eff_url);
    return g_diag_buf;
}

static void record_curl_diag(CURL* eh, CURLcode rc, size_t body_len) {
    g_last_curl_rc = (int)rc;
    g_last_resp_bytes = body_len;
    const char* em = curl_easy_strerror(rc);
    strncpy(g_last_curl_err, em ? em : "", sizeof(g_last_curl_err) - 1);
    g_last_curl_err[sizeof(g_last_curl_err) - 1] = '\0';
    long code = 0;
    if (curl_easy_getinfo(eh, CURLINFO_RESPONSE_CODE, &code) == CURLE_OK) {
        g_last_http_code = code;
    } else {
        g_last_http_code = 0;
    }
    char* eff = NULL;
    if (curl_easy_getinfo(eh, CURLINFO_EFFECTIVE_URL, &eff) == CURLE_OK && eff) {
        strncpy(g_last_eff_url, eff, sizeof(g_last_eff_url) - 1);
        g_last_eff_url[sizeof(g_last_eff_url) - 1] = '\0';
    }
}

static size_t ym_append(char** buf, size_t* len, size_t* cap, const char* data, size_t n) {
    if (*len + n + 1 > *cap) {
        size_t nc = *cap ? *cap * 2 : 65536;
        while (nc < *len + n + 1) nc *= 2;
        char* p = (char*)realloc(*buf, nc);
        if (!p) return 0;
        *buf = p;
        *cap = nc;
    }
    memcpy(*buf + *len, data, n);
    *len += n;
    (*buf)[*len] = '\0';
    return n;
}

static size_t ym_write_cb(char* ptr, size_t size, size_t nmemb, void* ud) {
    (void)ud;
    return ym_append(&g_body, &g_body_len, &g_body_cap, ptr, size * nmemb);
}

static size_t ym_hdr_cb(char* ptr, size_t size, size_t nmemb, void* ud) {
    (void)ud;
    return ym_append(&g_hdr, &g_hdr_len, &g_hdr_cap, ptr, size * nmemb);
}

int l3_curl_perform_collect(void* h) {
    if (!h) return -1;
    CURL* eh = (CURL*)h;
    g_body_len = 0;
    if (g_body) g_body[0] = '\0';
    g_hdr_len = 0;
    if (g_hdr) g_hdr[0] = '\0';

    if (g_ym_ca_bundle[0] != '\0') {
        curl_easy_setopt(eh, CURLOPT_CAINFO, g_ym_ca_bundle);
    }
    curl_easy_setopt(eh, CURLOPT_WRITEFUNCTION, ym_write_cb);
    curl_easy_setopt(eh, CURLOPT_HEADERFUNCTION, ym_hdr_cb);
    curl_easy_setopt(eh, CURLOPT_WRITEDATA, NULL);
    curl_easy_setopt(eh, CURLOPT_HEADERDATA, NULL);
    CURLcode rc = curl_easy_perform(eh);
    record_curl_diag(eh, rc, g_body_len);
    return (int)rc;
}

int l3_curl_last_body(char* out, int cap) {
    if (!g_body || !out || cap <= 0) return 0;
    size_t max_copy = (size_t)(cap - 1);
    size_t n = g_body_len < max_copy ? g_body_len : max_copy;
    memcpy(out, g_body, n);
    out[n] = '\0';
    return (int)g_body_len;
}

int l3_curl_last_headers(char* out, int cap) {
    if (!g_hdr || !out || cap <= 0) return 0;
    size_t max_copy = (size_t)(cap - 1);
    size_t n = g_hdr_len < max_copy ? g_hdr_len : max_copy;
    memcpy(out, g_hdr, n);
    out[n] = '\0';
    return (int)g_hdr_len;
}

// Wrap curl_easy_perform too in case anything calls it directly without collect.
static CURLcode ym_curl_easy_perform(CURL* eh) {
    if (eh && g_ym_ca_bundle[0] != '\0') {
        curl_easy_setopt(eh, CURLOPT_CAINFO, g_ym_ca_bundle);
    }
    CURLcode rc = curl_easy_perform(eh);
    if (eh) record_curl_diag(eh, rc, g_body_len);
    return rc;
}

// ---------- External declarations for crypto_native.c & zlib_dll.c ----------
extern int cn_version(void);
extern int cn_sha1(const char*, int, char*);
extern int cn_sha256(const char*, int, char*);
extern int cn_sha512(const char*, int, char*);
extern int cn_hmac(int, const char*, int, const char*, int, char*);
extern int cn_chacha20(const char*, const char*, int, const char*, int, char*);
extern int cn_poly1305(const char*, const char*, int, char*);
extern int cn_aead_seal(const char*, const char*, const char*, int, const char*, int, char*, char*);
extern int cn_aead_open(const char*, const char*, const char*, int, const char*, int, const char*, char*);
extern int cn_random(char*, int);
extern int cn_md5(const char*, int, char*);
extern int cn_aes_encrypt_block(const char*, int, const char*, char*);
extern int cn_aes_decrypt_block(const char*, int, const char*, char*);
extern int cn_aes_cbc_encrypt(const char*, int, const char*, const char*, int, char*);
extern int cn_aes_cbc_decrypt(const char*, int, const char*, const char*, int, char*);
extern int cn_aes_gcm_seal(const char*, int, const char*, int, const char*, int, const char*, int, char*, char*);
extern int cn_aes_gcm_open(const char*, int, const char*, int, const char*, int, const char*, int, const char*, char*);
extern int cn_tea_encrypt(const char*, const char*, int, char*);
extern int cn_tea_decrypt(const char*, const char*, int, char*);
extern int cn_xtea_encrypt(const char*, const char*, int, char*);
extern int cn_xtea_decrypt(const char*, const char*, int, char*);
extern int cn_xxtea_encrypt(const char*, const char*, int, char*);
extern int cn_xxtea_decrypt(const char*, const char*, int, char*);
extern int cn_rc4(const char*, int, const char*, int, char*);
extern int cn_rc5_encrypt(const char*, const char*, int, char*);
extern int cn_rc5_decrypt(const char*, const char*, int, char*);
extern int cn_speck_encrypt(const char*, const char*, int, char*);
extern int cn_speck_decrypt(const char*, const char*, int, char*);
extern int cn_vigenere(const char*, int, const char*, int, char*, int);
extern int cn_pbkdf2(int, const char*, int, const char*, int, int, int, char*);
extern int cn_hkdf(const char*, int, const char*, int, const char*, int, int, char*);
extern int cn_chacha20_block(const char*, const char*, int, char*);
extern int cn_aes_gcm_tag(const char*, int, const char*, int, const char*, int, const char*, int, char*);
extern int cn_tea_block(int, const char*, const char*, char*);
extern int cn_xtea_block(int, const char*, const char*, char*);
extern int cn_rc5_block(int, const char*, const char*, char*);
extern int cn_rc5_schedule(const char*, char*);
extern int cn_speck_schedule(const char*, char*);
extern int cn_speck_block(int, const char*, const char*, char*);

extern int zl_version(void);
extern int zl_bound(int);
extern int zl_compress(int, int, const char*, int, char*, int);
extern int zl_decompress(int, const char*, int, char*, int);
extern unsigned int zl_crc32(unsigned int, const char*, int);

typedef struct {
    const char* name;
    void* addr;
} SymEntry;

static const SymEntry kStaticSyms[] = {
    // Darwin ARM64 curl wrappers
    {"l3_curl_setopt_long",      (void*)l3_curl_setopt_long},
    {"l3_curl_setopt_str",       (void*)l3_curl_setopt_str},
    {"l3_curl_setopt_ptr",       (void*)l3_curl_setopt_ptr},
    {"l3_curl_setopt_double",    (void*)l3_curl_setopt_double},
    {"l3_curl_getinfo_ptr",      (void*)l3_curl_getinfo_ptr},
    {"l3_curl_perform_collect",  (void*)l3_curl_perform_collect},
    {"l3_curl_last_body",        (void*)l3_curl_last_body},
    {"l3_curl_last_headers",     (void*)l3_curl_last_headers},

    // libcurl core symbols
    {"curl_global_init",         (void*)curl_global_init},
    {"curl_global_cleanup",      (void*)curl_global_cleanup},
    {"curl_version",             (void*)curl_version},
    {"curl_version_info",        (void*)curl_version_info},
    {"curl_easy_init",           (void*)curl_easy_init},
    {"curl_easy_cleanup",        (void*)curl_easy_cleanup},
    {"curl_easy_reset",          (void*)curl_easy_reset},
    {"curl_easy_setopt",         (void*)curl_easy_setopt},
    {"curl_easy_getinfo",        (void*)curl_easy_getinfo},
    {"curl_easy_perform",        (void*)ym_curl_easy_perform},
    {"curl_easy_strerror",       (void*)curl_easy_strerror},
    {"curl_easy_escape",         (void*)curl_easy_escape},
    {"curl_easy_unescape",       (void*)curl_easy_unescape},
    {"curl_free",                (void*)curl_free},
    {"curl_slist_append",        (void*)curl_slist_append},
    {"curl_slist_free_all",      (void*)curl_slist_free_all},
    {"curl_mime_init",           (void*)curl_mime_init},
    {"curl_mime_free",           (void*)curl_mime_free},
    {"curl_mime_addpart",        (void*)curl_mime_addpart},
    {"curl_mime_name",           (void*)curl_mime_name},
    {"curl_mime_data",           (void*)curl_mime_data},
    {"curl_mime_filedata",       (void*)curl_mime_filedata},
    {"curl_mime_filename",       (void*)curl_mime_filename},
    {"curl_mime_type",           (void*)curl_mime_type},
    {"curl_multi_init",          (void*)curl_multi_init},
    {"curl_multi_cleanup",       (void*)curl_multi_cleanup},
    {"curl_multi_add_handle",    (void*)curl_multi_add_handle},
    {"curl_multi_remove_handle", (void*)curl_multi_remove_handle},
    {"curl_multi_perform",       (void*)curl_multi_perform},
    {"curl_multi_wait",          (void*)curl_multi_wait},
    {"curl_multi_info_read",     (void*)curl_multi_info_read},
    {"curl_multi_strerror",      (void*)curl_multi_strerror},

    // crypto_native
    {"cn_version",               (void*)cn_version},
    {"cn_sha1",                  (void*)cn_sha1},
    {"cn_sha256",                (void*)cn_sha256},
    {"cn_sha512",                (void*)cn_sha512},
    {"cn_hmac",                  (void*)cn_hmac},
    {"cn_chacha20",              (void*)cn_chacha20},
    {"cn_poly1305",              (void*)cn_poly1305},
    {"cn_aead_seal",             (void*)cn_aead_seal},
    {"cn_aead_open",             (void*)cn_aead_open},
    {"cn_random",                (void*)cn_random},
    {"cn_md5",                   (void*)cn_md5},
    {"cn_aes_encrypt_block",     (void*)cn_aes_encrypt_block},
    {"cn_aes_decrypt_block",     (void*)cn_aes_decrypt_block},
    {"cn_aes_cbc_encrypt",       (void*)cn_aes_cbc_encrypt},
    {"cn_aes_cbc_decrypt",       (void*)cn_aes_cbc_decrypt},
    {"cn_aes_gcm_seal",          (void*)cn_aes_gcm_seal},
    {"cn_aes_gcm_open",          (void*)cn_aes_gcm_open},
    {"cn_tea_encrypt",           (void*)cn_tea_encrypt},
    {"cn_tea_decrypt",           (void*)cn_tea_decrypt},
    {"cn_xtea_encrypt",          (void*)cn_xtea_encrypt},
    {"cn_xtea_decrypt",          (void*)cn_xtea_decrypt},
    {"cn_xxtea_encrypt",         (void*)cn_xxtea_encrypt},
    {"cn_xxtea_decrypt",         (void*)cn_xxtea_decrypt},
    {"cn_rc4",                   (void*)cn_rc4},
    {"cn_rc5_encrypt",           (void*)cn_rc5_encrypt},
    {"cn_rc5_decrypt",           (void*)cn_rc5_decrypt},
    {"cn_speck_encrypt",         (void*)cn_speck_encrypt},
    {"cn_speck_decrypt",         (void*)cn_speck_decrypt},
    {"cn_vigenere",              (void*)cn_vigenere},
    {"cn_pbkdf2",                (void*)cn_pbkdf2},
    {"cn_hkdf",                  (void*)cn_hkdf},
    {"cn_chacha20_block",        (void*)cn_chacha20_block},
    {"cn_aes_gcm_tag",           (void*)cn_aes_gcm_tag},
    {"cn_tea_block",             (void*)cn_tea_block},
    {"cn_xtea_block",            (void*)cn_xtea_block},
    {"cn_rc5_block",             (void*)cn_rc5_block},
    {"cn_rc5_schedule",          (void*)cn_rc5_schedule},
    {"cn_speck_schedule",        (void*)cn_speck_schedule},
    {"cn_speck_block",           (void*)cn_speck_block},

    // zlib_native
    {"zl_version",               (void*)zl_version},
    {"zl_bound",                 (void*)zl_bound},
    {"zl_compress",              (void*)zl_compress},
    {"zl_decompress",            (void*)zl_decompress},
    {"zl_crc32",                 (void*)zl_crc32},

    // libiconv (iOS system library)
    {"iconv_open",               (void*)iconv_open},
    {"iconv",                    (void*)iconv},
    {"iconv_close",              (void*)iconv_close},

    {NULL, NULL}
};

void* ym_static_ffi_load(const char* path) {
    if (!path) return NULL;
    if (strstr(path, "curl") ||
        strstr(path, "sdl3_native") ||
        strstr(path, "crypto_native") ||
        strstr(path, "zlib_native") ||
        strstr(path, "iconv")) {
        return (void*)(uintptr_t)0x1;
    }
    return NULL;
}

void* ym_static_ffi_dlsym(const char* name) {
    if (!name) return NULL;
    for (int i = 0; kStaticSyms[i].name != NULL; i++) {
        if (strcmp(kStaticSyms[i].name, name) == 0) {
            return kStaticSyms[i].addr;
        }
    }
    return NULL;
}
