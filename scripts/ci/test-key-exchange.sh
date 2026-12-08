#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript CI Test: Key Exchange
#----------------------------------------------------------------------------------
# The default server and sslshared.conf prefer the same post-quantum key exchange list, with
# P-384 preferred over X25519 (the fallback) and no P-256, the
# "main" log format records the key exchange, and es.debug's two helpers read it right:
# key_exchange_counts counts only Cloudflare's requests (CF-Ray) in the current log format, and
# nginx_key_exchange_probe reports the group OpenSSL's client negotiated.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
source "${REPO_ROOT}/scripts/functions/shared/enginescript-common.sh"

TESTS_PASSED=0
TESTS_FAILED=0

# Usage: check "<description>" "<actual>" "<expected>"
check() {
  if [[ "$2" == "$3" ]]; then
    echo "  PASSED: $1"
    TESTS_PASSED=$((TESTS_PASSED + 1))
  else
    echo "  FAILED: $1 (expected '$3', got '$2')" >&2
    TESTS_FAILED=$((TESTS_FAILED + 1))
  fi
}

NGINX_CONF="${REPO_ROOT}/config/etc/nginx"
curve_line() { grep -hE '^[[:space:]]*ssl_ecdh_curve ' "$1" | sed 's/^[[:space:]]*//'; }

echo "The configuration"
check "sslshared.conf prefers X25519MLKEM768, then P-384, then X25519 as the fallback, and has no P-256" \
  "$(curve_line "${NGINX_CONF}/ssl/sslshared.conf")" "ssl_ecdh_curve X25519MLKEM768/P-384/X25519;"
check "the default server has the same line (Nginx takes the list from it)" \
  "$(curve_line "${NGINX_CONF}/admin/admin.localhost.conf")" "$(curve_line "${NGINX_CONF}/ssl/sslshared.conf")"
check "no other Nginx file sets a key exchange list" \
  "$(grep -rlE '^[[:space:]]*ssl_ecdh_curve ' "${NGINX_CONF}" | sed "s#${NGINX_CONF}/##" | sort | paste -sd' ' -)" "admin/admin.localhost.conf ssl/sslshared.conf"
# shellcheck disable=SC2016  # Nginx variables, as text
check "the main log format ends with the request's key exchange" \
  "$(sed -n "/log_format main /,/;\$/p" "${NGINX_CONF}/nginx.conf" | tail -n 1 | sed 's/^[[:space:]]*//')" "'\$ssl_protocol \$ssl_cipher \$ssl_curve';"

echo "key_exchange_counts"
# shellcheck disable=SC2016  # log lines, as text
printf '%s\n' \
  '1.2.3.4 - - [02/Dec/2026:10:00:00 +0000] GET / HTTP/2.0 "200" 512 "-" "UA" "-" "-""5" "1" "0.010" 8f1a2b3c4d5e6f70-SYD TLSv1.3 TLS_AES_128_GCM_SHA256 X25519MLKEM768' \
  '1.2.3.4 - - [02/Dec/2026:10:00:01 +0000] GET / HTTP/2.0 "200" 512 "-" "UA" "-" "-""5" "2" "0.010" 8f1a2b3c4d5e6f71-SYD TLSv1.3 TLS_AES_128_GCM_SHA256 X25519MLKEM768' \
  '1.2.3.4 - - [02/Dec/2026:10:00:02 +0000] GET / HTTP/2.0 "200" 512 "-" "UA" "-" "-""6" "1" "0.010" 8f1a2b3c4d5e6f72-LHR TLSv1.3 TLS_AES_256_GCM_SHA384 X25519' \
  '1.2.3.4 - - [02/Dec/2026:10:00:03 +0000] GET / HTTP/1.1 "200" 512 "-" "UA" "-" "-""7" "1" "0.010" 8f1a2b3c4d5e6f73-LHR TLSv1.2 ECDHE-ECDSA-AES128-GCM-SHA256 prime256v1' \
  '5.6.7.8 - - [02/Dec/2026:10:00:04 +0000] GET / HTTP/2.0 "401" 512 "-" "curl" "-" "-""8" "1" "0.001" - TLSv1.3 TLS_AES_128_GCM_SHA256 X25519MLKEM768' \
  '1.2.3.4 - - [01/Dec/2026:09:00:00 +0000] GET / HTTP/2.0 "200" 512 "-" "UA" "-" "-""9" "1" "0.010" 8f1a2b3c4d5e6f74-SYD TLSv1.3 TLS_AES_128_GCM_SHA256' \
  '1.2.3.4 - - [02/Dec/2026:10:00:05 +0000] GET / HTTP/1.1 "301" 0 "-" "UA" "-" "-""10" "1" "0.000" 8f1a2b3c4d5e6f75-SYD - - -' \
  > "${WORK}/admin.example.com-nginx-access.log"
check "Cloudflare's requests are counted by key exchange, most used first" \
  "$(key_exchange_counts "${WORK}/admin.example.com-nginx-access.log" | paste -sd',' -)" "2 X25519MLKEM768,1 X25519,1 prime256v1"
check "requests without CF-Ray, lines from before the field was logged, and plain HTTP are left out" \
  "$(key_exchange_counts "${WORK}/admin.example.com-nginx-access.log" | awk '{ s += $1 } END { print s }')" "4"
check "several logs are added up, and a missing one is skipped" \
  "$(key_exchange_counts "${WORK}/admin.example.com-nginx-access.log" "${WORK}/admin.example.com-nginx-access.log" "${WORK}/missing.log" | head -n 1)" "4 X25519MLKEM768"
check "an empty log gives nothing" "$(: > "${WORK}/empty.log"; key_exchange_counts "${WORK}/empty.log")" ""

echo "nginx_openssl_client"
# A stand-in nginx that reports the OpenSSL it was built with (on stderr, as nginx -V does), and
# OpenSSL builds in a stand-in /usr/src. OPENSSL_VER names a newer release that is not built yet.
nginx() { printf '%s\n' "nginx version: nginx/1.31.10" "built with OpenSSL 4.1.0 7 Oct 2026" "TLS SNI support enabled" >&2; }
export ES_OPENSSL_SRC="${WORK}/src"
for version in 4.1.0 4.1.1; do
  mkdir -p "${ES_OPENSSL_SRC}/openssl-${version}/.openssl/bin"
  printf '#!/bin/sh\n' > "${ES_OPENSSL_SRC}/openssl-${version}/.openssl/bin/openssl"
  chmod +x "${ES_OPENSSL_SRC}/openssl-${version}/.openssl/bin/openssl"
done
# shellcheck disable=SC2034  # read by nginx_openssl_client
OPENSSL_VER="4.1.1"
check "the OpenSSL Nginx was built with, not a newer OPENSSL_VER" \
  "$(nginx_openssl_client)" "${ES_OPENSSL_SRC}/openssl-4.1.0/.openssl/bin/openssl"
check "ES_OPENSSL_CLIENT overrides it" "$(ES_OPENSSL_CLIENT="${WORK}/other" nginx_openssl_client)" "${WORK}/other"
rm -rf "${ES_OPENSSL_SRC}/openssl-4.1.0"
check "OPENSSL_VER's when Nginx's build folder is gone" \
  "$(nginx_openssl_client)" "${ES_OPENSSL_SRC}/openssl-4.1.1/.openssl/bin/openssl"
nginx() { echo "nginx: not found" >&2; return 127; }
check "OPENSSL_VER's when nginx -V names no OpenSSL" \
  "$(nginx_openssl_client)" "${ES_OPENSSL_SRC}/openssl-4.1.1/.openssl/bin/openssl"
unset -f nginx
unset ES_OPENSSL_SRC

echo "nginx_key_exchange_probe"
# A stand-in OpenSSL client that prints what the real one prints for each case
fake_client() {
  printf '#!/usr/bin/env bash\ncat > /dev/null\nprintf "%%s\\n" "CONNECTED(00000003)" "%s" "Protocol  : TLSv1.3"\n' "$1" > "${WORK}/openssl"
  chmod +x "${WORK}/openssl"
}
export ES_OPENSSL_CLIENT="${WORK}/openssl"
fake_client "Negotiated TLS1.3 group: X25519MLKEM768"
check "a post-quantum handshake" "$(nginx_key_exchange_probe example.com X25519MLKEM768)" "X25519MLKEM768"
fake_client "Peer Temp Key: X25519, 253 bits"
check "a classical X25519 handshake" "$(nginx_key_exchange_probe example.com X25519)" "X25519"
fake_client "Peer Temp Key: ECDH, prime256v1, 256 bits"
check "a classical P-256 handshake names the curve, not ECDH" "$(nginx_key_exchange_probe example.com P-256)" "prime256v1"
fake_client "40F7:error:0A000410:SSL routines:ssl3_read_bytes:ssl/tls alert handshake failure"
check "a failed handshake" "$(nginx_key_exchange_probe example.com X25519MLKEM768 || true)" "failed"
ES_OPENSSL_CLIENT="${WORK}/missing-openssl"
check "no client" "$(nginx_key_exchange_probe example.com X25519MLKEM768 || true)" "failed"

echo ""
echo "Passed: ${TESTS_PASSED}, failed: ${TESTS_FAILED}"
[[ "${TESTS_FAILED}" -eq 0 ]]
