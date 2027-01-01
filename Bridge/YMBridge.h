#ifndef YM_BRIDGE_H
#define YM_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Configure paths before calling ym_bridge_init (UTF-8 C strings).
void ym_bridge_set_ca_bundle(const char* ca_pem_path);
void ym_bridge_set_res_dir(const char* res_dir_path);

// Initialize the embedded LenoLang VM and load an encrypted sources.bin file.
// Returns 1 on success, 0 on failure (inspect ym_bridge_last_error()).
int ym_bridge_init(const char* sources_bin_path);

// Hot-reload a new encrypted sources.bin file into the running VM.
// Returns 1 on success, 0 on failure (keeps previous module intact if possible).
int ym_bridge_reload(const char* sources_bin_path);

// Verify an encrypted sources.bin file (header, AES-128-CBC decrypt, .lenm verify, ABI==2)
// WITHOUT replacing the active module. Returns 1 if valid, 0 otherwise.
int ym_bridge_verify_bin(const char* sources_bin_path, char* err_out, int err_cap);

// Last error message from bridge operations (never NULL).
const char* ym_bridge_last_error(void);
// Last network/curl + VM diagnostic string (never NULL).
const char* ym_bridge_last_diag(void);

// Plugin metadata.
int ym_bridge_abi(void);
char* ym_bridge_version(void); // caller must free via ym_bridge_free_string()

// All JSON-returning functions return a heap-allocated UTF-8 string.
// Always release the returned pointer with ym_bridge_free_string().
char* ym_bridge_sources_json(void);
char* ym_bridge_headers_json(const char* src);
char* ym_bridge_search_json(const char* src, const char* keyword, int limit);
char* ym_bridge_direct_url(const char* src, const char* song_id);
char* ym_bridge_cover_url(const char* src, const char* song_id);
// Save lyric file to out_path. mode: "both" | "orig" | "trans". Returns bytes written.
int ym_bridge_save_lyric(const char* src, const char* song_id, const char* out_path,
                         const char* mode, const char* row_json);

// Cancel any in-flight search (sets shared atomic flag).
void ym_bridge_cancel_search(void);

void ym_bridge_free_string(char* str);

#ifdef __cplusplus
}
#endif

#endif // YM_BRIDGE_H
