// ym_leno_bridge.c — Embedded LenoLang VM host for Y M (iOS / iPadOS).
// Decrypts LenoMusicSources `plugins/sources.bin` (LMSRC001 + IV + AES-128-CBC),
// loads the `.lenm` bundle in-process, and exposes clean JSON/C calls to SwiftUI.

#include "YMBridge.h"
#include "include/leno_vm.h"
#include "include/leno_vm_runtime.h"
#include "include/leno_serialize.h"
#include "include/leno_value.h"
#include "include/native.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>

extern void ym_static_set_ca_bundle(const char* path);
extern void ym_static_reset_diag(void);
extern const char* ym_static_last_diag(void);
extern int cn_aes_cbc_decrypt(const char* key, int klen, const char* iv,
                              const char* in, int n, char* out);

// Globals required by LenoLang core dirs.c / sys.c (originally defined in vm_main.c)
int g_argc = 1;
static char* g_ym_argv[] = { (char*)"YM", NULL };
char** g_argv = g_ym_argv;
int g_packaged_mode = 1;

// Compile-time import resolver stubs (precompiled .lenm bundles are self-contained)
void package_set_importer_dir(const char* file_path) { (void)file_path; }
int package_resolve_import_spec(const char* spec, char* out_path, int out_len) {
    (void)spec;
    if (out_path && out_len > 0) out_path[0] = '\0';
    return -1;
}

extern VM vm;
extern _Thread_local VM* current_exec_vm;

static const char kMagic[8] = { 'L', 'M', 'S', 'R', 'C', '0', '0', '1' };
static const char kKey[16]  = {
    76, 101, 110, 111, 77, 117, 115, 105,
    99, 83, 114, 99, 49, 50, 51, 52
}; // "LenoMusicSrc1234" (client-embedded key from LenoMusic plugin_provider.leno)

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static int g_vm_booted = 0;
static ObjModule* g_mod = NULL;
static ObjAtomic* g_cancel = NULL;
static Value g_mod_root;
static Value g_cancel_root;
static char g_last_err[512] = {0};

static void bind_vm_thread(void) {
    current_exec_vm = &vm;
}

// ============================================================================
// Single dedicated VM OS thread (8 MB stack).
// LenoLang's MethodTables (Atomic/String/Array/Dict/Struct/Number/...) and
// libcurl's collect buffers are THREAD_LOCAL. Running every VM operation on
// one persistent OS thread guarantees 100% consistent TLS state (GCD worker
// queues may hop between OS threads between calls).
// ============================================================================
typedef void (*YMJobFn)(void* ctx);

typedef struct {
    YMJobFn fn;
    void* ctx;
    int done;
    pthread_mutex_t mu;
    pthread_cond_t cv;
} YMJob;

static pthread_once_t g_vm_thread_once = PTHREAD_ONCE_INIT;
static pthread_t g_vm_thread;
static pthread_mutex_t g_q_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_q_cv = PTHREAD_COND_INITIALIZER;
static YMJob* g_q_head = NULL;

static void* ym_vm_thread_main(void* arg) {
    (void)arg;
    for (;;) {
        pthread_mutex_lock(&g_q_mu);
        while (!g_q_head) {
            pthread_cond_wait(&g_q_cv, &g_q_mu);
        }
        YMJob* job = g_q_head;
        g_q_head = NULL;
        pthread_mutex_unlock(&g_q_mu);

        if (job && job->fn) {
            job->fn(job->ctx);
        }
        if (job) {
            pthread_mutex_lock(&job->mu);
            job->done = 1;
            pthread_cond_signal(&job->cv);
            pthread_mutex_unlock(&job->mu);
        }
    }
    return NULL;
}

static void ym_start_vm_thread(void) {
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 8 * 1024 * 1024);
    pthread_create(&g_vm_thread, &attr, ym_vm_thread_main, NULL);
    pthread_attr_destroy(&attr);
}

static void ym_run_on_vm_thread(YMJobFn fn, void* ctx) {
    pthread_once(&g_vm_thread_once, ym_start_vm_thread);
    if (pthread_equal(pthread_self(), g_vm_thread)) {
        fn(ctx);
        return;
    }
    YMJob job;
    job.fn = fn;
    job.ctx = ctx;
    job.done = 0;
    pthread_mutex_init(&job.mu, NULL);
    pthread_cond_init(&job.cv, NULL);

    // Serialize callers onto the single VM thread (one job in flight at a time).
    pthread_mutex_lock(&g_lock);
    pthread_mutex_lock(&g_q_mu);
    g_q_head = &job;
    pthread_cond_signal(&g_q_cv);
    pthread_mutex_unlock(&g_q_mu);

    pthread_mutex_lock(&job.mu);
    while (!job.done) {
        pthread_cond_wait(&job.cv, &job.mu);
    }
    pthread_mutex_unlock(&job.mu);
    pthread_mutex_unlock(&g_lock);

    pthread_mutex_destroy(&job.mu);
    pthread_cond_destroy(&job.cv);
}

static void set_err(const char* msg) {
    if (!msg) msg = "unknown error";
    strncpy(g_last_err, msg, sizeof(g_last_err) - 1);
    g_last_err[sizeof(g_last_err) - 1] = '\0';
}

static char* dup_str(const char* s) {
    if (!s) s = "";
    size_t n = strlen(s);
    char* out = (char*)malloc(n + 1);
    if (!out) return NULL;
    memcpy(out, s, n + 1);
    return out;
}

// Dynamic string builder for JSON serialization
typedef struct {
    char* buf;
    size_t len;
    size_t cap;
} StrBuf;

static int sb_reserve(StrBuf* sb, size_t extra) {
    if (sb->len + extra + 1 <= sb->cap) return 1;
    size_t nc = sb->cap ? sb->cap * 2 : 256;
    while (nc < sb->len + extra + 1) nc *= 2;
    char* p = (char*)realloc(sb->buf, nc);
    if (!p) return 0;
    sb->buf = p;
    sb->cap = nc;
    return 1;
}

static void sb_append_n(StrBuf* sb, const char* s, size_t n) {
    if (!sb_reserve(sb, n)) return;
    if (n > 0) memcpy(sb->buf + sb->len, s, n);
    sb->len += n;
    sb->buf[sb->len] = '\0';
}

static void sb_append(StrBuf* sb, const char* s) {
    sb_append_n(sb, s, strlen(s));
}

static void sb_json_str(StrBuf* sb, const char* s, size_t n) {
    sb_append_n(sb, "\"", 1);
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        switch (c) {
            case '"':  sb_append_n(sb, "\\\"", 2); break;
            case '\\': sb_append_n(sb, "\\\\", 2); break;
            case '\b': sb_append_n(sb, "\\b", 2);  break;
            case '\f': sb_append_n(sb, "\\f", 2);  break;
            case '\n': sb_append_n(sb, "\\n", 2);  break;
            case '\r': sb_append_n(sb, "\\r", 2);  break;
            case '\t': sb_append_n(sb, "\\t", 2);  break;
            default:
                if (c < 0x20) {
                    char esc[8];
                    snprintf(esc, sizeof(esc), "\\u%04x", c);
                    sb_append_n(sb, esc, 6);
                } else {
                    char ch = (char)c;
                    sb_append_n(sb, &ch, 1);
                }
                break;
        }
    }
    sb_append_n(sb, "\"", 1);
}

static void sb_value_as_json(StrBuf* sb, Value v) {
    if (val_is_null(v)) {
        sb_append(sb, "null");
    } else if (val_is_bool(v)) {
        sb_append(sb, val_as_bool(v) ? "true" : "false");
    } else if (val_is_int(v)) {
        char num[64];
        snprintf(num, sizeof(num), "%lld", (long long)val_as_num(v));
        sb_append(sb, num);
    } else if (val_is_float(v)) {
        char num[64];
        snprintf(num, sizeof(num), "%g", val_as_num(v));
        sb_append(sb, num);
    } else if (val_is_obj(v)) {
        Object* obj = val_as_obj(v);
        if (obj->type == OBJ_STRING) {
            ObjString* s = (ObjString*)obj;
            sb_json_str(sb, s->chars, (size_t)s->len);
        } else if (obj->type == OBJ_ARRAY) {
            ObjArray* a = (ObjArray*)obj;
            sb_append_n(sb, "[", 1);
            for (int i = 0; i < a->count; i++) {
                if (i > 0) sb_append_n(sb, ",", 1);
                sb_value_as_json(sb, a->elements[i]);
            }
            sb_append_n(sb, "]", 1);
        } else {
            sb_append(sb, "null");
        }
    } else {
        sb_append(sb, "null");
    }
}

static uint8_t* read_entire_file(const char* path, size_t* out_len) {
    *out_len = 0;
    if (!path || !path[0]) return NULL;
    FILE* f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0) {
        fclose(f);
        return NULL;
    }
    uint8_t* buf = (uint8_t*)malloc((size_t)sz);
    if (!buf) {
        fclose(f);
        return NULL;
    }
    size_t n = fread(buf, 1, (size_t)sz, f);
    fclose(f);
    if (n != (size_t)sz) {
        free(buf);
        return NULL;
    }
    *out_len = n;
    return buf;
}

static uint8_t* decrypt_sources_bin(const char* path, size_t* out_plain_len, char* err_buf, int err_cap) {
    *out_plain_len = 0;
    size_t raw_len = 0;
    uint8_t* raw = read_entire_file(path, &raw_len);
    if (!raw) {
        snprintf(err_buf, (size_t)err_cap, "无法读取 sources.bin: %s", path ? path : "(null)");
        return NULL;
    }
    if (raw_len < 40 || memcmp(raw, kMagic, 8) != 0) {
        free(raw);
        snprintf(err_buf, (size_t)err_cap, "sources.bin 文件头无效");
        return NULL;
    }
    const char* iv = (const char*)(raw + 8);
    const char* ct = (const char*)(raw + 24);
    int ct_len = (int)(raw_len - 24);
    uint8_t* plain = (uint8_t*)malloc((size_t)ct_len + 16);
    if (!plain) {
        free(raw);
        snprintf(err_buf, (size_t)err_cap, "内存不足");
        return NULL;
    }
    int plen = cn_aes_cbc_decrypt(kKey, 16, iv, ct, ct_len, (char*)plain);
    free(raw);
    if (plen < 64) {
        free(plain);
        snprintf(err_buf, (size_t)err_cap, "sources.bin 解密失败（密钥或格式不匹配）");
        return NULL;
    }
    *out_plain_len = (size_t)plen;
    return plain;
}

static void ensure_vm_booted(void) {
    bind_vm_thread();
    if (g_vm_booted) return;
    vm_init();
    native_init_all_modules();
    g_cancel = atomic_new(0);
    g_mod_root = val_null();
    g_cancel_root = val_obj((Object*)g_cancel);
    gc_push_root(&g_mod_root);
    gc_push_root(&g_cancel_root);
    g_vm_booted = 1;
}

static void clear_vm_exception(void) {
    if (vm.has_exception) {
        if (val_is_obj(vm.exception) && val_as_obj(vm.exception)->type == OBJ_STRING) {
            set_err(((ObjString*)val_as_obj(vm.exception))->chars);
        } else if (val_is_obj(vm.exception) && val_as_obj(vm.exception)->type == OBJ_DICT) {
            ObjDict* d = (ObjDict*)val_as_obj(vm.exception);
            StrBuf sb = {0};
            sb_append(&sb, "VM 异常 dict: {");
            int first = 1;
            for (int i = 0; i < d->capacity; i++) {
                if (val_is_obj(d->entries[i].key) && val_as_obj(d->entries[i].key)->type == OBJ_STRING) {
                    if (!first) sb_append(&sb, ", ");
                    first = 0;
                    ObjString* k = (ObjString*)val_as_obj(d->entries[i].key);
                    sb_append_n(&sb, k->chars, (size_t)k->len);
                    sb_append(&sb, "=");
                    Value ev = d->entries[i].value;
                    if (val_is_obj(ev) && val_as_obj(ev)->type == OBJ_STRING) {
                        ObjString* sv = (ObjString*)val_as_obj(ev);
                        sb_append_n(&sb, sv->chars, (size_t)sv->len);
                    } else if (val_is_int(ev)) {
                        char n[32];
                        snprintf(n, sizeof(n), "%lld", (long long)val_as_num(ev));
                        sb_append(&sb, n);
                    } else {
                        sb_append(&sb, "?");
                    }
                }
            }
            sb_append(&sb, "}");
            set_err(sb.buf ? sb.buf : "VM 异常 dict");
            free(sb.buf);
        } else if (val_is_obj(vm.exception)) {
            char tmp[128];
            snprintf(tmp, sizeof(tmp), "VM 异常 (obj_type=%d, line=%d)",
                     (int)val_as_obj(vm.exception)->type, vm.exception_line);
            set_err(tmp);
        } else {
            char tmp[128];
            snprintf(tmp, sizeof(tmp), "VM 异常 (line=%d)", vm.exception_line);
            set_err(tmp);
        }
        vm.has_exception = 0;
        vm.exception = val_null();
        vm.exception_line = 0;
    } else if (g_last_err[0] == '\0') {
        set_err("未知模块初始化错误（无异常信息）");
    }
}

static ObjModule* load_and_check_module(const char* path, char* err_buf, int err_cap) {
    size_t plain_len = 0;
    uint8_t* plain = decrypt_sources_bin(path, &plain_len, err_buf, err_cap);
    if (!plain) return NULL;

    ObjModule* mod = NULL;
    char* ver = NULL;
    SerializeResult r = module_bundle_deserialize_from_memory(plain, plain_len, &mod, &ver);
    free(plain);
    free(ver);
    if (r != SERIALIZE_OK || !mod) {
        snprintf(err_buf, (size_t)err_cap, "模块反序列化失败 (code=%d)", (int)r);
        return NULL;
    }
    Value local_root = val_obj((Object*)mod);
    gc_push_root(&local_root);
    if (vm_ensure_module_initialized(mod) != 0) {
        clear_vm_exception();
        gc_pop_root();
        snprintf(err_buf, (size_t)err_cap, "模块初始化失败: %s", g_last_err);
        return NULL;
    }
    Value abi_out = val_null();
    if (!vm_call_module_export(mod, "abi", 0, NULL, &abi_out)) {
        clear_vm_exception();
        gc_pop_root();
        snprintf(err_buf, (size_t)err_cap, "调用模块 abi() 失败");
        return NULL;
    }
    int abi = val_is_int(abi_out) ? (int)val_as_num(abi_out) : -1;
    gc_pop_root();
    if (abi != 2) {
        snprintf(err_buf, (size_t)err_cap, "模块 ABI 不匹配: 期望 2, 实际 %d", abi);
        return NULL;
    }
    return mod;
}

typedef struct { const char* path; } CtxStrIn;
typedef struct { const char* path; int ok; } CtxPathOk;
typedef struct { const char* path; char* err_out; int err_cap; int ok; } CtxVerify;
typedef struct { int out; } CtxIntOut;
typedef struct { char* out; } CtxStrOut;
typedef struct { const char* src; char* out; } CtxSrcStr;
typedef struct { const char* src; const char* kw; int limit; char* out; } CtxSearch;
typedef struct { const char* src; const char* id; char* out; } CtxSrcIdStr;
typedef struct { const char* src; const char* id; const char* out_path; const char* mode; const char* row_json; int out; } CtxLyric;

static void do_set_ca_bundle(void* p) {
    CtxStrIn* c = (CtxStrIn*)p;
    ym_static_set_ca_bundle(c->path);
}
void ym_bridge_set_ca_bundle(const char* ca_pem_path) {
    CtxStrIn c = { ca_pem_path };
    ym_run_on_vm_thread(do_set_ca_bundle, &c);
}

static void do_set_res_dir(void* p) {
    CtxStrIn* c = (CtxStrIn*)p;
    if (c->path) vm_set_res_dir(c->path);
}
void ym_bridge_set_res_dir(const char* res_dir_path) {
    CtxStrIn c = { res_dir_path };
    ym_run_on_vm_thread(do_set_res_dir, &c);
}

static void do_init_or_reload(void* p) {
    CtxPathOk* c = (CtxPathOk*)p;
    ensure_vm_booted();
    char err[512] = {0};
    ObjModule* mod = load_and_check_module(c->path, err, sizeof(err));
    if (!mod) {
        set_err(err);
        c->ok = 0;
        return;
    }
    g_mod = mod;
    g_mod_root = val_obj((Object*)mod);
    set_err("");
    c->ok = 1;
}

int ym_bridge_init(const char* sources_bin_path) {
    CtxPathOk c = { sources_bin_path, 0 };
    ym_run_on_vm_thread(do_init_or_reload, &c);
    return c.ok;
}

int ym_bridge_reload(const char* sources_bin_path) {
    CtxPathOk c = { sources_bin_path, 0 };
    ym_run_on_vm_thread(do_init_or_reload, &c);
    return c.ok;
}

static void do_verify_bin(void* p) {
    CtxVerify* c = (CtxVerify*)p;
    ensure_vm_booted();
    char err[512] = {0};
    size_t plain_len = 0;
    uint8_t* plain = decrypt_sources_bin(c->path, &plain_len, err, sizeof(err));
    if (!plain) {
        if (c->err_out && c->err_cap > 0) snprintf(c->err_out, (size_t)c->err_cap, "%s", err);
        c->ok = 0;
        return;
    }
    ObjModule* mod = NULL;
    char* ver = NULL;
    SerializeResult r = module_bundle_deserialize_from_memory(plain, plain_len, &mod, &ver);
    free(plain);
    free(ver);
    if (r != SERIALIZE_OK || !mod) {
        if (c->err_out && c->err_cap > 0) snprintf(c->err_out, (size_t)c->err_cap, "字节码校验失败 (code=%d)", (int)r);
        c->ok = 0;
        return;
    }
    Value local_root = val_obj((Object*)mod);
    gc_push_root(&local_root);
    if (vm_ensure_module_initialized(mod) != 0) {
        clear_vm_exception();
        gc_pop_root();
        if (c->err_out && c->err_cap > 0) snprintf(c->err_out, (size_t)c->err_cap, "模块初始化失败: %s", g_last_err);
        c->ok = 0;
        return;
    }
    Value abi_out = val_null();
    if (!vm_call_module_export(mod, "abi", 0, NULL, &abi_out) ||
        !val_is_int(abi_out) || (int)val_as_num(abi_out) != 2) {
        clear_vm_exception();
        gc_pop_root();
        if (c->err_out && c->err_cap > 0) snprintf(c->err_out, (size_t)c->err_cap, "ABI 版本不兼容");
        c->ok = 0;
        return;
    }
    gc_pop_root();
    c->ok = 1;
}

int ym_bridge_verify_bin(const char* sources_bin_path, char* err_out, int err_cap) {
    CtxVerify c = { sources_bin_path, err_out, err_cap, 0 };
    ym_run_on_vm_thread(do_verify_bin, &c);
    return c.ok;
}

static char g_last_diag_combined[768] = {0};

const char* ym_bridge_last_error(void) {
    return g_last_err;
}

const char* ym_bridge_last_diag(void) {
    const char* net = ym_static_last_diag();
    if (g_last_err[0] != '\0') {
        snprintf(g_last_diag_combined, sizeof(g_last_diag_combined),
                 "vm=%s | %s", g_last_err, net ? net : "");
    } else {
        snprintf(g_last_diag_combined, sizeof(g_last_diag_combined),
                 "%s", net ? net : "");
    }
    return g_last_diag_combined;
}

static void do_abi(void* p) {
    CtxIntOut* c = (CtxIntOut*)p;
    bind_vm_thread();
    if (!g_mod) { c->out = 0; return; }
    Value out = val_null();
    if (!vm_call_module_export(g_mod, "abi", 0, NULL, &out)) {
        clear_vm_exception();
        c->out = 0;
        return;
    }
    c->out = val_is_int(out) ? (int)val_as_num(out) : 0;
}
int ym_bridge_abi(void) {
    CtxIntOut c = { 0 };
    ym_run_on_vm_thread(do_abi, &c);
    return c.out;
}

static void do_version(void* p) {
    CtxStrOut* c = (CtxStrOut*)p;
    bind_vm_thread();
    if (!g_mod) { c->out = dup_str(""); return; }
    Value out = val_null();
    if (!vm_call_module_export(g_mod, "version", 0, NULL, &out)) {
        clear_vm_exception();
        c->out = dup_str("");
        return;
    }
    c->out = (val_is_obj(out) && val_as_obj(out)->type == OBJ_STRING)
        ? dup_str(((ObjString*)val_as_obj(out))->chars)
        : dup_str("");
}
char* ym_bridge_version(void) {
    CtxStrOut c = { NULL };
    ym_run_on_vm_thread(do_version, &c);
    return c.out ? c.out : dup_str("");
}

static void do_sources(void* p) {
    CtxStrOut* c = (CtxStrOut*)p;
    bind_vm_thread();
    if (!g_mod) { c->out = dup_str("[]"); return; }
    Value out = val_null();
    if (!vm_call_module_export(g_mod, "sources", 0, NULL, &out)) {
        clear_vm_exception();
        c->out = dup_str("[]");
        return;
    }
    StrBuf sb = {0};
    sb_value_as_json(&sb, out);
    c->out = sb.buf ? sb.buf : dup_str("[]");
}
char* ym_bridge_sources_json(void) {
    CtxStrOut c = { NULL };
    ym_run_on_vm_thread(do_sources, &c);
    return c.out ? c.out : dup_str("[]");
}

static void do_headers(void* p) {
    CtxSrcStr* c = (CtxSrcStr*)p;
    bind_vm_thread();
    if (!g_mod || !c->src) { c->out = dup_str("[]"); return; }
    Value args[1] = { val_obj((Object*)str_copy(c->src, (int)strlen(c->src))) };
    Value out = val_null();
    if (!vm_call_module_export(g_mod, "headers", 1, args, &out)) {
        clear_vm_exception();
        c->out = dup_str("[]");
        return;
    }
    StrBuf sb = {0};
    sb_value_as_json(&sb, out);
    c->out = sb.buf ? sb.buf : dup_str("[]");
}
char* ym_bridge_headers_json(const char* src) {
    CtxSrcStr c = { src, NULL };
    ym_run_on_vm_thread(do_headers, &c);
    return c.out ? c.out : dup_str("[]");
}

void ym_bridge_cancel_search(void) {
    if (g_cancel) g_cancel->value = 1;
}

static void do_search(void* p) {
    CtxSearch* c = (CtxSearch*)p;
    bind_vm_thread();
    if (!g_mod || !c->src || !c->kw) { c->out = dup_str("[]"); return; }
    if (!g_cancel) {
        g_cancel = atomic_new(0);
        g_cancel_root = val_obj((Object*)g_cancel);
    }
    g_cancel->value = 0;
    set_err("");
    ym_static_reset_diag();

    Value args[5];
    args[0] = val_obj((Object*)str_copy(c->src, (int)strlen(c->src)));
    args[1] = val_obj((Object*)str_copy(c->kw, (int)strlen(c->kw)));
    args[2] = val_int(c->limit > 0 ? c->limit : 30);
    args[3] = val_obj((Object*)g_cancel);
    args[4] = val_null();

    Value out = val_null();
    if (!vm_call_module_export(g_mod, "search", 5, args, &out)) {
        clear_vm_exception();
        c->out = dup_str("[]");
        return;
    }
    StrBuf sb = {0};
    sb_value_as_json(&sb, out);
    c->out = sb.buf ? sb.buf : dup_str("[]");
}
char* ym_bridge_search_json(const char* src, const char* keyword, int limit) {
    CtxSearch c = { src, keyword, limit, NULL };
    ym_run_on_vm_thread(do_search, &c);
    return c.out ? c.out : dup_str("[]");
}

static void do_direct_url(void* p) {
    CtxSrcIdStr* c = (CtxSrcIdStr*)p;
    bind_vm_thread();
    if (!g_mod || !c->src || !c->id) { c->out = dup_str(""); return; }
    Value args[2] = {
        val_obj((Object*)str_copy(c->src, (int)strlen(c->src))),
        val_obj((Object*)str_copy(c->id, (int)strlen(c->id)))
    };
    Value out = val_null();
    if (!vm_call_module_export(g_mod, "directurl", 2, args, &out)) {
        clear_vm_exception();
        c->out = dup_str("");
        return;
    }
    c->out = (val_is_obj(out) && val_as_obj(out)->type == OBJ_STRING)
        ? dup_str(((ObjString*)val_as_obj(out))->chars)
        : dup_str("");
}
char* ym_bridge_direct_url(const char* src, const char* song_id) {
    CtxSrcIdStr c = { src, song_id, NULL };
    ym_run_on_vm_thread(do_direct_url, &c);
    return c.out ? c.out : dup_str("");
}

static void do_cover_url(void* p) {
    CtxSrcIdStr* c = (CtxSrcIdStr*)p;
    bind_vm_thread();
    if (!g_mod || !c->src || !c->id) { c->out = dup_str(""); return; }
    Value args[2] = {
        val_obj((Object*)str_copy(c->src, (int)strlen(c->src))),
        val_obj((Object*)str_copy(c->id, (int)strlen(c->id)))
    };
    Value out = val_null();
    if (!vm_call_module_export(g_mod, "coverurl", 2, args, &out)) {
        clear_vm_exception();
        c->out = dup_str("");
        return;
    }
    c->out = (val_is_obj(out) && val_as_obj(out)->type == OBJ_STRING)
        ? dup_str(((ObjString*)val_as_obj(out))->chars)
        : dup_str("");
}
char* ym_bridge_cover_url(const char* src, const char* song_id) {
    CtxSrcIdStr c = { src, song_id, NULL };
    ym_run_on_vm_thread(do_cover_url, &c);
    return c.out ? c.out : dup_str("");
}

// Minimal JSON string-array parser for row_json: ["id","name",...]
static ObjArray* parse_string_array_json(const char* json) {
    ObjArray* arr = arr_new(16);
    if (!arr || !json) return arr;
    const char* p = json;
    while (*p && *p != '[') p++;
    if (*p == '[') p++;
    while (*p) {
        while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r' || *p == ',') p++;
        if (*p == ']' || !*p) break;
        if (*p != '"') {
            // Skip non-string token until comma or ]
            while (*p && *p != ',' && *p != ']') p++;
            continue;
        }
        p++;
        StrBuf sb = {0};
        while (*p && *p != '"') {
            if (*p == '\\' && p[1]) {
                p++;
                char c = *p++;
                switch (c) {
                    case '"':  sb_append_n(&sb, "\"", 1); break;
                    case '\\': sb_append_n(&sb, "\\", 1); break;
                    case '/':  sb_append_n(&sb, "/", 1);  break;
                    case 'n':  sb_append_n(&sb, "\n", 1); break;
                    case 'r':  sb_append_n(&sb, "\r", 1); break;
                    case 't':  sb_append_n(&sb, "\t", 1); break;
                    case 'b':  sb_append_n(&sb, "\b", 1); break;
                    case 'f':  sb_append_n(&sb, "\f", 1); break;
                    default:   sb_append_n(&sb, &c, 1);   break;
                }
            } else {
                sb_append_n(&sb, p++, 1);
            }
        }
        if (*p == '"') p++;
        if (arr->count >= arr->capacity) arr_grow(arr);
        const char* txt = sb.buf ? sb.buf : "";
        arr_write(arr, arr->count, val_obj((Object*)str_copy(txt, (int)sb.len)));
        arr->count++;
        free(sb.buf);
    }
    return arr;
}

static void do_save_lyric(void* p) {
    CtxLyric* c = (CtxLyric*)p;
    bind_vm_thread();
    if (!g_mod || !c->src || !c->id || !c->out_path) {
        c->out = 0;
        return;
    }
    const char* mode = (c->mode && c->mode[0]) ? c->mode : "both";
    ObjArray* row_arr = parse_string_array_json(c->row_json ? c->row_json : "[]");
    Value args[5] = {
        val_obj((Object*)str_copy(c->src, (int)strlen(c->src))),
        val_obj((Object*)str_copy(c->id, (int)strlen(c->id))),
        val_obj((Object*)str_copy(c->out_path, (int)strlen(c->out_path))),
        val_obj((Object*)str_copy(mode, (int)strlen(mode))),
        val_obj((Object*)row_arr)
    };
    Value out = val_null();
    if (!vm_call_module_export(g_mod, "savelyric", 5, args, &out)) {
        clear_vm_exception();
        c->out = 0;
        return;
    }
    c->out = val_is_int(out) ? (int)val_as_num(out) : 0;
}

int ym_bridge_save_lyric(const char* src, const char* song_id, const char* out_path,
                         const char* mode, const char* row_json) {
    CtxLyric c = { src, song_id, out_path, mode, row_json, 0 };
    ym_run_on_vm_thread(do_save_lyric, &c);
    return c.out;
}

void ym_bridge_free_string(char* str) {
    free(str);
}
