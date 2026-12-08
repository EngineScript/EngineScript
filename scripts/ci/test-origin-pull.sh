#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript CI Test: Cloudflare Origin Certificate
#----------------------------------------------------------------------------------
# enginescript-origin-pull.sh against a stand-in /etc/nginx and a fake Cloudflare API (files in a
# work folder): switching a site to its own client certificate (both CAs trusted while Cloudflare
# rolls it out), the daily maintenance (enforcing after 24 hours, renewing, a certificate deleted
# in the dashboard, finishing a switch back), switching back, the failures that must leave
# everything as it was, and the hooks for Create/Import and Remove Domain. Keys are P-256 here
# (ES_ORIGIN_PULL_KEY_ALG=EC): CI's OpenSSL has no ML-DSA. The local suite tests ML-DSA-44.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
source "${REPO_ROOT}/scripts/functions/shared/enginescript-common.sh"
export MSYS2_ARG_CONV_EXCL="/CN="

TESTS_PASSED=0
TESTS_FAILED=0
check() {
  if [[ "$2" == "$3" ]]; then
    echo "  PASSED: $1"
    TESTS_PASSED=$((TESTS_PASSED + 1))
  else
    echo "  FAILED: $1 (expected '$3', got '$2')" >&2
    TESTS_FAILED=$((TESTS_FAILED + 1))
  fi
}

# ---------------------------------------------------------------- the stand-ins
N="${WORK}/nginx"
OP="${WORK}/origin-pull"
CFD="${WORK}/cloudflare"
TEMPLATE="${REPO_ROOT}/config/etc/nginx/sites-available/your-domain.conf"
ADMIN_TEMPLATE="${REPO_ROOT}/config/etc/nginx/admin/admin.your-domain.conf"
mkdir -p "${N}/sites-enabled" "${N}/admin" "${N}/ssl/cloudflare" "${N}/ssl/example.com" "${N}/ssl/other.com" "${CFD}/certs"
cp "${REPO_ROOT}/config/etc/nginx/ssl/cloudflare/origin-pull-ca.pem" "${N}/ssl/cloudflare/"
for site in example.com other.com; do
  sed "s/YOURDOMAIN/${site}/g" "${TEMPLATE}" > "${N}/sites-enabled/${site}.conf"
  sed "s/YOURDOMAIN/${site}/g" "${ADMIN_TEMPLATE}" > "${N}/admin/admin.${site}.conf"
done
sed "s/YOURDOMAIN/staging.example.com/g" "${TEMPLATE}" > "${N}/sites-enabled/staging.example.com.conf"
export ES_NGINX_DIR="${N}" ES_ORIGIN_PULL_DIR="${OP}" ES_ORIGIN_PULL_KEY_ALG=EC
ES_ORIGIN_PULL_OPENSSL="$(command -v openssl)"
export ES_ORIGIN_PULL_OPENSSL
# shellcheck disable=SC2034 # read by cf_enabled
CF_ACCOUNT_EMAIL="user@example.com"
# shellcheck disable=SC2034
CF_GLOBAL_API_KEY="key"
T0=1796000000
export ES_ORIGIN_PULL_NOW="${T0}" ORIGIN_PULL_TOGGLE_SECONDS=0
# The zone-level and account-wide AOP changes since the last call, on one line
aop_history() { paste -sd',' "${CFD}/aop-history" 2> /dev/null; : > "${CFD}/aop-history"; }

# nginx -t fails while ${WORK}/nginx-t-fails exists; reloads are counted
nginx() {
  case "$1" in
    -t) [[ ! -f "${WORK}/nginx-t-fails" ]] ;;
    -V) echo "built with OpenSSL ${NGINX_OPENSSL:-4.1.1}" ;;
  esac
}
systemctl() {
  case "$1" in
    is-active) return 0 ;;
    reload) echo reload >> "${WORK}/reloads" ;;
  esac
}
# A request through Cloudflare: refused while ${WORK}/live-fails exists
origin_pull_live_check() { [[ ! -f "${WORK}/live-fails" ]]; }
# While switching back: the site is refused for as many checks as ${WORK}/answer-fails says
origin_pull_answers() {
  local n
  n="$(cat "${WORK}/answer-fails" 2> /dev/null || echo 0)"
  [[ "${n}" -gt 0 ]] || return 0
  echo $((n - 1)) > "${WORK}/answer-fails"
  return 1
}
# Single requests through Cloudflare (the menu's check, the background watch): the codes in
# ${WORK}/codes, one per line, first line first; 200 once the file is empty
origin_pull_site_code() {
  local code
  code="$(head -n 1 "${WORK}/codes" 2> /dev/null)"
  sed -i '1d' "${WORK}/codes" 2> /dev/null
  echo "${code:-200}"
}
# The background watch is started, not run: each start is recorded. The real launcher is kept
# as real_start_watch, for its own test.
eval "real_start_watch() $(declare -f origin_pull_start_watch | tail -n +2)"
origin_pull_start_watch() {
  echo "$1" >> "${WORK}/watches"
  origin_pull_set "$1" WATCH_UNTIL "$(( $(origin_pull_now) + 1800 ))"
  origin_pull_set "$1" WATCH_RESULT running
}
watches() { local n; n="$(cat "${WORK}/watches" 2> /dev/null | wc -l | tr -d ' ')"; : > "${WORK}/watches"; echo "${n}"; }
check "switching back waits for Cloudflare's delete before each try" "${ORIGIN_PULL_RESTORE_WAITS}" "30 60 90 120"
check "the menu's retry switches at once, then waits" "${ORIGIN_PULL_RETRY_WAITS}" "0 60 90 120"
check "the background watch checks every minute for 30 minutes" "${ORIGIN_PULL_WATCH_CHECKS}x${ORIGIN_PULL_WATCH_SECONDS}" "30x60"
ORIGIN_PULL_RESTORE_WAITS="0 0 0 0"
ORIGIN_PULL_RETRY_WAITS="0 0 0 0"
export ES_ORIGIN_PULL_LOG_DIR="${WORK}/log"
# Zone-level AOP stays on: off, Cloudflare stopped presenting the shared certificate after 13 minutes
TOGGLED="zone-level true,account-wide off,account-wide on"
TOGGLED_4="${TOGGLED},${TOGGLED},${TOGGLED},${TOGGLED}"

# The fake Cloudflare API: zone1 is example.com; certificates are files in ${CFD}/certs
# (<id>.status, <id>.issuer); ${CFD}/down makes it give no answer
echo false > "${CFD}/enabled"
cf_cert_json() { printf '{"id":"%s","status":"%s","issuer":"%s"}' "$1" "$(cat "${CFD}/certs/$1.status")" "$(cat "${CFD}/certs/$1.issuer")"; }
cf_request() {
  local method="$1" path="$2" id list="" file
  echo "${method} ${path}" >> "${CFD}/calls"
  [[ -f "${CFD}/down" ]] && return 0
  case "${method} ${path}" in
    "GET /zones?name=example.com&status=active") echo '{"result":[{"id":"zone1","name":"example.com","status":"active"}],"success":true}' ;;
    "GET /zones?name="*) echo '{"result":[],"success":true}' ;;
    "GET /zones/zone1/origin_tls_client_auth")
      for file in "${CFD}"/certs/*.status; do
        [[ -f "${file}" ]] || continue
        id="$(basename "${file}" .status)"
        list+="${list:+,}$(cf_cert_json "${id}")"
      done
      echo "{\"result\":[${list}],\"success\":true}"
      ;;
    "GET /zones/zone1/origin_tls_client_auth/settings") echo "{\"result\":{\"enabled\":$(cat "${CFD}/enabled")},\"success\":true}" ;;
    "PUT /zones/zone1/origin_tls_client_auth/settings")
      if [[ "${3:-}" == *false* ]]; then echo false > "${CFD}/enabled"; else echo true > "${CFD}/enabled"; fi
      echo "zone-level $(cat "${CFD}/enabled")" >> "${CFD}/aop-history"
      echo "{\"result\":{\"enabled\":$(cat "${CFD}/enabled")},\"success\":true}"
      ;;
    # The account-wide AOP setting; switching it on fails while ${CFD}/toggle-fails exists
    "PATCH /zones/zone1/settings/tls_client_auth")
      if [[ "${3:-}" == *'"on"'* && -f "${CFD}/toggle-fails" ]]; then
        echo '{"result":null,"success":false,"errors":[{"message":"try again"}]}'
      else
        echo "account-wide $([[ "${3:-}" == *'"on"'* ]] && echo on || echo off)" >> "${CFD}/aop-history"
        echo '{"result":{"id":"tls_client_auth"},"success":true}'
      fi
      ;;
    "GET /zones/zone1/origin_tls_client_auth/"*)
      id="${path##*/}"
      if [[ -f "${CFD}/certs/${id}.status" ]]; then echo "{\"result\":$(cf_cert_json "${id}"),\"success\":true}"; else echo '{"result":null,"success":false,"errors":[{"message":"not found"}]}'; fi
      ;;
    "DELETE /zones/zone1/origin_tls_client_auth/"*)
      id="${path##*/}"
      if [[ ! -f "${CFD}/delete-fails" && -f "${CFD}/certs/${id}.status" ]]; then
        rm -f "${CFD}/certs/${id}".*
        echo "{\"result\":{\"id\":\"${id}\"},\"success\":true}"
      else
        echo '{"result":null,"success":false,"errors":[{"message":"could not delete"}]}'
      fi
      ;;
    *) echo '{"result":null,"success":false,"errors":[{"message":"unexpected call"}]}' ;;
  esac
}
# The upload: the body comes from a file (--data-binary @file); its certificate's issuer is kept
cloudflare_curl() {
  local arg body="" n
  for arg in "$@"; do
    [[ "${arg}" == @* ]] && body="${arg#@}"
    [[ "${arg}" == *"PRIVATE KEY"* ]] && echo "key on the command line" >> "${CFD}/leaks"
  done
  cp "${body}" "${CFD}/last-upload.json"
  if [[ -f "${CFD}/reject" ]]; then
    echo '{"result":null,"success":false,"errors":[{"message":"invalid certificate"}]}'
    return 0
  fi
  n=$(( $(cat "${CFD}/uploads" 2> /dev/null || echo 0) + 1 ))
  echo "${n}" > "${CFD}/uploads"
  jq -r .certificate "${body}" > "${CFD}/last-cert.pem"
  "${ES_ORIGIN_PULL_OPENSSL}" x509 -noout -issuer -in "${CFD}/last-cert.pem" | sed 's/^issuer=//; s/^ *CN *= */CN=/' > "${CFD}/certs/cert-${n}.issuer"
  cat "${CFD}/next-status" 2> /dev/null > "${CFD}/certs/cert-${n}.status" || true
  [[ -s "${CFD}/certs/cert-${n}.status" ]] || echo active > "${CFD}/certs/cert-${n}.status"
  echo "{\"result\":{\"id\":\"cert-${n}\",\"status\":\"pending_deployment\"},\"success\":true}"
}

trust() { sed -n 's/^[[:space:]]*ssl_client_certificate[[:space:]]*\(.*\);/\1/p' "$1" | head -n 1; }
SHARED="${N}/ssl/cloudflare/origin-pull-ca.pem"
OWN="${N}/ssl/example.com/origin-pull-ca.pem"
BOTH="${N}/ssl/example.com/origin-pull-transition.pem"
VH="${N}/sites-enabled/example.com.conf"
AVH="${N}/admin/admin.example.com.conf"
SVH="${N}/sites-enabled/staging.example.com.conf"
all_trust() { printf '%s %s %s' "$(trust "${VH}")" "$(trust "${AVH}")" "$(trust "${SVH}")"; }
reset_vhosts() {
  for f in "${VH}" "${AVH}" "${SVH}"; do sed -i "s|^\([[:space:]]*\)ssl_client_certificate[[:space:]].*;|\1ssl_client_certificate ${SHARED};|" "${f}"; done
}
reset_vhosts
OTHER_BEFORE="$(cat "${N}/sites-enabled/other.com.conf" "${N}/admin/admin.other.com.conf" | sha256sum)"

# ---------------------------------------------------------------- tests
echo "Switching a site on: refusals that change nothing"
NGINX_OPENSSL=3.0.13 ES_ORIGIN_PULL_KEY_ALG=mldsa44 origin_pull_enable example.com > "${WORK}/out" 2>&1
check "Nginx built with OpenSSL 3.0 is refused (ML-DSA needs 3.5)" "$?:$(grep -c 'OpenSSL 3.5 or later' "${WORK}/out")" "1:1"
origin_pull_enable notincloudflare.com > "${WORK}/out" 2>&1
check "a site with no vhost here is refused" "$?:$(grep -c 'no vhost' "${WORK}/out")" "1:1"
echo active > "${CFD}/certs/manual.status"; echo "CN=Someone else" > "${CFD}/certs/manual.issuer"
origin_pull_enable example.com > "${WORK}/out" 2>&1
check "a zone that already has a zone-level certificate is refused" "$?:$(grep -c 'already has a zone-level client certificate' "${WORK}/out")" "1:1"
check "and nothing changed" "$(all_trust):$([[ -e "${OP}/example.com/state" ]] && echo state)" "${SHARED} ${SHARED} ${SHARED}:"
rm -f "${CFD}"/certs/manual.*
touch "${CFD}/reject"
origin_pull_enable example.com > "${WORK}/out" 2>&1
check "Cloudflare refusing the upload: an error" "$?:$(grep -c 'did not accept the certificate: invalid certificate' "${WORK}/out")" "1:1"
check "and a last line that says nothing was switched" "$(tail -n 1 "${WORK}/out")" "✗ NOT SWITCHED: example.com still uses Cloudflare's shared certificate; nothing was changed."
check "and the vhosts trust Cloudflare's shared CA again, with no state" "$(all_trust):$([[ -e "${OP}/example.com/state" ]] && echo state)" "${SHARED} ${SHARED} ${SHARED}:"
rm -f "${CFD}/reject"
touch "${WORK}/nginx-t-fails"
origin_pull_enable example.com > "${WORK}/out" 2>&1
check "nginx -t failing: an error, the vhosts as they were" "$?:$(all_trust)" "1:${SHARED} ${SHARED} ${SHARED}"
rm -f "${WORK}/nginx-t-fails"
check "no upload reached Cloudflare in those attempts" "$(ls "${CFD}"/certs/ | wc -l | tr -d ' ')" "0"

echo "Switching a site on"
: > "${WORK}/reloads"
origin_pull_enable example.com > "${WORK}/out" 2>&1
check "origin_pull_enable succeeds, and says so" "$?:$(grep -c "^✓ SWITCHED TO THE SITE'S OWN CERTIFICATE: example.com's Cloudflare zone" "${WORK}/out")" "0:1"
check "with when Nginx starts accepting only the site's own" "$(grep -c "maintenance after $(date -d "@$((T0 + 86400))" '+%Y-%m-%d %H:%M'), then only example.com's own" "${WORK}/out")" "1"
check "the site, its admin subdomain, and its staging copy trust both CAs" "$(all_trust)" "${BOTH} ${BOTH} ${BOTH}"
check "the transition file holds the site's CA and Cloudflare's shared CA" "$(grep -c 'BEGIN CERTIFICATE' "${BOTH}")" "2"
check "the site's own CA file is its CA certificate" "$(cmp -s "${OWN}" "${OP}/example.com/ca.crt" && echo same)" "same"
check "another site is untouched" "$(cat "${N}/sites-enabled/other.com.conf" "${N}/admin/admin.other.com.conf" | sha256sum)" "${OTHER_BEFORE}"
check "Nginx was reloaded" "$(grep -c reload "${WORK}/reloads")" "1"
check "the state: transition, zone, certificate, expiry" \
  "$(origin_pull_get example.com PHASE):$(origin_pull_get example.com ZONE_ID):$(origin_pull_get example.com CERT_ID):$(origin_pull_get example.com SINCE)" \
  "transition:zone1:cert-1:${T0}"
check "the client certificate is valid for 5 years" "$(origin_pull_get example.com CERT_EXPIRES | cut -c1-4)" "$(( $(date -u +%Y) + 5 ))"
check "the uploaded certificate is signed by the site's CA" "$(cat "${CFD}/certs/cert-1.issuer")" "CN=EngineScript Origin Pull CA example.com"
check "the upload carried the client key" "$(jq -r .private_key "${CFD}/last-upload.json" | grep -c 'PRIVATE KEY')" "2"
check "the key never went on curl's command line" "$(cat "${CFD}/leaks" 2> /dev/null)" ""
check "the client key is not kept on the server" "$(find "${OP}/example.com" -name 'client.*' -o -name 'new.*' | wc -l | tr -d ' ')" "0"
check "the CA key is kept, to sign the next client certificate" "$([[ -s "${OP}/example.com/ca.key" ]] && echo kept)" "kept"
if [[ "$(uname -s)" == Linux ]]; then
  check "the keys folder and the CA key are root's only" "$(stat -c %a "${OP}/example.com"):$(stat -c %a "${OP}/example.com/ca.key")" "700:600"
fi
check "zone-level Authenticated Origin Pulls was switched on" "$(cat "${CFD}/enabled")" "true"
check "the status line" "$(origin_pull_status example.com | cut -d: -f1)" "own ML-DSA-44 certificate, rolling out"
origin_pull_enable example.com > "${WORK}/out" 2>&1
check "switching on again is refused, and says so" "$?:$(grep -c '^✗ NOT SWITCHED: example.com already uses its own origin certificate' "${WORK}/out")" "1:1"

echo "A staging copy written from the template takes the site's CA file"
sed "s/YOURDOMAIN/staging.example.com/g" "${TEMPLATE}" > "${WORK}/staging.conf"
origin_pull_apply_to_vhost example.com "${WORK}/staging.conf"
check "in transition: both CAs" "$(trust "${WORK}/staging.conf")" "${BOTH}"
sed "s/YOURDOMAIN/staging.other.com/g" "${TEMPLATE}" > "${WORK}/staging-other.conf"
origin_pull_apply_to_vhost other.com "${WORK}/staging-other.conf"
check "a site without its own certificate: unchanged" "$(trust "${WORK}/staging-other.conf")" "/etc/nginx/ssl/cloudflare/origin-pull-ca.pem"

echo "The daily maintenance: enforcing"
ES_ORIGIN_PULL_NOW=$((T0 + 3600)) origin_pull_daily > "${WORK}/out" 2>&1
check "an hour later: still both CAs" "$(origin_pull_get example.com PHASE):$(all_trust)" "transition:${BOTH} ${BOTH} ${BOTH}"
echo pending_deployment > "${CFD}/certs/cert-1.status"
ES_ORIGIN_PULL_NOW=$((T0 + 86400)) origin_pull_daily > "${WORK}/out" 2>&1
check "24 hours later, Cloudflare not reporting it active: wait" "$(origin_pull_get example.com PHASE):$(grep -c 'pending_deployment' "${WORK}/out")" "transition:1"
echo active > "${CFD}/certs/cert-1.status"
touch "${WORK}/live-fails"
ES_ORIGIN_PULL_NOW=$((T0 + 86400)) origin_pull_daily > "${WORK}/out" 2>&1
check "the site not answering through Cloudflare afterwards: back to both CAs, an error" \
  "$?:$(origin_pull_get example.com PHASE):$(all_trust)" "1:transition:${BOTH} ${BOTH} ${BOTH}"
rm -f "${WORK}/live-fails"
ES_ORIGIN_PULL_NOW=$((T0 + 86400)) origin_pull_daily > "${WORK}/out" 2>&1
check "active and answering: only the site's CA" "$?:$(origin_pull_get example.com PHASE):$(all_trust)" "0:enforced:${OWN} ${OWN} ${OWN}"
check "the status line names the expiry" "$(origin_pull_status example.com)" \
  "own ML-DSA-44 certificate only (client certificate expires $(origin_pull_get example.com CERT_EXPIRES))"
origin_pull_apply_to_vhost example.com "${WORK}/staging.conf"
check "a new staging copy now takes only the site's CA" "$(trust "${WORK}/staging.conf")" "${OWN}"

echo "The daily maintenance: an enforced site"
touch "${CFD}/down"
origin_pull_daily > "${WORK}/out" 2>&1
check "Cloudflare not answering: nothing changes" "$?:$(origin_pull_get example.com PHASE):$(trust "${VH}")" "0:enforced:${OWN}"
rm -f "${CFD}/down"
ES_ORIGIN_PULL_NOW=$((T0 + 86400 * 2)) origin_pull_daily > "${WORK}/out" 2>&1
check "years from expiry: nothing uploaded" "$(ls "${CFD}"/certs/*.status | wc -l | tr -d ' '):$(origin_pull_get example.com CERT_ID)" "1:cert-1"
expires="$(date -u -d "$(origin_pull_get example.com CERT_EXPIRES)" +%s)"
touch "${CFD}/delete-fails"
ES_ORIGIN_PULL_NOW=$((expires - 86400 * 30)) origin_pull_daily > "${WORK}/out" 2>&1
check "30 days from expiry: a new client certificate is uploaded" "$?:$(origin_pull_get example.com CERT_ID)" "0:cert-2"
check "the old one could not be deleted: kept to delete later" "$(origin_pull_get example.com OLD_CERT_ID):$([[ -f "${CFD}/certs/cert-1.status" ]] && echo still)" "cert-1:still"
check "the new one is signed by the same CA, so Nginx is unchanged" "$(cat "${CFD}/certs/cert-2.issuer"):$(trust "${VH}")" "CN=EngineScript Origin Pull CA example.com:${OWN}"
rm -f "${CFD}/delete-fails"
# OpenSSL dates the new certificate by the real clock, not the test's: on a server it expires 5
# years after the renewal
origin_pull_set example.com CERT_EXPIRES "$(date -u -d "@$((expires + 86400 * 1800))" +%F)"
ES_ORIGIN_PULL_NOW=$((expires - 86400 * 29)) origin_pull_daily > "${WORK}/out" 2>&1
check "the next day the old one is deleted" "$(origin_pull_get example.com OLD_CERT_ID):$([[ -f "${CFD}/certs/cert-1.status" ]] && echo still)" ":"
rm -f "${CFD}"/certs/cert-2.*
aop_history > /dev/null
watches > /dev/null
origin_pull_daily > "${WORK}/out" 2>&1
check "its certificate deleted in the dashboard: both CAs again, switching back, a warning" \
  "$?:$(origin_pull_get example.com PHASE):$(all_trust):$(grep -c 'no longer in its Cloudflare zone' "${WORK}/out")" "1:disabling:${BOTH} ${BOTH} ${BOTH}:1"
check "and Cloudflare is switched back to the shared certificate: zone-level on, the account-wide setting off and on" \
  "$(aop_history)" "${TOGGLED}"
check "and the background watch is started" "$(watches)" "1"

echo "The daily maintenance: finishing a switch back"
since="$(origin_pull_get example.com SINCE)"
ES_ORIGIN_PULL_NOW=$((since + 3600)) origin_pull_daily > "${WORK}/out" 2>&1
check "an hour later: still both CAs" "$(origin_pull_get example.com PHASE):$(trust "${VH}")" "disabling:${BOTH}"
touch "${WORK}/live-fails"
aop_history > /dev/null
ES_ORIGIN_PULL_NOW=$((since + 86400)) origin_pull_daily > "${WORK}/out" 2>&1
check "24 hours later but refused through Cloudflare: not finished; switched again, the 24 hours start again" \
  "$?:$(trust "${VH}"):$(aop_history):$(origin_pull_get example.com SINCE):$(watches)" "0:${BOTH}:${TOGGLED}:$((since + 86400)):1"
rm -f "${WORK}/live-fails"
since=$((since + 86400))
ES_ORIGIN_PULL_NOW=$((since + 86400)) origin_pull_daily > "${WORK}/out" 2>&1
check "24 hours later: Cloudflare's shared CA only" "$?:$(all_trust)" "0:${SHARED} ${SHARED} ${SHARED}"
check "the site's files are gone" "$([[ -e "${OWN}" || -e "${BOTH}" || -e "${OP}/example.com" ]] && echo left)" ""
check "the status line" "$(origin_pull_status example.com)" "Cloudflare's shared certificate"

echo "Switching back from the menu"
origin_pull_enable example.com > /dev/null 2>&1
id="$(origin_pull_get example.com CERT_ID)"
touch "${CFD}/delete-fails"
origin_pull_disable example.com > "${WORK}/out" 2>&1
check "Cloudflare not deleting the certificate: an error, the phase and CA file as they were" \
  "$?:$(origin_pull_get example.com PHASE):$(trust "${VH}")" "1:transition:${BOTH}"
check "and it says nothing was switched" "$(grep -c '^✗ NOT SWITCHED BACK: Cloudflare did not delete the certificate' "${WORK}/out")" "1"
rm -f "${CFD}/delete-fails"
: > "${CFD}/calls"
aop_history > /dev/null
watches > /dev/null
origin_pull_disable example.com > "${WORK}/out" 2>&1
check "switching back: the certificate is deleted, both CAs trusted, disabling" \
  "$?:$([[ -f "${CFD}/certs/${id}.status" ]] && echo still):$(origin_pull_get example.com PHASE):$(all_trust)" "0::disabling:${BOTH} ${BOTH} ${BOTH}"
check "in the order that worked on a real zone: delete, zone-level on, the account-wide setting off and on" \
  "$(grep -E '^(DELETE|PUT|PATCH) ' "${CFD}/calls" | sed 's/zone1\/origin_tls_client_auth\/cert-[0-9]*/zone1\/origin_tls_client_auth\/ID/' | paste -sd',' -)" \
  "DELETE /zones/zone1/origin_tls_client_auth/ID,PUT /zones/zone1/origin_tls_client_auth/settings,PATCH /zones/zone1/settings/tls_client_auth,PATCH /zones/zone1/settings/tls_client_auth"
check "with these values" "$(aop_history)" "${TOGGLED}"
check "it says so, and starts the background watch" \
  "$(grep -c "^✓ SWITCHED BACK TO CLOUDFLARE'S SHARED CERTIFICATE: example.com's own certificate is deleted" "${WORK}/out"):$(grep -c 'Background check: running until' "${WORK}/out"):$(watches)" "1:1:1"
origin_pull_disable example.com > "${WORK}/out" 2>&1
check "switching back again is refused" "$?:$(grep -c '^✗ NOT SWITCHED BACK: example.com is already switching back' "${WORK}/out")" "1:1"
origin_pull_disable other.com > "${WORK}/out" 2>&1
check "a site with the shared certificate: nothing to switch back" "$?:$(grep -c 'already uses Cloudflare' "${WORK}/out")" "1:1"

echo "The menu's view of a site"
printf '200\n200\n200\n' > "${WORK}/codes"
origin_pull_report example.com > "${WORK}/out"
check "switching back: where it stands, the check, the watch, what happens next" \
  "$(cut -c3-8 "${WORK}/out" | tr -d ' ' | paste -sd',' -)" "Now:,Check:,Watch:,Next:"
check "the site answers through Cloudflare, and the menu is told" \
  "$(grep -c '^  Check: *the site answers through Cloudflare (HTTP 200)$' "${WORK}/out"):${ORIGIN_PULL_REFUSED}" "1:0"
check "the watch is running" "$(grep -c '^  Watch: *running until' "${WORK}/out")" "1"
since="$(origin_pull_get example.com SINCE)"
check "next: the daily maintenance after the 24 hours" "$(grep -c "^  Next: *the daily maintenance after $(date -d "@$((since + 86400))" '+%Y-%m-%d %H:%M') makes Nginx accept only Cloudflare's shared certificate$" "${WORK}/out")" "1"
ES_ORIGIN_PULL_NOW=$((since + 86400 * 2)) origin_pull_report example.com > "${WORK}/out"
check "once the 24 hours are over: the next daily maintenance" "$(grep -c "^  Next: *the next daily maintenance (the 24 hours ended $(date -d "@$((since + 86400))" '+%Y-%m-%d %H:%M')) makes" "${WORK}/out")" "1"
printf '400\n200\n400\n' > "${WORK}/codes"
origin_pull_report example.com > "${WORK}/out"
check "refused: it says so, and the menu is told" "$(grep -c '^  Check: *REFUSED: 2 of 3 requests through Cloudflare got HTTP 400' "${WORK}/out"):${ORIGIN_PULL_REFUSED}" "1:1"
printf '000\n000\n000\n' > "${WORK}/codes"
origin_pull_report other.com > "${WORK}/out"
check "a site on the shared certificate, no request completing: no watch or next line" \
  "$(cut -c3-8 "${WORK}/out" | tr -d ' ' | paste -sd',' -):$(grep -c 'no answer: none of 3 requests' "${WORK}/out"):${ORIGIN_PULL_REFUSED}" "Now:,Check::1:0"

echo "Starting the background watch"
systemd-run() { printf '%s\n' "$@" > "${WORK}/systemd-run"; }
real_start_watch example.com
check "a systemd unit of its own, named after the site" "$(sed -n '3,4p' "${WORK}/systemd-run" | paste -sd' ' -)" "--unit es-origin-pull-watch-example.com"
# shellcheck disable=SC2016 # the literal command line
check "it runs origin_pull_watch for the site" "$(sed -n 7p "${WORK}/systemd-run" | grep -c 'origin_pull_watch "$1"'):$(sed -n 9p "${WORK}/systemd-run")" "1:example.com"
check "the menu sees it running for 30 minutes" \
  "$(origin_pull_get example.com WATCH_RESULT):$(( $(origin_pull_get example.com WATCH_UNTIL) - $(origin_pull_now) ))" "running:1800"
unset -f systemd-run

echo "The background watch"
WATCH_LOG="$(origin_pull_log example.com)"
printf '200\n400\n400\n200\n200\n200\n' > "${WORK}/codes"
aop_history > /dev/null
ORIGIN_PULL_WATCH_CHECKS=6 ORIGIN_PULL_WATCH_SECONDS=0 origin_pull_watch example.com
check "two refused checks in a row: Authenticated Origin Pulls off and on, zone-level on" "$(aop_history)" "${TOGGLED}"
check "every check is logged" "$(grep -c 'Check [0-9]*: HTTP [0-9]*$' "${WATCH_LOG}")" "6"
check "the outcome is kept for the menu, nothing pending" \
  "$(origin_pull_get example.com WATCH_RESULT):$(origin_pull_get example.com RESTORE_PENDING)" "2 refused checks; answered again after 1 switch(es) of Authenticated Origin Pulls:"
check "and the menu shows it" "$(origin_pull_watch_status example.com | sed 's/^finished at [0-9]*:[0-9]*: //; s/ (.*//')" \
  "2 refused checks; answered again after 1 switch(es) of Authenticated Origin Pulls"
: > "${WATCH_LOG}"
printf '400\n%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 > "${WORK}/codes"
ORIGIN_PULL_WATCH_CHECKS=12 ORIGIN_PULL_WATCH_SECONDS=0 origin_pull_watch example.com
check "refused throughout: at most 5 switches, then the daily maintenance is left to retry" \
  "$(aop_history | grep -o 'account-wide on' | wc -l | tr -d ' '):$(grep -c 'Still refused after 5 switches' "${WATCH_LOG}"):$(origin_pull_get example.com RESTORE_PENDING)" "5:1:1"
ORIGIN_PULL_WATCH_CHECKS=3 ORIGIN_PULL_WATCH_SECONDS=0 origin_pull_watch other.com
check "a site that is not switching back: the watch stops" "$(grep -c 'Stopped' "$(origin_pull_log other.com)")" "1"

echo "The menu's retry when the site is refused"
echo 9 > "${WORK}/answer-fails"
origin_pull_retry_shared example.com > "${WORK}/out" 2>&1
check "still refused after 4 tries: it says so, the retry is noted, the watch keeps trying" \
  "$?:$(grep -c '^✗ STILL REFUSED: Cloudflare presents no client certificate to example.com after 4 tries' "${WORK}/out"):$(origin_pull_get example.com RESTORE_PENDING):$(watches)" "1:1:1:1"
rm -f "${WORK}/answer-fails"
aop_history > /dev/null
origin_pull_retry_shared example.com > "${WORK}/out" 2>&1
check "the site answers after the switch: it says so, nothing pending, the watch started" \
  "$?:$(grep -c '^✓ CLOUDFLARE PRESENTS ITS SHARED CERTIFICATE AGAIN: example.com answers' "${WORK}/out"):$(origin_pull_get example.com RESTORE_PENDING):$(watches):$(aop_history)" "0:1::1:${TOGGLED}"
check "the retry switches at once, with no wait first" "$(grep -c 'Waiting' "${WORK}/out")" "0"
origin_pull_retry_shared other.com > "${WORK}/out" 2>&1
check "a site on the shared certificate without a Cloudflare zone here: said so" "$?:$(grep -c '^✗ NOT RETRIED: no active Cloudflare zone named other.com' "${WORK}/out")" "1:1"

echo "Switching back when the first switch is too early (the delete has not taken effect)"
since="$(origin_pull_get example.com SINCE)"
ES_ORIGIN_PULL_NOW=$((since + 86400)) origin_pull_daily > /dev/null 2>&1
origin_pull_enable example.com > /dev/null 2>&1
echo 1 > "${WORK}/answer-fails"
aop_history > /dev/null
origin_pull_disable example.com > "${WORK}/out" 2>&1
check "the site still refused after the first switch: switched again, then done" \
  "$?:$(aop_history):$(origin_pull_get example.com PHASE):$(grep -c 'try 2 of 4' "${WORK}/out"):$(grep -c 'The site answers through Cloudflare' "${WORK}/out")" \
  "0:${TOGGLED},${TOGGLED}:disabling:1:1"

echo "Switching back when the site stays refused: its own certificate goes back up"
since="$(origin_pull_get example.com SINCE)"
ES_ORIGIN_PULL_NOW=$((since + 86400)) origin_pull_daily > /dev/null 2>&1
origin_pull_enable example.com > /dev/null 2>&1
uploads="$(cat "${CFD}/uploads")"
echo 9 > "${WORK}/answer-fails"
aop_history > /dev/null
watches > /dev/null
origin_pull_disable example.com > "${WORK}/out" 2>&1
check "four tries, then a last line that says the site uses its own certificate again" \
  "$?:$(grep -c 'try . of 4' "${WORK}/out"):$(grep -c '^✗ NOT SWITCHED BACK: Cloudflare presented no client certificate after 4 tries' "${WORK}/out"):$(watches)" "1:4:1:0"
check "a new certificate is uploaded; in transition again, both CAs trusted, no retry pending" \
  "$(origin_pull_get example.com PHASE):$(origin_pull_get example.com CERT_ID):$(origin_pull_get example.com RESTORE_PENDING):$(all_trust)" \
  "transition:cert-$((uploads + 1))::${BOTH} ${BOTH} ${BOTH}"
check "and AOP is switched on again, the account-wide setting and zone-level" \
  "$(aop_history | awk -F, '{ print $(NF - 1) "," $NF }')" "account-wide on,zone-level true"
rm -f "${WORK}/answer-fails"
origin_pull_disable example.com > "${WORK}/out" 2>&1
check "switching back later works" "$?:$(origin_pull_get example.com PHASE)" "0:disabling"

echo "Switching back when Cloudflare does not take the account-wide setting back on"
since="$(origin_pull_get example.com SINCE)"
ES_ORIGIN_PULL_NOW=$((since + 86400)) origin_pull_daily > /dev/null 2>&1
origin_pull_enable example.com > /dev/null 2>&1
touch "${CFD}/toggle-fails" "${CFD}/reject"
watches > /dev/null
origin_pull_disable example.com > "${WORK}/out" 2>&1
check "and the re-upload refused too: it says so and what to do, the retry is noted, the watch keeps trying" \
  "$?:$(grep -c '^✗ NOT SWITCHED BACK, AND THE SITE IS REFUSED' "${WORK}/out"):$(grep -c 'Authenticated Origin Pulls (off, then on)' "${WORK}/out"):$(origin_pull_get example.com RESTORE_PENDING):$(grep -c 'try . of 4' "${WORK}/out"):$(watches)" "1:1:1:1:4:1"
rm -f "${CFD}/reject"
check "the status line says Cloudflare presents no certificate yet" "$(origin_pull_status example.com | cut -c1-70)" "switching back, but Cloudflare presents no client certificate yet: the"
since="$(origin_pull_get example.com SINCE)"
ES_ORIGIN_PULL_NOW=$((since + 86400 * 2)) origin_pull_daily > "${WORK}/out" 2>&1
check "the daily job retries; still failing: both CAs stay trusted" "$?:$(origin_pull_get example.com RESTORE_PENDING):$(trust "${VH}")" "1:1:${BOTH}"
rm -f "${CFD}/toggle-fails"
aop_history > /dev/null
ES_ORIGIN_PULL_NOW=$((since + 86400 * 3)) origin_pull_daily > "${WORK}/out" 2>&1
check "the next retry switches Cloudflare back; the 24 hours start again" \
  "$?:$(origin_pull_get example.com RESTORE_PENDING):$(aop_history):$(origin_pull_get example.com SINCE):$(trust "${VH}")" \
  "0::${TOGGLED}:$((since + 86400 * 3)):${BOTH}"
ES_ORIGIN_PULL_NOW=$((since + 86400 * 4)) origin_pull_daily > "${WORK}/out" 2>&1
check "and 24 hours later the switch back finishes" "$?:$(trust "${VH}"):$([[ -e "${OP}/example.com" ]] && echo left)" "0:${SHARED}:"

echo "Create and Import Domain: a zone with an origin certificate from another server"
rm -rf "${OP}/example.com"
reset_vhosts
echo active > "${CFD}/certs/old.status"; echo "CN=EngineScript Origin Pull CA example.com" > "${CFD}/certs/old.issuer"
echo active > "${CFD}/certs/manual.status"; echo "CN=Someone else" > "${CFD}/certs/manual.issuer"
aop_history > /dev/null
origin_pull_reset_zone example.com zone1 > "${WORK}/out"
check "the EngineScript certificate is deleted" "$([[ -f "${CFD}/certs/old.status" ]] && echo still):$(grep -c 'Removed an EngineScript origin certificate' "${WORK}/out")" ":1"
check "any other is kept, with a warning" "$([[ -f "${CFD}/certs/manual.status" ]] && echo kept):$(grep -c 'another zone-level client certificate' "${WORK}/out")" "kept:1"
check "Cloudflare is switched back to its shared certificate, once after each wait (no site to check yet)" "$(aop_history):$(grep -c 'switched back to its shared certificate' "${WORK}/out")" "${TOGGLED_4}:1"
origin_pull_reset_zone example.com zone1 > "${WORK}/out"
check "a zone with only another certificate: nothing switched" "$(aop_history)" ""
rm -f "${CFD}"/certs/manual.*

echo "Remove Domain"
origin_pull_enable example.com > /dev/null 2>&1
id="$(origin_pull_get example.com CERT_ID)"
aop_history > /dev/null
origin_pull_forget example.com > "${WORK}/out" 2>&1
check "the certificate is deleted from the zone and the keys are gone" \
  "$([[ -f "${CFD}/certs/${id}.status" ]] && echo still):$([[ -e "${OP}/example.com" ]] && echo left)" ":"
check "and the zone is switched back to the shared certificate, once after each wait" "$(aop_history)" "${TOGGLED_4}"
origin_pull_forget other.com > "${WORK}/out" 2>&1
check "a site without one: nothing to do" "$?:$(wc -c < "${WORK}/out" | tr -d ' ')" "0:0"

echo "Where it is wired in"
check "the daily maintenance runs the job" "$(grep -c 'functions/cron/origin-pull-check.sh' "${REPO_ROOT}/scripts/functions/cron/daily-maintenance.sh")" "1"
check "the job calls origin_pull_daily" "$(grep -c '^origin_pull_daily$' "${REPO_ROOT}/scripts/functions/cron/origin-pull-check.sh")" "1"
check "Remove Domain calls origin_pull_forget" "$(grep -c 'origin_pull_forget "${DOMAIN}"' "${REPO_ROOT}/scripts/functions/shared/enginescript-shared-vhost.sh")" "1"
check "Create and Import Domain call origin_pull_reset_zone" "$(grep -c 'origin_pull_reset_zone "${DOMAIN}" "${ZONE_ID}"' "${REPO_ROOT}/scripts/functions/shared/enginescript-shared-vhost.sh")" "1"
check "Create Domain switches zone-level AOP on in every case" \
  "$(grep -c 'ORIGIN_PULL_ZONE_RESET' "${REPO_ROOT}/scripts/functions/shared/enginescript-shared-vhost.sh"):$(grep -c '^      cf_apply "${ZONE_ID}" "Authenticated Origin Pulls (zone): on"' "${REPO_ROOT}/scripts/functions/shared/enginescript-shared-vhost.sh")" "0:1"
check "a staging copy calls origin_pull_apply_to_vhost" "$(grep -c 'origin_pull_apply_to_vhost "${DOMAIN}" "${VHOST}"' "${REPO_ROOT}/scripts/functions/vhost/vhost-staging.sh")" "1"
check "the menu offers it" "$(grep -c '"Cloudflare Origin Certificate (Own ML-DSA-44 or Shared)"' "${REPO_ROOT}/scripts/menu/domain-configuration-tools-menu.sh")" "2"
check "the menu shows the report and offers the retry" \
  "$(grep -c 'origin_pull_report "${site}"' "${REPO_ROOT}/scripts/menu/domain-configuration-tools-menu.sh"):$(grep -c 'origin_pull_retry_shared "${site}"' "${REPO_ROOT}/scripts/menu/domain-configuration-tools-menu.sh")" "1:2"

echo ""
echo "Passed: ${TESTS_PASSED}, failed: ${TESTS_FAILED}"
[[ "${TESTS_FAILED}" -eq 0 ]]
