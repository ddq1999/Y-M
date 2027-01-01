#!/usr/bin/env bash
# build_curl_ios.sh — Build static libcurl + mbedTLS 3.6 for iOS (iphoneos arm64).
# Uses the exact same curl + mbedTLS versions tested by LenoWeb.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${OUT_DIR:-$ROOT/build/curl-ios}"
SRC_DIR="${SRC_DIR:-$ROOT/build/curl-src}"
IOS_MIN="${IOS_DEPLOYMENT_TARGET:-18.0}"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

if [[ -f "$OUT_DIR/lib/libcurl.a" && -f "$OUT_DIR/lib/libmbedtls.a" && -f "$OUT_DIR/include/curl/curl.h" ]]; then
  echo "[curl-ios] Using cached static libraries at $OUT_DIR"
  exit 0
fi

mkdir -p "$OUT_DIR/lib" "$OUT_DIR/include" "$SRC_DIR"

# Fetch LenoMoudleSrc (contains curated curl 8.23 + mbedTLS 3.6.8 with framework)
if [[ ! -d "$SRC_DIR/LenoWeb/src/curl" ]]; then
  echo "[curl-ios] Cloning cheng8214/LenoMoudleSrc (sparse: LenoWeb/src)..."
  rm -rf "$SRC_DIR/repo"
  git clone --depth 1 --filter=blob:none --sparse https://github.com/cheng8214/LenoMoudleSrc.git "$SRC_DIR/repo"
  git -C "$SRC_DIR/repo" sparse-checkout set LenoWeb/src
  mkdir -p "$SRC_DIR/LenoWeb"
  cp -R "$SRC_DIR/repo/LenoWeb/src" "$SRC_DIR/LenoWeb/src"
  rm -rf "$SRC_DIR/repo"
fi

# Ensure python3 with jsonschema + jinja2 for mbedTLS code generation
PY_EXE=""
if command -v python3 >/dev/null 2>&1 && python3 -c "import jsonschema, jinja2" >/dev/null 2>&1; then
  PY_EXE="$(command -v python3)"
else
  TMP_VENV="$SRC_DIR/.venv"
  if [[ ! -x "$TMP_VENV/bin/python" ]]; then
    python3 -m venv "$TMP_VENV"
    "$TMP_VENV/bin/pip" install -q jsonschema jinja2
  fi
  PY_EXE="$TMP_VENV/bin/python"
fi

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
echo "[curl-ios] Using iOS SDK: $SDK_PATH"

COMMON_CMAKE=(
  -G Ninja
  -DCMAKE_SYSTEM_NAME=iOS
  -DCMAKE_OSX_SYSROOT="$SDK_PATH"
  -DCMAKE_OSX_ARCHITECTURES=arm64
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$IOS_MIN"
  -DCMAKE_BUILD_TYPE=Release
  -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local"
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON
  -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
)

# 1. Build mbedTLS static libraries
MBED_SRC="$SRC_DIR/LenoWeb/src/mbedtls"
MBED_BUILD="$SRC_DIR/build-mbedtls-ios"
MBED_STAGE="$SRC_DIR/stage-mbedtls-ios"
echo "[curl-ios] Building mbedTLS (arm64 iphoneos)..."
rm -rf "$MBED_BUILD" "$MBED_STAGE"
cmake -S "$MBED_SRC" -B "$MBED_BUILD" "${COMMON_CMAKE[@]}" \
  -DCMAKE_INSTALL_PREFIX="$MBED_STAGE" \
  -DPython3_EXECUTABLE="$PY_EXE" \
  -DGEN_FILES=ON \
  -DENABLE_TESTING=OFF \
  -DENABLE_PROGRAMS=OFF \
  -DUSE_SHARED_MBEDTLS_LIBRARY=OFF \
  -DUSE_STATIC_MBEDTLS_LIBRARY=ON \
  -DMBEDTLS_FATAL_WARNINGS=OFF \
  -DCMAKE_C_FLAGS="-O2 -DNDEBUG -Wno-unused-but-set-variable"
cmake --build "$MBED_BUILD" -j "$JOBS"
cmake --install "$MBED_BUILD"

# 2. Build curl static library (linked against mbedTLS)
CURL_SRC="$SRC_DIR/LenoWeb/src/curl"
CURL_BUILD="$SRC_DIR/build-curl-ios"
CURL_STAGE="$SRC_DIR/stage-curl-ios"
echo "[curl-ios] Building libcurl (arm64 iphoneos)..."
rm -rf "$CURL_BUILD" "$CURL_STAGE"
cmake -S "$CURL_SRC" -B "$CURL_BUILD" "${COMMON_CMAKE[@]}" \
  -DCMAKE_INSTALL_PREFIX="$CURL_STAGE" \
  -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_CURL_EXE=OFF \
  -DBUILD_TESTING=OFF \
  -DBUILD_EXAMPLES=OFF \
  -DBUILD_LIBCURL_DOCS=OFF \
  -DBUILD_MISC_DOCS=OFF \
  -DENABLE_CURL_MANUAL=OFF \
  -DUSE_MANUAL=OFF \
  -DCURL_USE_MBEDTLS=ON \
  -DCURL_USE_OPENSSL=OFF \
  -DCURL_USE_SECTRANSP=OFF \
  -DCURL_CA_BUNDLE=none \
  -DCURL_CA_PATH=none \
  -DCURL_USE_LIBPSL=OFF \
  -DCURL_USE_LIBSSH2=OFF \
  -DCURL_USE_LIBIDN2=OFF \
  -DUSE_NGHTTP2=OFF \
  -DUSE_LIBIDN2=OFF \
  -DUSE_APPLE_IDN=OFF \
  -DCURL_BROTLI=OFF \
  -DCURL_ZSTD=OFF \
  -DCURL_ZLIB=ON \
  -DCURL_DISABLE_LDAP=ON \
  -DCURL_DISABLE_LDAPS=ON \
  -DCURL_DISABLE_FTP=ON \
  -DCURL_DISABLE_TELNET=ON \
  -DCURL_DISABLE_DICT=ON \
  -DCURL_DISABLE_TFTP=ON \
  -DCURL_DISABLE_RTSP=ON \
  -DCURL_DISABLE_POP3=ON \
  -DCURL_DISABLE_IMAP=ON \
  -DCURL_DISABLE_SMTP=ON \
  -DCURL_DISABLE_GOPHER=ON \
  -DCURL_DISABLE_MQTT=ON \
  -DCURL_DISABLE_SMB=ON \
  -DHTTP_ONLY=ON \
  -DENABLE_THREADED_RESOLVER=ON \
  -DENABLE_IPV6=ON \
  -DMBEDTLS_INCLUDE_DIR="$MBED_STAGE/include" \
  -DMBEDTLS_LIBRARY="$MBED_STAGE/lib/libmbedtls.a" \
  -DMBEDX509_LIBRARY="$MBED_STAGE/lib/libmbedx509.a" \
  -DMBEDCRYPTO_LIBRARY="$MBED_STAGE/lib/libmbedcrypto.a" \
  -DCMAKE_PREFIX_PATH="$MBED_STAGE"
cmake --build "$CURL_BUILD" -j "$JOBS"
cmake --install "$CURL_BUILD"

cp "$CURL_STAGE/lib/libcurl.a" "$OUT_DIR/lib/"
cp "$MBED_STAGE/lib/libmbedtls.a" "$OUT_DIR/lib/"
cp "$MBED_STAGE/lib/libmbedx509.a" "$OUT_DIR/lib/"
cp "$MBED_STAGE/lib/libmbedcrypto.a" "$OUT_DIR/lib/"
cp -R "$CURL_STAGE/include/curl" "$OUT_DIR/include/"

# Bundle Mozilla CA certificates so curl + mbedTLS verifies HTTPS on iOS sandbox
if [[ ! -f "$ROOT/Resources/cacert.pem" ]]; then
  echo "[curl-ios] Downloading Mozilla CA bundle..."
  curl -fsSL https://curl.se/ca/cacert.pem -o "$ROOT/Resources/cacert.pem"
fi

echo "[curl-ios] Done:"
ls -lh "$OUT_DIR/lib/"
