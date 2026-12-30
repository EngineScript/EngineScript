#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript CI Test: One-Time Upgrades
#----------------------------------------------------------------------------------
# run_once must run a one-time upgrade only until it succeeds, record it in
# upgrades-done.conf (once, by its exact name), and leave a failed one unrecorded so the next
# update tries it again. Every name in normal-auto-upgrade.sh's ONE_TIME_UPGRADES must be a
# function in enginescript-upgrades.sh, or the upgrade would fail on every update.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
export ENGINESCRIPT_UPGRADES_DONE_FILE="${WORK}/var/lib/enginescript/upgrades-done.conf"

source "${REPO_ROOT}/scripts/functions/shared/enginescript-common.sh"
# shellcheck source=scripts/functions/shared/enginescript-upgrades.sh
source "${REPO_ROOT}/scripts/functions/shared/enginescript-upgrades.sh"

TESTS_PASSED=0
# dpkg-query's status of an installed package
INSTALLED="install ok installed"
TESTS_FAILED=0

pass() {
  echo "  PASSED: $1"
  TESTS_PASSED=$((TESTS_PASSED + 1))
}

fail() {
  echo "  FAILED: $1" >&2
  TESTS_FAILED=$((TESTS_FAILED + 1))
}

# Usage: check "<description>" "<actual>" "<expected>"
check() {
  if [[ "$2" == "$3" ]]; then
    pass "$1"
  else
    fail "$1 (expected '$3', got '$2')"
  fi
}

RUNS=0
es_test_upgrade() { RUNS=$((RUNS + 1)); }
es_test_failing_upgrade() { RUNS=$((RUNS + 1)); return 1; }

echo "A new upgrade"
check "not done before it runs" "$(upgrade_is_done es_test_upgrade && echo recorded || echo missing)" "missing"
run_once es_test_upgrade
check "it runs" "${RUNS}" "1"
check "it is recorded" "$(cat "${ENGINESCRIPT_UPGRADES_DONE_FILE}")" "es_test_upgrade"
check "the record can be read by everyone, written by its owner" "$(stat -c %a "${ENGINESCRIPT_UPGRADES_DONE_FILE}")" "644"

echo "The same upgrade on the next update"
run_once es_test_upgrade
check "it does not run again" "${RUNS}" "1"
record_upgrade_done es_test_upgrade
check "recording it again adds no line" "$(wc -l < "${ENGINESCRIPT_UPGRADES_DONE_FILE}" | tr -d ' ')" "1"

echo "A failing upgrade"
RUNS=0
status=0
run_once es_test_failing_upgrade 2> "${WORK}/err.log" || status=$?
check "run_once reports the failure" "${status}" "1"
check "the error names the upgrade" "$(grep -c 'es_test_failing_upgrade did not finish' "${WORK}/err.log")" "1"
check "it is not recorded" "$(upgrade_is_done es_test_failing_upgrade && echo recorded || echo missing)" "missing"
run_once es_test_failing_upgrade 2> /dev/null || true
check "it runs again on the next update" "${RUNS}" "2"

echo "Names match exactly"
check "a longer name does not count" "$(upgrade_is_done es_test_upgrade_v2 && echo recorded || echo missing)" "missing"
check "a shorter name does not count" "$(upgrade_is_done es_test && echo recorded || echo missing)" "missing"

echo "normal-auto-upgrade.sh"
# The list as Bash reads it: entries of "<function>|<description>"
ONE_TIME_UPGRADES=()
eval "$(sed -n '/^ONE_TIME_UPGRADES=(/,/^)/p' "${REPO_ROOT}/scripts/functions/auto-upgrade/normal-auto-upgrade.sh")"
check "lists one-time upgrades" "$([[ "${#ONE_TIME_UPGRADES[@]}" -gt 0 ]] && echo yes || echo no)" "yes"
upgrades=()
for upgrade_entry in "${ONE_TIME_UPGRADES[@]}"; do
  upgrade="${upgrade_entry%%|*}"
  upgrades+=("${upgrade}")
  check "${upgrade} is a function" "$(declare -F "${upgrade}" > /dev/null && echo yes || echo no)" "yes"
  check "${upgrade} has a description" "$([[ "${upgrade_entry}" == *"|"*[![:space:]]* ]] && echo yes || echo no)" "yes"
done
check "no upgrade is listed twice" "$(printf '%s\n' "${upgrades[@]}" | sort | uniq -d | wc -l | tr -d ' ')" "0"

echo "remove_site_list_variable_sources"
# A site list from the old template, with two sites added
cat > "${WORK}/sites.sh" << 'EOF'
#!/usr/bin/env bash
# EngineScript Variables
source /usr/local/bin/enginescript/enginescript-variables.txt || { echo "Error: Failed to source /usr/local/bin/enginescript/enginescript-variables.txt" >&2; exit 1; }
source /home/EngineScript/enginescript-install-options.txt || { echo "Error: Failed to source /home/EngineScript/enginescript-install-options.txt" >&2; exit 1; }

# Tasks to be performed on the following sites
SITES=(
"example.com"
"example.co.uk"
)
EOF
ES_SITES_LIST="${WORK}/sites.sh" remove_site_list_variable_sources
check "the variables and install options lines are gone" "$(grep -c 'enginescript-variables.txt\|enginescript-install-options.txt\|# EngineScript Variables' "${WORK}/sites.sh")" "0"
SITES=()
# shellcheck source=/dev/null
source "${WORK}/sites.sh"
check "the sites stay" "${SITES[*]}" "example.com example.co.uk"
ES_SITES_LIST="${WORK}/sites.sh" remove_site_list_variable_sources
check "running it again changes nothing" "$(grep -c '"example' "${WORK}/sites.sh")" "2"
ES_SITES_LIST="${WORK}/missing.sh" remove_site_list_variable_sources
check "a server without a site list is fine, and gets none" "$?:$([[ -e "${WORK}/missing.sh" ]] && echo created || echo absent)" "0:absent"
SITES=()
# shellcheck source=/dev/null
source "${REPO_ROOT}/scripts/functions/cron/sites.sh"
check "the template only sets an empty SITES" "${#SITES[@]}:$(grep -c '^source' "${REPO_ROOT}/scripts/functions/cron/sites.sh")" "0:0"

echo "migrate_nginx_php_cache_control"
# The two files as the previous version installed them: the current ones without the fix
mkdir -p "${WORK}/nginx"
old_nginx_files() {
  local globals="${REPO_ROOT}/config/etc/nginx/globals"
  # shellcheck disable=SC2016  # an Nginx line, matched as text
  head -n "$(grep -n -x -F 'expires $expires;' "${globals}/map-expires.conf" | cut -d: -f1)" "${globals}/map-expires.conf" > "${WORK}/nginx/map-expires.conf"
  sed '/^# Keep the Cache-Control that WordPress sends/,/^$/d' "${globals}/php-fpm.conf" > "${WORK}/nginx/php-fpm.conf"
}
old_nginx_files
check "the old files have no fix" "$(cat "${WORK}/nginx/"*.conf | grep -c 'es_php_expires')" "0"
NGINX_T=0
RELOADS=0
nginx() { return "${NGINX_T}"; }
systemctl() { [[ "$1" == "reload" ]] && RELOADS=$((RELOADS + 1)); return 0; }
ES_NGINX_GLOBALS="${WORK}/nginx" migrate_nginx_php_cache_control > /dev/null
check "php-fpm.conf now matches the current file" \
  "$(diff -q "${WORK}/nginx/php-fpm.conf" "${REPO_ROOT}/config/etc/nginx/globals/php-fpm.conf" > /dev/null && echo same || echo different)" "same"
check "map-expires.conf now matches the current file" \
  "$(diff -q "${WORK}/nginx/map-expires.conf" "${REPO_ROOT}/config/etc/nginx/globals/map-expires.conf" > /dev/null && echo same || echo different)" "same"
check "Nginx reloads once" "${RELOADS}" "1"
check "no backup files are left" "$(find "${WORK}/nginx" -name '*.pre-cache-control' | wc -l | tr -d ' ')" "0"
ES_NGINX_GLOBALS="${WORK}/nginx" migrate_nginx_php_cache_control > /dev/null
check "running it again changes nothing" "$(grep -c 'es_php_expires' "${WORK}/nginx/php-fpm.conf"):${RELOADS}" "1:1"
old_nginx_files
cp "${WORK}/nginx/php-fpm.conf" "${WORK}/php-fpm.conf.before"
NGINX_T=1
status=0
ES_NGINX_GLOBALS="${WORK}/nginx" migrate_nginx_php_cache_control > /dev/null 2>&1 || status=$?
check "a failed nginx -t reports the failure" "${status}" "1"
check "a failed nginx -t puts php-fpm.conf back" \
  "$(diff -q "${WORK}/nginx/php-fpm.conf" "${WORK}/php-fpm.conf.before" > /dev/null && echo same || echo different)" "same"
check "a failed nginx -t puts map-expires.conf back" "$(grep -c 'es_php_expires' "${WORK}/nginx/map-expires.conf")" "0"
check "a failed nginx -t does not reload Nginx" "${RELOADS}" "1"
unset -f nginx systemctl
ES_NGINX_GLOBALS="${WORK}/none" migrate_nginx_php_cache_control
check "a server without the files is fine, and gets none" "$?:$([[ -e "${WORK}/none" ]] && echo created || echo absent)" "0:absent"

echo "migrate_nginx_feed_cookies"
FEED_CONF="${WORK}/feed/fcgi-cached.conf"
mkdir -p "${WORK}/feed"
# The file as it was from 2026-11-08: the rewrite before php-fpm.conf
old_feed_file() {
  cat > "${FEED_CONF}" << 'EOF'
location / {
  rewrite ^/old$ /new break;
  try_files $uri $uri/ /index.php?$args;
}

location @es_feed {
  # A comment
  rewrite ^ /index.php break;
  include /etc/nginx/globals/php-fpm.conf;
  fastcgi_cache_valid 200 30m;
}

location @other {
  rewrite ^ /index.php break;
}
EOF
}
run_feed_upgrade() {
  local status=0
  ES_NGINX_GLOBALS="${WORK}/feed" migrate_nginx_feed_cookies > /dev/null 2>&1 || status=$?
  echo "${status}:${RELOADS}"
}
feed_is_unsafe() { if nginx_feed_skips_cookie_rule "$1"; then echo unsafe; else echo safe; fi; }
NGINX_T=0
RELOADS=0
nginx() { return "${NGINX_T}"; }
systemctl() { [[ "$1" == "reload" ]] && RELOADS=$((RELOADS + 1)); return 0; }
old_feed_file
check "the old order is recognized, and the current file is safe" \
  "$(feed_is_unsafe "${FEED_CONF}") $(feed_is_unsafe "${REPO_ROOT}/config/etc/nginx/globals/fcgi-cached.conf")" "unsafe safe"
ES_NGINX_GLOBALS="${WORK}/feed" migrate_nginx_feed_cookies > /dev/null
check "the rewrite moves below php-fpm.conf, and Nginx reloads once" "$(feed_is_unsafe "${FEED_CONF}"):${RELOADS}" "safe:1"
check "the feed location keeps all its lines" \
  "$(sed -n '/@es_feed/,/^}/p' "${FEED_CONF}" | sed 's/^ *//' | paste -sd'~' -)" \
  "location @es_feed {~# A comment~include /etc/nginx/globals/php-fpm.conf;~rewrite ^ /index.php break;~fastcgi_cache_valid 200 30m;~}"
check "other locations stay as they are" "$(grep -c 'break;' "${FEED_CONF}"):$(sed -n '/@other/,/^}/p' "${FEED_CONF}" | grep -c 'rewrite')" "3:1"
check "no backup file is left" "$(find "${WORK}/feed" -type f | wc -l | tr -d ' ')" "1"
cp "${FEED_CONF}" "${WORK}/feed.after"
ES_NGINX_GLOBALS="${WORK}/feed" migrate_nginx_feed_cookies > /dev/null
check "running it again changes nothing" "$(cmp "${FEED_CONF}" "${WORK}/feed.after" && echo same):${RELOADS}" "same:1"
old_feed_file
# shellcheck disable=SC2016  # an Nginx variable, as text
sed -i -e 's/^  rewrite ^ /\trewrite   ^ /' -e 's/@es_feed {/@es_feed  {\n  set $custom 1;/' "${FEED_CONF}"
ES_NGINX_GLOBALS="${WORK}/feed" migrate_nginx_feed_cookies > /dev/null
# shellcheck disable=SC2016  # an Nginx variable, as text
check "a file with the owner's own changes is fixed, and keeps them" "$(feed_is_unsafe "${FEED_CONF}"):$(grep -c 'set $custom 1;' "${FEED_CONF}"):${RELOADS}" "safe:1:2"
old_feed_file
cp "${FEED_CONF}" "${WORK}/feed.before"
NGINX_T=1
check "a failed nginx -t is reported, and does not reload Nginx" "$(run_feed_upgrade)" "1:2"
check "and puts the file back" "$(cmp "${FEED_CONF}" "${WORK}/feed.before" && find "${WORK}/feed" -type f | wc -l | tr -d ' ')" "1"
NGINX_T=0
printf 'location / {\n}\n' > "${FEED_CONF}"
check "a file without the feed location is left alone" "$(run_feed_upgrade)" "0:2"
unset -f nginx systemctl
rm -f "${FEED_CONF}"
check "a server without the file is fine" "$(run_feed_upgrade)" "0:2"

echo "migrate_nginx_authorization_cache"
AUTH_ROOT="${WORK}/auth"
AUTH_CONF="${AUTH_ROOT}/nginx.conf"
AUTH_MAPS="${AUTH_ROOT}/globals/map-cache.conf"
mkdir -p "${AUTH_ROOT}/globals"
# The two files as the previous version installed them: the current ones without the change
old_auth_files() {
  # shellcheck disable=SC2016  # an Nginx variable, as text
  sed 's/ \$es_http_authorization;$/;/' "${REPO_ROOT}/config/etc/nginx/nginx.conf" > "${AUTH_CONF}"
  awk '
    /^# Requests with an Authorization header skip the FastCGI cache/ { skip = 1; held = ""; next }
    skip && /^}/ { skip = 0; next }
    skip { next }
    held != "" { print held; held = "" }
    /^$/ { held = " "; next }
    { print }
    END { if (held != "") print "" }
  ' "${REPO_ROOT}/config/etc/nginx/globals/map-cache.conf" | sed 's/^ $//' > "${AUTH_MAPS}"
}
# "<exit status>:<reloads so far>". The reloads are counted in a file, since a check runs this
# in a subshell.
AUTH_RELOADS="${WORK}/auth-reloads"
: > "${AUTH_RELOADS}"
run_auth_upgrade() {
  local status=0
  ES_NGINX_ROOT="${AUTH_ROOT}" migrate_nginx_authorization_cache > /dev/null 2>&1 || status=$?
  echo "${status}:$(wc -l < "${AUTH_RELOADS}" | tr -d ' ')"
}
same_as() { if cmp -s "$1" "$2"; then echo same; else echo different; fi; }
auth_files() { find "${AUTH_ROOT}" -type f | wc -l | tr -d ' '; }
NGINX_T=0
NGINX_ACTIVE=0
nginx() { return "${NGINX_T}"; }
systemctl() {
  case "$1" in
    reload) echo reload >> "${AUTH_RELOADS}" ;;
    is-active) return "${NGINX_ACTIVE}" ;;
    *) ;;
  esac
  return 0
}
old_auth_files
check "the old files have no Authorization rule" "$(cat "${AUTH_CONF}" "${AUTH_MAPS}" | grep -c 'es_http_authorization' || true)" "0"
# shellcheck disable=SC2016  # an Nginx variable, as text
check "the current files have it in the map and in both cache lines" \
  "$(grep -c 'es_http_authorization' "${REPO_ROOT}/config/etc/nginx/globals/map-cache.conf"):$(grep -cE '^  fastcgi_(cache_bypass|no_cache) .*\$es_http_authorization;$' "${REPO_ROOT}/config/etc/nginx/nginx.conf")" "1:2"
check "the upgrade succeeds and reloads Nginx once" "$(run_auth_upgrade)" "0:1"
check "nginx.conf now matches the current file" "$(same_as "${AUTH_CONF}" "${REPO_ROOT}/config/etc/nginx/nginx.conf")" "same"
check "map-cache.conf now matches the current file" "$(same_as "${AUTH_MAPS}" "${REPO_ROOT}/config/etc/nginx/globals/map-cache.conf")" "same"
check "no backup files are left" "$(auth_files)" "2"
check "running it again changes nothing" "$(run_auth_upgrade):$(same_as "${AUTH_CONF}" "${REPO_ROOT}/config/etc/nginx/nginx.conf")" "0:1:same"

old_auth_files
cp "${AUTH_CONF}" "${WORK}/auth-conf.before"
cp "${AUTH_MAPS}" "${WORK}/auth-maps.before"
# shellcheck disable=SC2016  # an Nginx variable, as text
sed -i 's/^  fastcgi_cache_bypass \$skip_cache;$/  fastcgi_cache_bypass $skip_cache $my_rule;/' "${AUTH_CONF}"
cp "${AUTH_CONF}" "${WORK}/auth-conf.custom"
check "a cache line the owner changed is reported, and Nginx is not reloaded" "$(run_auth_upgrade)" "1:1"
check "and both files stay as they were" "$(same_as "${AUTH_CONF}" "${WORK}/auth-conf.custom"):$(same_as "${AUTH_MAPS}" "${WORK}/auth-maps.before"):$(auth_files)" "same:same:2"

cp "${WORK}/auth-conf.before" "${AUTH_CONF}"
NGINX_T=1
check "a failed nginx -t is reported, and does not reload Nginx" "$(run_auth_upgrade)" "1:1"
check "and puts both files back" "$(same_as "${AUTH_CONF}" "${WORK}/auth-conf.before"):$(same_as "${AUTH_MAPS}" "${WORK}/auth-maps.before"):$(auth_files)" "same:same:2"
NGINX_T=0

grep -v 'es_no_cache_setcookie {' "${WORK}/auth-maps.before" | sed '/^# Responses that set WooCommerce/,/^}/d' > "${AUTH_MAPS}"
# shellcheck disable=SC2016  # Nginx variables, as text
check "a map-cache.conf without the Set-Cookie map gets the map at its end" \
  "$(run_auth_upgrade):$(tail -n 4 "${AUTH_MAPS}" | head -n 1)" '0:2:map $http_authorization $es_http_authorization {'

old_auth_files
ES_NGINX_ROOT="${AUTH_ROOT}" migrate_nginx_authorization_cache > /dev/null
cp "${WORK}/auth-conf.before" "${AUTH_CONF}"
# shellcheck disable=SC2016  # an Nginx variable, as text
check "a server that has the map but not the cache lines gets only the lines" \
  "$(run_auth_upgrade):$(grep -c '^map \$http_authorization' "${AUTH_MAPS}"):$(same_as "${AUTH_CONF}" "${REPO_ROOT}/config/etc/nginx/nginx.conf")" "0:4:1:same"

old_auth_files
NGINX_ACTIVE=1
check "a stopped Nginx is not reloaded" "$(run_auth_upgrade):$(same_as "${AUTH_CONF}" "${REPO_ROOT}/config/etc/nginx/nginx.conf")" "0:4:same"
NGINX_ACTIVE=0
unset -f nginx systemctl
rm -rf "${AUTH_ROOT}"
check "a server without the files is fine, and gets none" "$(run_auth_upgrade):$([[ -e "${AUTH_ROOT}" ]] && echo created || echo absent)" "0:4:absent"

echo "migrate_nginx_pq_preference"
PQ_ROOT="${WORK}/pq"
# The key exchange files as EngineScript installed them from 2026-12-02 until 2026-12-07, before
# migrate_nginx_key_exchange_p384: the current ones with the earlier list and comment. This
# upgrade's result is checked against them, and the next upgrade starts from them.
PQ_TEMPLATES="${WORK}/pq-templates"
# p384_old_files <dir>: writes the two files of 2026-12-02 into <dir>
p384_old_files() {
  local dir="$1"
  mkdir -p "${dir}/ssl" "${dir}/admin"
  awk '
    /^# X25519MLKEM768 is a hybrid post-quantum key exchange/ {
      print "# X25519MLKEM768 is a hybrid post-quantum key exchange (OpenSSL 3.5 or newer). The \"/\" makes it"
      print "# a group of its own that OpenSSL prefers over the classical ones, so a client that sends an X25519"
      print "# or P-256 key share first but also offers X25519MLKEM768 is asked for that instead (one extra"
      print "# round trip). Cloudflare and current browsers send it first. Admin.localhost.conf, the default"
      print "# server, has the same line: Nginx takes this list from the default server."
      skip = 1; next
    }
    skip && /^#/ { next }
    { skip = 0; sub(/X25519MLKEM768\/P-384\/X25519;/, "X25519MLKEM768/X25519:P-256:P-384;"); print }
  ' "${REPO_ROOT}/config/etc/nginx/ssl/sslshared.conf" > "${dir}/ssl/sslshared.conf"
  sed 's#X25519MLKEM768/P-384/X25519;#X25519MLKEM768/X25519:P-256:P-384;#' "${REPO_ROOT}/config/etc/nginx/admin/admin.localhost.conf" > "${dir}/admin/admin.localhost.conf"
}
p384_old_files "${PQ_TEMPLATES}"
cp "${REPO_ROOT}/config/etc/nginx/nginx.conf" "${PQ_TEMPLATES}/nginx.conf"
PQ_FILES=(ssl/sslshared.conf admin/admin.localhost.conf nginx.conf)
# The three files as the version before that installed them: without the change
old_pq_files() {
  rm -rf "${PQ_ROOT}"
  mkdir -p "${PQ_ROOT}/ssl" "${PQ_ROOT}/admin"
  awk '
    /^# X25519MLKEM768 is a hybrid post-quantum key exchange/ { print "# X25519MLKEM768 is a hybrid post-quantum key exchange (OpenSSL 3.5 or newer)"; skip = 1; next }
    skip && /^#/ { next }
    { skip = 0; sub(/X25519MLKEM768\/X25519:P-256:P-384/, "X25519MLKEM768:X25519:P-256:P-384"); print }
  ' "${PQ_TEMPLATES}/ssl/sslshared.conf" > "${PQ_ROOT}/ssl/sslshared.conf"
  sed 's#X25519MLKEM768/X25519:P-256:P-384#X25519MLKEM768:X25519:P-256:P-384#' "${PQ_TEMPLATES}/admin/admin.localhost.conf" > "${PQ_ROOT}/admin/admin.localhost.conf"
  # shellcheck disable=SC2016  # Nginx variables, as text
  sed 's# \$ssl_curve'"'"';$#'"'"';#' "${PQ_TEMPLATES}/nginx.conf" > "${PQ_ROOT}/nginx.conf"
}
# "<exit status>:<reloads so far>"; the reloads are counted in a file, since a check runs this
# in a subshell
PQ_RELOADS="${WORK}/pq-reloads"
: > "${PQ_RELOADS}"
run_pq_upgrade() {
  local status=0
  ES_NGINX_ROOT="${PQ_ROOT}" migrate_nginx_pq_preference > /dev/null 2>&1 || status=$?
  echo "${status}:$(wc -l < "${PQ_RELOADS}" | tr -d ' ')"
}
# "same" for each of the three files that matches the one of 2026-12-02
pq_same() {
  local file out=""
  for file in "${PQ_FILES[@]}"; do
    if cmp -s "${PQ_ROOT}/${file}" "${PQ_TEMPLATES}/${file}"; then out+="same "; else out+="${file} "; fi
  done
  echo "${out% }"
}
pq_files() { find "${PQ_ROOT}" -type f | wc -l | tr -d ' '; }
NGINX_T=0
NGINX_ACTIVE=0
nginx() { return "${NGINX_T}"; }
systemctl() {
  case "$1" in
    reload) echo reload >> "${PQ_RELOADS}" ;;
    is-active) return "${NGINX_ACTIVE}" ;;
    *) ;;
  esac
  return 0
}
old_pq_files
check "the old files have the old list and no \$ssl_curve" \
  "$(grep -c 'X25519MLKEM768:X25519:P-256:P-384;' "${PQ_ROOT}/ssl/sslshared.conf" "${PQ_ROOT}/admin/admin.localhost.conf" | cut -d: -f2 | paste -sd' ' -):$(grep -c 'ssl_curve' "${PQ_ROOT}/nginx.conf" || true)" "1 1:0"
check "the upgrade succeeds and reloads Nginx once" "$(run_pq_upgrade)" "0:1"
check "all three files now match the ones of 2026-12-02" "$(pq_same)" "same same same"
check "no backup files are left" "$(pq_files)" "3"
check "running it again changes nothing" "$(run_pq_upgrade):$(pq_same)" "0:1:same same same"

old_pq_files
sed -i 's#ssl_ecdh_curve X25519MLKEM768:X25519:P-256:P-384;#ssl_ecdh_curve X25519MLKEM768:X25519;#' "${PQ_ROOT}/admin/admin.localhost.conf"
for f in "${PQ_FILES[@]}"; do cp "${PQ_ROOT}/${f}" "${WORK}/pq-before-$(basename "${f}")"; done
pq_unchanged() {
  local f out=""
  for f in "${PQ_FILES[@]}"; do
    if cmp -s "${PQ_ROOT}/${f}" "${WORK}/pq-before-$(basename "${f}")"; then out+="same "; else out+="${f} "; fi
  done
  echo "${out% }"
}
check "a key exchange line the owner changed is reported, and Nginx is not reloaded" "$(run_pq_upgrade)" "1:1"
check "and no file is changed" "$(pq_unchanged):$(pq_files)" "same same same:3"

old_pq_files
for f in "${PQ_FILES[@]}"; do cp "${PQ_ROOT}/${f}" "${WORK}/pq-before-$(basename "${f}")"; done
NGINX_T=1
check "a failed nginx -t is reported, and does not reload Nginx" "$(run_pq_upgrade)" "1:1"
check "and puts every file back" "$(pq_unchanged):$(pq_files)" "same same same:3"
NGINX_T=0

old_pq_files
# shellcheck disable=SC2016  # an Nginx variable, as text
sed -i 's#\$ssl_protocol \$ssl_cipher#$ssl_protocol $ssl_cipher $request_id#' "${PQ_ROOT}/nginx.conf"
cp "${PQ_ROOT}/nginx.conf" "${WORK}/pq-custom-nginx.conf"
check "a log format the owner changed is left as it is, and the key exchange still changes" \
  "$(run_pq_upgrade):$(cmp -s "${PQ_ROOT}/nginx.conf" "${WORK}/pq-custom-nginx.conf" && echo kept):$(grep -c 'X25519MLKEM768/X25519' "${PQ_ROOT}/ssl/sslshared.conf")" "0:2:kept:1"

old_pq_files
NGINX_ACTIVE=1
check "a stopped Nginx is not reloaded" "$(run_pq_upgrade):$(pq_same)" "0:2:same same same"
NGINX_ACTIVE=0

# Files that already have migrate_nginx_key_exchange_p384's list (the current ones), as on a
# server whose Nginx update wrote them before this upgrade ran, or where it runs again
rm -rf "${PQ_ROOT}"
mkdir -p "${PQ_ROOT}/ssl" "${PQ_ROOT}/admin"
cp "${REPO_ROOT}/config/etc/nginx/ssl/sslshared.conf" "${PQ_ROOT}/ssl/sslshared.conf"
cp "${REPO_ROOT}/config/etc/nginx/admin/admin.localhost.conf" "${PQ_ROOT}/admin/admin.localhost.conf"
cp "${REPO_ROOT}/config/etc/nginx/nginx.conf" "${PQ_ROOT}/nginx.conf"
check "files with the later P-384 list count as done: nothing changes, nothing reloads" \
  "$(run_pq_upgrade):$(cmp -s "${PQ_ROOT}/ssl/sslshared.conf" "${REPO_ROOT}/config/etc/nginx/ssl/sslshared.conf" \
    && cmp -s "${PQ_ROOT}/admin/admin.localhost.conf" "${REPO_ROOT}/config/etc/nginx/admin/admin.localhost.conf" && echo same)" "0:2:same"
# shellcheck disable=SC2016  # Nginx variables, as text
sed -i 's# \$ssl_curve'"'"';$#'"'"';#' "${PQ_ROOT}/nginx.conf"
check "with the later list, a log format without \$ssl_curve still gets it" \
  "$(run_pq_upgrade):$(cmp -s "${PQ_ROOT}/nginx.conf" "${REPO_ROOT}/config/etc/nginx/nginx.conf" && echo same)" "0:3:same"
unset -f nginx systemctl
rm -rf "${PQ_ROOT}"
check "a server without the files is fine, and gets none" "$(run_pq_upgrade):$([[ -e "${PQ_ROOT}" ]] && echo created || echo absent)" "0:3:absent"

echo "migrate_nginx_key_exchange_p384"
P384_ROOT="${WORK}/p384"
P384_TEMPLATES="${REPO_ROOT}/config/etc/nginx"
P384_FILES=(ssl/sslshared.conf admin/admin.localhost.conf)
old_p384_files() { rm -rf "${P384_ROOT}"; p384_old_files "${P384_ROOT}"; }
P384_RELOADS="${WORK}/p384-reloads"
: > "${P384_RELOADS}"
# "<exit status>:<reloads so far>"
run_p384_upgrade() {
  local status=0
  ES_NGINX_ROOT="${P384_ROOT}" migrate_nginx_key_exchange_p384 > /dev/null 2>&1 || status=$?
  echo "${status}:$(wc -l < "${P384_RELOADS}" | tr -d ' ')"
}
# For each file: "same" when it matches the current one, "before" when it is still the 2026-12-02 one
p384_state() {
  local file out=""
  for file in "${P384_FILES[@]}"; do
    if cmp -s "${P384_ROOT}/${file}" "${P384_TEMPLATES}/${file}"; then
      out+="same "
    elif cmp -s "${P384_ROOT}/${file}" "${PQ_TEMPLATES}/${file}"; then
      out+="before "
    else
      out+="${file} "
    fi
  done
  echo "${out% }"
}
p384_files() { find "${P384_ROOT}" -type f | wc -l | tr -d ' '; }
p384_lines() { grep -hE '^[[:space:]]*ssl_ecdh_curve ' "${P384_ROOT}/ssl/sslshared.conf" "${P384_ROOT}/admin/admin.localhost.conf" | sed 's/^[[:space:]]*//' | sort -u; }
NGINX_T=0
NGINX_ACTIVE=0
nginx() { return "${NGINX_T}"; }
systemctl() {
  case "$1" in
    reload) echo reload >> "${P384_RELOADS}" ;;
    is-active) return "${NGINX_ACTIVE}" ;;
    *) ;;
  esac
  return 0
}
old_p384_files
check "the old files have the list of 2026-12-02" "$(p384_lines):$(p384_state)" "ssl_ecdh_curve X25519MLKEM768/X25519:P-256:P-384;:before before"
check "the upgrade succeeds and reloads Nginx once" "$(run_p384_upgrade)" "0:1"
check "both files now match the current ones, sslshared.conf's comment included" "$(p384_state)" "same same"
check "the list is the hybrid exchange, then P-384, then X25519, without P-256" "$(p384_lines)" "ssl_ecdh_curve X25519MLKEM768/P-384/X25519;"
check "no backup files are left" "$(p384_files)" "2"
check "running it again changes nothing, and does not reload Nginx" "$(run_p384_upgrade):$(p384_state)" "0:1:same same"

old_p384_files
sed -i 's#ssl_ecdh_curve X25519MLKEM768/X25519:P-256:P-384;#ssl_ecdh_curve X25519MLKEM768/X25519;#' "${P384_ROOT}/admin/admin.localhost.conf"
for f in "${P384_FILES[@]}"; do cp "${P384_ROOT}/${f}" "${WORK}/p384-before-$(basename "${f}")"; done
p384_unchanged() {
  local f out=""
  for f in "${P384_FILES[@]}"; do
    if cmp -s "${P384_ROOT}/${f}" "${WORK}/p384-before-$(basename "${f}")"; then out+="same "; else out+="${f} "; fi
  done
  echo "${out% }"
}
check "a key exchange line the owner changed is reported, and Nginx is not reloaded" "$(run_p384_upgrade)" "1:1"
check "and no file is changed" "$(p384_unchanged):$(p384_files)" "same same:2"

old_p384_files
for f in "${P384_FILES[@]}"; do cp "${P384_ROOT}/${f}" "${WORK}/p384-before-$(basename "${f}")"; done
NGINX_T=1
check "a failed nginx -t is reported, and does not reload Nginx" "$(run_p384_upgrade)" "1:1"
check "and puts both files back" "$(p384_unchanged):$(p384_files)" "same same:2"
NGINX_T=0

old_p384_files
sed -i 's|^# round trip). Cloudflare and current browsers send it first.*|& Our own note.|' "${P384_ROOT}/ssl/sslshared.conf"
check "a comment line the owner changed is kept, and the key exchange still changes" \
  "$(run_p384_upgrade):$(grep -c 'Our own note' "${P384_ROOT}/ssl/sslshared.conf"):$(p384_lines)" "0:2:1:ssl_ecdh_curve X25519MLKEM768/P-384/X25519;"

old_p384_files
NGINX_ACTIVE=1
check "a stopped Nginx is not reloaded" "$(run_p384_upgrade):$(p384_state)" "0:2:same same"
NGINX_ACTIVE=0

# A server set up before 2026-12-02 gets both key exchange upgrades on one update, in their order
old_pq_files
check "after the post-quantum upgrade, a server set up before 2026-12-02 ends with the current files" \
  "$(ES_NGINX_ROOT="${PQ_ROOT}" migrate_nginx_pq_preference > /dev/null 2>&1 && ES_NGINX_ROOT="${PQ_ROOT}" migrate_nginx_key_exchange_p384 > /dev/null 2>&1 && echo ok):$(cmp -s "${PQ_ROOT}/ssl/sslshared.conf" "${P384_TEMPLATES}/ssl/sslshared.conf" && cmp -s "${PQ_ROOT}/admin/admin.localhost.conf" "${P384_TEMPLATES}/admin/admin.localhost.conf" && echo same)" "ok:same"
unset -f nginx systemctl
rm -rf "${P384_ROOT}" "${PQ_ROOT}"
check "a server without the files is fine, and gets none" "$(run_p384_upgrade):$([[ -e "${P384_ROOT}" ]] && echo created || echo absent)" "0:4:absent"

echo "migrate_nginx_block_hidden_files"
HIDDEN_DIR="${WORK}/hidden"
HIDDEN_MAPS="${HIDDEN_DIR}/map-cache.conf"
MAPS_TEMPLATE="${REPO_ROOT}/config/etc/nginx/globals/map-cache.conf"
HIDDEN_LINE='  "~/\.(?!well-known(?:/|$))"             2;'
mkdir -p "${HIDDEN_DIR}"
# The file before 2026-12-03: the current one without the hidden-file rule
old_maps_file() { grep -vxF -e "${HIDDEN_LINE}" "${MAPS_TEMPLATE}" > "${HIDDEN_MAPS}"; }
# Runs in this shell, not in $( ), so the reload count it raises is kept; RUN is its exit status
run_hidden_upgrade() {
  RUN=0
  ES_NGINX_GLOBALS="${HIDDEN_DIR}" migrate_nginx_block_hidden_files > /dev/null 2>&1 || RUN=$?
}
NGINX_T=0
RELOADS=0
nginx() { return "${NGINX_T}"; }
systemctl() { [[ "$1" == "reload" ]] && RELOADS=$((RELOADS + 1)); return 0; }
old_maps_file
check "the template has the rule once, and the old file has none" \
  "$(grep -cxF -e "${HIDDEN_LINE}" "${MAPS_TEMPLATE}"):$(grep -cxF -e "${HIDDEN_LINE}" "${HIDDEN_MAPS}" || true)" "1:0"
run_hidden_upgrade
check "it adds the rule, and Nginx reloads once" "${RUN}:${RELOADS}" "0:1"
check "the file is then the same as the template" "$(cmp -s "${HIDDEN_MAPS}" "${MAPS_TEMPLATE}" && echo same)" "same"
check "the rule is in the \$es_uploads_php map, below the uploads rule" \
  "$(sed -n '/^map \$uri \$es_uploads_php {/,/^}/p' "${HIDDEN_MAPS}" | grep -nxF -e "${HIDDEN_LINE}" | cut -d: -f1)" "10"
check "no backup file is left" "$(find "${HIDDEN_DIR}" -type f | wc -l | tr -d ' ')" "1"
run_hidden_upgrade
check "running it again changes nothing" "${RUN}:${RELOADS}:$(cmp -s "${HIDDEN_MAPS}" "${MAPS_TEMPLATE}" && echo same)" "0:1:same"
old_maps_file
printf '\n# The owner'"'"'s own map\nmap $host $es_custom {\n  default 0;\n}\n' >> "${HIDDEN_MAPS}"
run_hidden_upgrade
check "a file with the owner's own changes gets the rule, and keeps them" \
  "${RUN}:${RELOADS}:$(grep -cxF -e "${HIDDEN_LINE}" "${HIDDEN_MAPS}"):$(grep -c 'es_custom' "${HIDDEN_MAPS}")" "0:2:1:1"
old_maps_file
cp "${HIDDEN_MAPS}" "${WORK}/hidden.before"
NGINX_T=1
run_hidden_upgrade
check "a failed nginx -t is reported, and does not reload Nginx" "${RUN}:${RELOADS}" "1:2"
check "and puts the file back" "$(cmp -s "${HIDDEN_MAPS}" "${WORK}/hidden.before" && find "${HIDDEN_DIR}" -type f | wc -l | tr -d ' ')" "1"
NGINX_T=0
grep -v 'wp-content/uploads/\.\*' "${WORK}/hidden.before" > "${HIDDEN_MAPS}"
cp "${HIDDEN_MAPS}" "${WORK}/hidden.custom"
run_hidden_upgrade
check "a map without EngineScript's uploads rule is left alone, with an error" \
  "${RUN}:${RELOADS}:$(cmp -s "${HIDDEN_MAPS}" "${WORK}/hidden.custom" && echo same)" "1:2:same"
rm -f "${HIDDEN_MAPS}"
run_hidden_upgrade
check "a server without the file is fine" "${RUN}:${RELOADS}" "0:2"
# The rule's pattern against paths ($uri: decoded, without the query string). Nginx uses PCRE,
# as grep -P does.
HIDDEN_RE="$(sed -n 's/^  "~\(.*\)" *2;$/\1/p' <<< "${HIDDEN_LINE}")"
for path in /.env /.git/config /.git /wp-content/.htaccess /blog/.user.ini /.well-knownx /.well-known.bak; do
  check "refused: ${path}" "$(grep -cP -e "${HIDDEN_RE}" <<< "${path}" || true)" "1"
done
for path in /.well-known/acme-challenge/token /.well-known/traffic-advice /.well-known / /index.php /wp-content/uploads/a.b.jpg /file..jpg /wp-includes/js/jquery/jquery.min.js; do
  check "served: ${path}" "$(grep -cP -e "${HIDDEN_RE}" <<< "${path}" || true)" "0"
done

echo "migrate_nginx_block_sensitive_files"
SENS_DIR="${WORK}/sensitive"
SENS_MAPS="${SENS_DIR}/map-cache.conf"
SENS_WP_CONFIG='  "~*/wp-config\.php"                     2;'
SENS_UNSAFE_FIRST='  "~*\.(?:asc|aspx?|bak|bash|bat|blade(\.php)?|cfg|cgi|cmd|conf|csh|dll|dump|engine|env|exe|git(ignore)?|hg|inc|info|ini|install|jsp|log|lua|make|md|mdb|module|old|orig(inal)?|out|pem|pl|po|profile|py|rdf|save|sh|svn|swo|swp|test|theme|tpl|twig|woa|xtmpl)$" 2;'
mkdir -p "${SENS_DIR}"
# The map on $uri, as it is in a file
uri_map() { sed -n '/^map \$uri \$es_uploads_php {$/,/^}$/p' "$1"; }
# The file before 2026-12-04, with the option's rules where the template has them: the template
# without the always-on block (its two comment lines and four rules)
old_sensitive_file() {
  awk '
    /^  # Always on: backup and editor copies/ { skip = 1 }
    !skip { print }
    skip && index($0, "/wp-config") { skip = 0 }
  ' "${MAPS_TEMPLATE}" > "${SENS_MAPS}"
}
# The same file as servers have it before the next Nginx update: the map on $uri ends with the
# hidden-file rule (the option's rules are in the $request_uri map there)
old_layout_file() {
  old_sensitive_file
  cp "${SENS_MAPS}" "${SENS_MAPS}.tmp"
  ES_HIDDEN="${HIDDEN_LINE}" awk '
    /^map \$uri \$es_uploads_php \{$/ { in_map = 1 }
    in_map && /^}$/ { in_map = 0; drop = 0 }
    !drop { print }
    in_map && $0 == ENVIRON["ES_HIDDEN"] { drop = 1 }
  ' "${SENS_MAPS}.tmp" > "${SENS_MAPS}"
  rm -f "${SENS_MAPS}.tmp"
}
run_sensitive_upgrade() {
  RUN=0
  ES_NGINX_GLOBALS="${SENS_DIR}" NGINX_BLOCK_UNSAFE_FILES="${UNSAFE:-0}" migrate_nginx_block_sensitive_files > /dev/null 2>&1 || RUN=$?
}
NGINX_T=0
RELOADS=0
NGINX_ACTIVE=0
nginx() { return "${NGINX_T}"; }
systemctl() {
  case "$1" in
    is-active) return "${NGINX_ACTIVE}" ;;
    reload) RELOADS=$((RELOADS + 1)) ;;
  esac
  return 0
}
check "the template has the always-on rules once, in the map on \$uri, right below the hidden-file rule" \
  "$(uri_map "${MAPS_TEMPLATE}" | grep -nxF -e "${HIDDEN_LINE}" -e "${SENS_WP_CONFIG}" | cut -d: -f1 | paste -sd' ' -):$(grep -cxF -e "${SENS_WP_CONFIG}" "${MAPS_TEMPLATE}")" "10 16:1"
check "the \$request_uri map refuses nothing now (the option's rules moved to the map on \$uri)" \
  "$(sed -n '/^map \$request_uri \$es_request_uri {$/,/^}$/p' "${MAPS_TEMPLATE}" | grep -cE '^ *#?"[^"]*" +2;' || true)" "0"
check "nginx-block.conf no longer reads the \$request_uri map" \
  "$(grep -c 'es_request_uri' "${REPO_ROOT}/config/etc/nginx/globals/nginx-block.conf" || true)" "0"
old_sensitive_file
check "the old file has none of the always-on rules" "$(grep -cF -e '/wp-config\.php"' -e '\.sql(' -e '/error_log)' "${SENS_MAPS}" || true)" "0"
run_sensitive_upgrade
check "it adds the rules, and Nginx reloads once" "${RUN}:${RELOADS}" "0:1"
check "the file is then the same as the template" "$(cmp -s "${SENS_MAPS}" "${MAPS_TEMPLATE}" && echo same)" "same"
check "no backup file is left" "$(find "${SENS_DIR}" -type f | wc -l | tr -d ' ')" "1"
run_sensitive_upgrade
check "running it again changes nothing" "${RUN}:${RELOADS}:$(cmp -s "${SENS_MAPS}" "${MAPS_TEMPLATE}" && echo same)" "0:1:same"
NGINX_ACTIVE=1
old_sensitive_file
run_sensitive_upgrade
check "a stopped Nginx is not reloaded" "${RUN}:${RELOADS}:$(cmp -s "${SENS_MAPS}" "${MAPS_TEMPLATE}" && echo same)" "0:1:same"
NGINX_ACTIVE=0
old_sensitive_file
printf '\n# The owner'"'"'s own map\nmap $host $es_custom {\n  default 0;\n}\n' >> "${SENS_MAPS}"
run_sensitive_upgrade
check "a file with the owner's own changes gets the rules, and keeps them" \
  "${RUN}:${RELOADS}:$(grep -cxF -e "${SENS_WP_CONFIG}" "${SENS_MAPS}"):$(grep -c 'es_custom' "${SENS_MAPS}")" "0:2:1:1"
old_sensitive_file
cp "${SENS_MAPS}" "${WORK}/sensitive.before"
NGINX_T=1
run_sensitive_upgrade
check "a failed nginx -t is reported, and does not reload Nginx" "${RUN}:${RELOADS}" "1:2"
check "and puts the file back" "$(cmp -s "${SENS_MAPS}" "${WORK}/sensitive.before" && find "${SENS_DIR}" -type f | wc -l | tr -d ' ')" "1"
NGINX_T=0
grep -vxF -e "${HIDDEN_LINE}" "${WORK}/sensitive.before" > "${SENS_MAPS}"
cp "${SENS_MAPS}" "${WORK}/sensitive.custom"
run_sensitive_upgrade
check "a map without EngineScript's hidden-file rule is left alone, with an error" \
  "${RUN}:${RELOADS}:$(cmp -s "${SENS_MAPS}" "${WORK}/sensitive.custom" && echo same)" "1:2:same"

echo "migrate_nginx_block_sensitive_files with NGINX_BLOCK_UNSAFE_FILES=1"
UNSAFE=1
old_layout_file
check "the old layout has none of the option's rules in the map on \$uri" "$(uri_map "${SENS_MAPS}" | grep -c 'asc|aspx' || true)" "0"
run_sensitive_upgrade
check "it adds the always-on rules and the option's six, and Nginx reloads once" \
  "${RUN}:${RELOADS}:$(uri_map "${SENS_MAPS}" | grep -cE '^  "[^"]*" +2;')" "0:3:12"
check "the option's rules follow the last always-on rule, switched on" \
  "$(uri_map "${SENS_MAPS}" | grep -nxF -e "${SENS_WP_CONFIG}" -e "${SENS_UNSAFE_FIRST}" | cut -d: -f1 | paste -sd' ' -)" "16 18"
# The six rules as nginx-misc.sh switches them on in the template
sed -n '/^if \[\[ "${NGINX_BLOCK_UNSAFE_FILES}" == "1" \]\]; then$/,/^fi$/p' "${REPO_ROOT}/scripts/install/nginx/nginx-misc.sh" \
  | sed "s|/etc/nginx/globals/map-cache.conf|${WORK}/sensitive.misc|" > "${WORK}/sensitive-misc.sh"
cp "${MAPS_TEMPLATE}" "${WORK}/sensitive.misc"
NGINX_BLOCK_UNSAFE_FILES=1 bash -eu "${WORK}/sensitive-misc.sh"
check "they are the same six lines nginx-misc.sh switches on" \
  "$(diff <(uri_map "${SENS_MAPS}" | grep -E '^  "[^"]*" +2;' | tail -n 6) <(uri_map "${WORK}/sensitive.misc" | grep -E '^  "[^"]*" +2;' | tail -n 6) && echo same)" "same"
run_sensitive_upgrade
check "running it again changes nothing" "${RUN}:${RELOADS}" "0:3"
cp "${WORK}/sensitive.misc" "${SENS_MAPS}"
run_sensitive_upgrade
check "a file Update Nginx already wrote with the option on is left as it is" \
  "${RUN}:${RELOADS}:$(cmp -s "${SENS_MAPS}" "${WORK}/sensitive.misc" && echo same)" "0:3:same"
old_sensitive_file
cp "${SENS_MAPS}" "${WORK}/sensitive.optin"
UNSAFE=0
run_sensitive_upgrade
check "with the option off, the option's rules stay off" \
  "${RUN}:$(uri_map "${SENS_MAPS}" | grep -cxF -e "${SENS_UNSAFE_FIRST}" || true)" "0:0"
UNSAFE=1
cp "${MAPS_TEMPLATE}" "${SENS_MAPS}"
run_sensitive_upgrade
check "the option turned on later adds its rules once, below the always-on ones" \
  "${RUN}:$(uri_map "${SENS_MAPS}" | grep -cxF -e "${SENS_UNSAFE_FIRST}"):$(uri_map "${SENS_MAPS}" | grep -nxF -e "${SENS_UNSAFE_FIRST}" | cut -d: -f1)" "0:1:18"
UNSAFE=0
# nginx and systemctl stay defined: the tests below use them as they are
rm -f "${SENS_MAPS}"
run_sensitive_upgrade
check "a server without the file is fine" "${RUN}" "0"

# The always-on rules against paths ($uri: decoded, without the query string). "~*" is a
# case-insensitive PCRE, as grep -Pi is. The Site Exporter's download goes through
# /wp-admin/admin-post.php (PHP streams the .zip from a folder outside the site), so it stays
# served; its .sql.gz and .tar.gz parts are only inside that .zip.
mapfile -t SENS_RES < <(uri_map "${MAPS_TEMPLATE}" | awk '/^  # Always on: backup and editor copies/ { on = 1; next } on && /^$/ { exit } on' \
  | sed -n 's/^  "~\*\(.*\)" *2;$/\1/p')
check "four always-on patterns" "${#SENS_RES[@]}" "4"
sensitive_matches() {
  local re hits=0
  for re in "${SENS_RES[@]}"; do
    grep -qPi -e "${re}" <<< "$1" && hits=$((hits + 1))
  done
  echo "${hits}"
}
for path in /wp-config.php /WP-Config.PHP /wp-config.php.bak /wp-config.php~ /wp-config.php.save /wp-config.phpold \
  /blog/wp-config.php /index.php~ /wp-content/themes/x/functions.php.orig /x.swp /x.SWO /site.old /backup.sql /db/site.sql.gz \
  /x.sql.zst /x.sql.zip /x.SQL.XZ /wp-content/debug.log /wp-content/uploads/wc-logs/fatal-errors-2026-12-04-abc123.log \
  /error_log /wp-admin/error_log; do
  check "refused: ${path}" "$([[ "$(sensitive_matches "${path}")" -ge 1 ]] && echo refused || echo served)" "refused"
done
for path in / /index.php /wp-login.php /wp-config-sample.php /blog/ /catalog/ /changelog/ /backup/ /blog/sql-tips/ \
  /my-old-post/ /a.oldschool /x.sqlite /wp-content/uploads/2026/12/photo.jpg /sitemap.xml /wp-sitemap.xml /feed/ \
  /wp-content/plugins/x/readme.txt /wp-includes/js/jquery/jquery.min.js /wp-content/uploads/x.log.jpg /logs/ /error_log/x \
  /wp-admin/admin-post.php /example-com_enginescript_20261204-120000.zip; do
  check "served: ${path}" "$(sensitive_matches "${path}")" "0"
done

echo "migrate_nginx_early_data_off"
ED_ROOT="${WORK}/early-data"
ED_CONF="${ED_ROOT}/nginx.conf"
ED_FCGI="${ED_ROOT}/globals/fastcgi-modified.conf"
ED_CONF_TEMPLATE="${REPO_ROOT}/config/etc/nginx/nginx.conf"
ED_FCGI_TEMPLATE="${REPO_ROOT}/config/etc/nginx/globals/fastcgi-modified.conf"
mkdir -p "${ED_ROOT}/globals"
# The files before 2026-12-04: early data on, and HTTP_EARLY_DATA set from the map (or, before the
# map, from $ssl_early_data), each with its comment
old_early_data_files() {
  awk '
    /^  # TLS 1\.3 early data \(0-RTT\) is refused\./ { skip = 1 }
    skip && $0 == "  ssl_early_data off;" { print "  # SSL Early Data"; print "  ssl_early_data on;"; skip = 0; next }
    !skip { print }
  ' "${ED_CONF_TEMPLATE}" > "${ED_CONF}"
  ED_OLD_PARAM="${1:-map}" awk '
    /^# TLS 1\.3 early data \(0-RTT\): no fastcgi_param here\./ { skip = 1 }
    skip && /^# replace Cloudflare/ {
      print "# TLS 1.3 Early Data (0-RTT) replay protection"
      print "# Applications should return 425 Too Early for non-idempotent requests when this is \"1\"."
      if (ENVIRON["ED_OLD_PARAM"] == "map") {
        print "# $es_early_data (map-cache.conf) is 1 for Cloudflare'"'"'s Early-Data header and for early data"
        print "# on this server'"'"'s own TLS connection; a plain $ssl_early_data hid Cloudflare'"'"'s header"
        print "fastcgi_param  HTTP_EARLY_DATA    $es_early_data;"
      } else {
        print "fastcgi_param  HTTP_EARLY_DATA    $ssl_early_data;"
      }
      skip = 0; next
    }
    !skip { print }
  ' "${ED_FCGI_TEMPLATE}" > "${ED_FCGI}"
}
run_early_data_upgrade() {
  RUN=0
  ES_NGINX_ROOT="${ED_ROOT}" migrate_nginx_early_data_off > /dev/null 2>&1 || RUN=$?
}
early_data_same() {
  echo "$(cmp -s "${ED_CONF}" "${ED_CONF_TEMPLATE}" && echo same || echo nginx.conf) $(cmp -s "${ED_FCGI}" "${ED_FCGI_TEMPLATE}" && echo same || echo fastcgi-modified.conf)"
}
NGINX_T=0
RELOADS=0
NGINX_ACTIVE=0
check "the templates refuse early data and set no HTTP_EARLY_DATA (Cloudflare's header passes)" \
  "$(grep -cx '  ssl_early_data off;' "${ED_CONF_TEMPLATE}"):$(grep -c 'ssl_early_data on' "${ED_CONF_TEMPLATE}" || true):$(grep -cE '^fastcgi_param[[:space:]]+HTTP_EARLY_DATA' "${ED_FCGI_TEMPLATE}" || true)" "1:0:0"
check "no Nginx file uses the old \$es_early_data map" "$(grep -rl 'es_early_data' "${REPO_ROOT}/config/etc/nginx" | wc -l | tr -d ' ')" "0"
old_early_data_files map
check "the old files have early data on and the HTTP_EARLY_DATA line" \
  "$(grep -cx '  ssl_early_data on;' "${ED_CONF}"):$(grep -cE '^fastcgi_param +HTTP_EARLY_DATA +\$es_early_data;$' "${ED_FCGI}")" "1:1"
run_early_data_upgrade
check "it changes both files, and Nginx reloads once" "${RUN}:${RELOADS}" "0:1"
check "both files are then the same as the templates" "$(early_data_same)" "same same"
check "no backup file is left" "$(find "${ED_ROOT}" -type f | wc -l | tr -d ' ')" "2"
run_early_data_upgrade
check "running it again changes nothing" "${RUN}:${RELOADS}:$(early_data_same)" "0:1:same same"
old_early_data_files ssl
run_early_data_upgrade
check "a server from before the map (HTTP_EARLY_DATA from \$ssl_early_data) gets the same files" "${RUN}:${RELOADS}:$(early_data_same)" "0:2:same same"
old_early_data_files map
cp "${ED_FCGI_TEMPLATE}" "${ED_FCGI}"
run_early_data_upgrade
check "only nginx.conf changes when fastcgi-modified.conf is already new" "${RUN}:${RELOADS}:$(early_data_same)" "0:3:same same"
old_early_data_files map
cp "${ED_CONF_TEMPLATE}" "${ED_CONF}"
run_early_data_upgrade
check "only fastcgi-modified.conf changes when nginx.conf is already new" "${RUN}:${RELOADS}:$(early_data_same)" "0:4:same same"
NGINX_ACTIVE=1
old_early_data_files map
run_early_data_upgrade
check "a stopped Nginx is not reloaded" "${RUN}:${RELOADS}:$(early_data_same)" "0:4:same same"
NGINX_ACTIVE=0
old_early_data_files map
cp "${ED_CONF}" "${WORK}/ed-conf.before"
cp "${ED_FCGI}" "${WORK}/ed-fcgi.before"
NGINX_T=1
run_early_data_upgrade
check "a failed nginx -t is reported, and does not reload Nginx" "${RUN}:${RELOADS}" "1:4"
check "and puts both files back" \
  "$(cmp -s "${ED_CONF}" "${WORK}/ed-conf.before" && cmp -s "${ED_FCGI}" "${WORK}/ed-fcgi.before" && find "${ED_ROOT}" -type f | wc -l | tr -d ' ')" "2"
NGINX_T=0
sed -i 's/^  ssl_early_data on;$/  ssl_early_data on;  # the owner'"'"'s/' "${ED_CONF}"
cp "${ED_CONF}" "${WORK}/ed-conf.custom"
run_early_data_upgrade
check "an owner's own ssl_early_data line is left alone, with an error" \
  "${RUN}:${RELOADS}:$(cmp -s "${ED_CONF}" "${WORK}/ed-conf.custom" && cmp -s "${ED_FCGI}" "${WORK}/ed-fcgi.before" && echo same)" "1:4:same"
rm -rf "${ED_ROOT}"
run_early_data_upgrade
check "a server without the files is fine, and gets none" "${RUN}:${RELOADS}:$([[ -e "${ED_ROOT}" ]] && echo created || echo absent)" "0:4:absent"

echo "migrate_acme_sh_release"
ACME_CALLS="${WORK}/acme-calls"
update_acme_sh_release() { printf '%s\n' "$1" >> "${ACME_CALLS}"; }
migrate_acme_sh_release > /dev/null
ES_ACME_HOME="${WORK}/other-acme" migrate_acme_sh_release > /dev/null
check "it brings acme.sh to the pinned release (update_acme_sh_release), in /root/.acme.sh or ES_ACME_HOME" \
  "$(paste -sd' ' - < "${ACME_CALLS}")" "/root/.acme.sh ${WORK}/other-acme"
unset -f update_acme_sh_release
source "${REPO_ROOT}/scripts/functions/shared/enginescript-common.sh"

echo "migrate_acme_p384_keys"
KEYS_HOME="${WORK}/acme-keys"
mkdir -p "${KEYS_HOME}/old.test_ecc" "${KEYS_HOME}/high.test_ecc" "${KEYS_HOME}/done.test_ecc" "${KEYS_HOME}/bare.test_ecc"
printf "Le_Domain='old.test'\nLe_Alt='admin.old.test,*.old.test'\nLe_Keylength='ec-256'\nLe_ReloadCmd='systemctl reload nginx'\n" > "${KEYS_HOME}/old.test_ecc/old.test.conf"
printf "Le_Domain='high.test'\nLe_Keylength='ec-384'\n" > "${KEYS_HOME}/high.test_ecc/high.test.conf"
printf "Le_Domain='done.test'\nLe_Keylength='ec-384'\nLe_ForceNewDomainKey='1'\n" > "${KEYS_HOME}/done.test_ecc/done.test.conf"
printf "Le_Domain='bare.test'\n" > "${KEYS_HOME}/bare.test_ecc/bare.test.conf"
printf "[req_distinguished_name]\nLe_Keylength='ec-256'\n" > "${KEYS_HOME}/old.test_ecc/old.test.csr.conf"
chmod 600 "${KEYS_HOME}/old.test_ecc/old.test.conf"
cp "${KEYS_HOME}/done.test_ecc/done.test.conf" "${WORK}/done.before"
keys_of() { grep -E '^Le_(Keylength|ForceNewDomainKey)=' "$1" | sort | paste -sd' ' -; }
RUN=0
ES_ACME_HOME="${KEYS_HOME}" migrate_acme_p384_keys > /dev/null 2>&1 || RUN=$?
check "every site gets a P-384 key, new at each renewal, once" \
  "${RUN}:$(keys_of "${KEYS_HOME}/old.test_ecc/old.test.conf"):$(keys_of "${KEYS_HOME}/high.test_ecc/high.test.conf"):$(keys_of "${KEYS_HOME}/bare.test_ecc/bare.test.conf")" \
  "0:Le_ForceNewDomainKey='1' Le_Keylength='ec-384':Le_ForceNewDomainKey='1' Le_Keylength='ec-384':Le_ForceNewDomainKey='1' Le_Keylength='ec-384'"
check "the site's other settings and its file mode are kept" \
  "$(grep -c -e "^Le_Alt='admin.old.test,\*.old.test'$" -e "^Le_ReloadCmd='systemctl reload nginx'$" "${KEYS_HOME}/old.test_ecc/old.test.conf"):$(stat -c %a "${KEYS_HOME}/old.test_ecc/old.test.conf")" "2:600"
check "a site already set is left as it is, and acme.sh's other files are not touched" \
  "$(cmp -s "${KEYS_HOME}/done.test_ecc/done.test.conf" "${WORK}/done.before" && echo same):$(grep -c "ec-256" "${KEYS_HOME}/old.test_ecc/old.test.csr.conf")" "same:1"
cp "${KEYS_HOME}/old.test_ecc/old.test.conf" "${WORK}/old.after"
ES_ACME_HOME="${KEYS_HOME}" migrate_acme_p384_keys > /dev/null 2>&1 || RUN=$?
check "running it again changes nothing" "${RUN}:$(cmp -s "${KEYS_HOME}/old.test_ecc/old.test.conf" "${WORK}/old.after" && echo same)" "0:same"
RUN=0
ES_ACME_HOME="${WORK}/no-acme" migrate_acme_p384_keys > /dev/null 2>&1 || RUN=$?
check "a server without acme.sh certificates is fine" "${RUN}" "0"

echo "remove_high_security_ssl_option"
OPT_FILE="${WORK}/options.txt"
OPT_TEMPLATE="${REPO_ROOT}/config/home/enginescript-install-options.txt"
# The options file before 2026-12-04: the template with the HIGH_SECURITY_SSL block after Adminer
old_options_file() {
  awk -v value="${1:-0}" '
    { print }
    /^INSTALL_ADMINER=/ {
      getline; print
      print "## High Security SSL ##"
      print "# Controls the SSL certificate key length for all new domains."
      print "# 0 = Normal security (EC-256, 256-bit ECDSA certificate, fast and secure for most sites)"
      print "# 1 = High security (EC-384, 384-bit ECDSA certificate, stronger encryption, slightly slower, recommended for high-security environments)"
      print "# Nginx allows TLS 1.2 and TLS 1.3 either way."
      print "#"
      print "# If unsure, leave as 0. Set to 1 only if you require maximum SSL strength."
      print "HIGH_SECURITY_SSL=" value
      print ""
    }
  ' "${OPT_TEMPLATE}" > "${OPT_FILE}"
}
run_options_upgrade() {
  RUN=0
  ENGINESCRIPT_INSTALL_OPTIONS_FILE="${OPT_FILE}" remove_high_security_ssl_option > /dev/null 2>&1 || RUN=$?
}
check "the template has no HIGH_SECURITY_SSL" "$(grep -c 'HIGH_SECURITY_SSL\|High Security SSL' "${OPT_TEMPLATE}" || true)" "0"
old_options_file 1
check "the old file has the option and its description" "$(grep -c '^HIGH_SECURITY_SSL=1$' "${OPT_FILE}"):$(grep -c '^## High Security SSL ##$' "${OPT_FILE}")" "1:1"
run_options_upgrade
check "the option and its description go, and the file is then the same as the template" \
  "${RUN}:$(cmp -s "${OPT_FILE}" "${OPT_TEMPLATE}" && echo same)" "0:same"
check "no backup file is left" "$(find "${WORK}" -maxdepth 1 -name 'options.txt*' | wc -l | tr -d ' ')" "1"
run_options_upgrade
check "running it again changes nothing" "${RUN}:$(cmp -s "${OPT_FILE}" "${OPT_TEMPLATE}" && echo same)" "0:same"
old_options_file 0
sed -i 's/^INSTALL_HTTP3=0$/INSTALL_HTTP3=1/' "${OPT_FILE}"
sed -i '/^## High Security SSL ##$/,/^# If unsure/d' "${OPT_FILE}"
run_options_upgrade
check "a lone HIGH_SECURITY_SSL line goes too, and the owner's other settings stay" \
  "${RUN}:$(grep -c 'HIGH_SECURITY_SSL' "${OPT_FILE}" || true):$(grep -c '^INSTALL_HTTP3=1$' "${OPT_FILE}")" "0:0:1"
rm -f "${OPT_FILE}"
run_options_upgrade
check "a server without the options file is fine" "${RUN}" "0"

echo "migrate_systemd_osc_context_off"
OSC_ETC="${WORK}/osc-etc"
OSC_LINK="${OSC_ETC}/profile.d/80-systemd-osc-context.sh"
OSC_OVERRIDE="${OSC_ETC}/tmpfiles.d/20-systemd-osc-context.conf"
run_osc_upgrade() {
  RUN=0
  ES_ETC_DIR="${OSC_ETC}" migrate_systemd_osc_context_off > "${WORK}/osc.out" 2>&1 || RUN=$?
}
# Ubuntu 26.04: systemd-tmpfiles links its script into /etc/profile.d
mkdir -p "${OSC_ETC}/profile.d"
ln -s /usr/share/systemd/profile.d/80-systemd-osc-context.sh "${OSC_LINK}"
run_osc_upgrade
check "systemd's link goes, and a /dev/null override keeps systemd-tmpfiles from linking it again" \
  "${RUN}:$([[ -e "${OSC_LINK}" || -h "${OSC_LINK}" ]] && echo left):$(readlink "${OSC_OVERRIDE}")" "0::/dev/null"
check "it says so" "$(grep -c "systemd's terminal context codes turned off" "${WORK}/osc.out")" "1"
run_osc_upgrade
check "running it again changes nothing and says nothing" "${RUN}:$(readlink "${OSC_OVERRIDE}"):$(wc -c < "${WORK}/osc.out" | tr -d ' ')" "0:/dev/null:0"
# The owner turned the codes back on: the override gone, the link back
rm -f "${OSC_OVERRIDE}"
echo "# the owner's own tmpfiles line" > "${OSC_OVERRIDE}"
ln -s /usr/share/systemd/profile.d/80-systemd-osc-context.sh "${OSC_LINK}"
run_osc_upgrade
check "an override file of the owner's own is kept" "${RUN}:$(cat "${OSC_OVERRIDE}")" "0:# the owner's own tmpfiles line"
rm -rf "${OSC_ETC}"
mkdir -p "${OSC_ETC}/profile.d"
echo "# a script of the owner's own" > "${OSC_LINK}"
run_osc_upgrade
check "a file of the same name that is not systemd's link is kept, and nothing is added" \
  "${RUN}:$(cat "${OSC_LINK}"):$([[ -e "${OSC_OVERRIDE}" || -h "${OSC_OVERRIDE}" ]] && echo added)" "0:# a script of the owner's own:"
rm -rf "${OSC_ETC}"
mkdir -p "${OSC_ETC}"
run_osc_upgrade
check "Ubuntu 24.04 (no link): nothing changes" "${RUN}:$(find "${OSC_ETC}" -mindepth 1 | wc -l | tr -d ' ')" "0:0"
check "new installs turn the codes off in setup.sh" "$(grep -c '^disable_systemd_osc_context ' "${REPO_ROOT}/setup.sh")" "1"

echo "migrate_nginx_redirects_uncached"
REDIRECT_DIR="${WORK}/redirects"
REDIRECT_CONF="${REDIRECT_DIR}/nginx.conf"
CONF_TEMPLATE="${REPO_ROOT}/config/etc/nginx/nginx.conf"
mkdir -p "${REDIRECT_DIR}"
# The file before 2026-12-03: 301 and 302 only, without the comment above the line
old_nginx_conf() {
  grep -v '^  # Redirects are never cached: ' "${CONF_TEMPLATE}" \
    | sed 's/^  fastcgi_cache_valid 301 302 303 307 308 0;$/  fastcgi_cache_valid 301 302 0;/' > "${REDIRECT_CONF}"
}
run_redirect_upgrade() {
  RUN=0
  ES_NGINX_ROOT="${REDIRECT_DIR}" migrate_nginx_redirects_uncached > /dev/null 2>&1 || RUN=$?
}
RELOADS=0
old_nginx_conf
check "the old file has the 301 302 line, and the template the new one" \
  "$(grep -cx '  fastcgi_cache_valid 301 302 0;' "${REDIRECT_CONF}"):$(grep -cx '  fastcgi_cache_valid 301 302 303 307 308 0;' "${CONF_TEMPLATE}")" "1:1"
run_redirect_upgrade
check "it adds 303, 307, and 308, and Nginx reloads once" "${RUN}:${RELOADS}" "0:1"
check "the file is then the same as the template" "$(cmp -s "${REDIRECT_CONF}" "${CONF_TEMPLATE}" && echo same)" "same"
check "no backup file is left" "$(find "${REDIRECT_DIR}" -type f | wc -l | tr -d ' ')" "1"
run_redirect_upgrade
check "running it again changes nothing" "${RUN}:${RELOADS}:$(cmp -s "${REDIRECT_CONF}" "${CONF_TEMPLATE}" && echo same)" "0:1:same"
old_nginx_conf
cp "${REDIRECT_CONF}" "${WORK}/redirects.before"
NGINX_T=1
run_redirect_upgrade
check "a failed nginx -t is reported, and does not reload Nginx" "${RUN}:${RELOADS}" "1:1"
check "and puts the file back" "$(cmp -s "${REDIRECT_CONF}" "${WORK}/redirects.before" && find "${REDIRECT_DIR}" -type f | wc -l | tr -d ' ')" "1"
NGINX_T=0
sed -i 's/^  fastcgi_cache_valid 301 302 0;$/  fastcgi_cache_valid 301 302 1m;/' "${REDIRECT_CONF}"
cp "${REDIRECT_CONF}" "${WORK}/redirects.custom"
run_redirect_upgrade
check "an owner's own redirect line is left alone, with an error" \
  "${RUN}:${RELOADS}:$(cmp -s "${REDIRECT_CONF}" "${WORK}/redirects.custom" && echo same)" "1:1:same"
unset -f nginx systemctl
rm -f "${REDIRECT_CONF}"
run_redirect_upgrade
check "a server without the file is fine" "${RUN}:${RELOADS}" "0:1"

echo "migrate_nginx_php_missing_404"
M404_DIR="${WORK}/missing404"
M404_PHP="${M404_DIR}/php-fpm.conf"
M404_MAPS="${M404_DIR}/map-cache.conf"
PHP_TEMPLATE="${REPO_ROOT}/config/etc/nginx/globals/php-fpm.conf"
mkdir -p "${M404_DIR}"
# The two files before 2026-12-03: the current ones without the check and without the map
old_php_file() { sed '1,/^$/d' "${PHP_TEMPLATE}" > "${M404_PHP}"; }
old_maps_404_file() {
  awk '
    /^# The file php-fpm.conf checks before PHP starts/ { skip = 1; held = ""; next }
    skip && /^}/ { skip = 0; next }
    skip { next }
    held != "" { print held; held = "" }
    /^$/ { held = " "; next }
    { print }
    END { if (held != "") print "" }
  ' "${MAPS_TEMPLATE}" | sed 's/^ $//' > "${M404_MAPS}"
}
old_404_files() { old_php_file; old_maps_404_file; }
run_404_upgrade() {
  RUN=0
  ES_NGINX_GLOBALS="${M404_DIR}" migrate_nginx_php_missing_404 > /dev/null 2>&1 || RUN=$?
}
same_404() {
  echo "$(cmp -s "${M404_PHP}" "${PHP_TEMPLATE}" && echo same || echo php-fpm.conf) $(cmp -s "${M404_MAPS}" "${MAPS_TEMPLATE}" && echo same || echo map-cache.conf)"
}
NGINX_T=0
NGINX_ACTIVE=0
RELOADS=0
nginx() { return "${NGINX_T}"; }
systemctl() {
  case "$1" in
    reload) RELOADS=$((RELOADS + 1)) ;;
    is-active) return "${NGINX_ACTIVE}" ;;
    *) ;;
  esac
  return 0
}
old_404_files
# shellcheck disable=SC2016  # Nginx variables, as text
check "the templates have the check and the map once, and the old files have neither" \
  "$(grep -cx 'if (!-f \$es_php_script) {' "${PHP_TEMPLATE}"):$(grep -c '^map \$uri \$es_php_script ' "${MAPS_TEMPLATE}"):$(grep -c 'es_php_script' "${M404_PHP}" "${M404_MAPS}" | cut -d: -f2 | paste -sd' ' -)" "1:1:0 0"
check "the old php-fpm.conf starts with the try_files comment" "$(head -n 1 "${M404_PHP}")" "# Check that the PHP script exists before passing it"
run_404_upgrade
check "the upgrade succeeds and reloads Nginx once" "${RUN}:${RELOADS}" "0:1"
check "both files now match the current ones" "$(same_404)" "same same"
check "no backup files are left" "$(find "${M404_DIR}" -type f | wc -l | tr -d ' ')" "2"
run_404_upgrade
check "running it again changes nothing" "${RUN}:${RELOADS}:$(same_404)" "0:1:same same"
old_404_files
printf '\n# The owner'"'"'s own line\n' >> "${M404_PHP}"
run_404_upgrade
# shellcheck disable=SC2016  # Nginx variables, as text
check "a php-fpm.conf with the owner's own changes gets the check at its top, and keeps them" \
  "${RUN}:${RELOADS}:$(head -n 4 "${M404_PHP}" | tail -n 1):$(grep -c "owner's own line" "${M404_PHP}")" '0:2:if (!-f $es_php_script) {:1'
old_404_files
cp "${M404_PHP}" "${WORK}/404-php.before"
cp "${M404_MAPS}" "${WORK}/404-maps.before"
NGINX_T=1
run_404_upgrade
check "a failed nginx -t is reported, and does not reload Nginx" "${RUN}:${RELOADS}" "1:2"
check "and puts both files back" \
  "$(cmp -s "${M404_PHP}" "${WORK}/404-php.before" && echo same):$(cmp -s "${M404_MAPS}" "${WORK}/404-maps.before" && echo same):$(find "${M404_DIR}" -type f | wc -l | tr -d ' ')" "same:same:2"
NGINX_T=0
# shellcheck disable=SC2016  # Nginx variables, as text
sed '/^map \$uri \$es_uploads_php {/,/^}/d' "${WORK}/404-maps.before" > "${M404_MAPS}"
run_404_upgrade
# shellcheck disable=SC2016  # Nginx variables, as text
check "a map-cache.conf without the \$es_uploads_php map gets the map at its end" \
  "${RUN}:${RELOADS}:$(tail -n 4 "${M404_MAPS}" | head -n 1)" '0:3:map $uri $es_php_script {'
old_404_files
ES_NGINX_GLOBALS="${M404_DIR}" migrate_nginx_php_missing_404 > /dev/null
cp "${WORK}/404-php.before" "${M404_PHP}"
run_404_upgrade
# shellcheck disable=SC2016  # Nginx variables, as text
check "a server that has the map but not the check gets only the check" \
  "${RUN}:${RELOADS}:$(grep -c '^map \$uri \$es_php_script ' "${M404_MAPS}"):$(same_404)" "0:5:1:same same"
old_404_files
NGINX_ACTIVE=1
run_404_upgrade
check "a stopped Nginx is not reloaded" "${RUN}:${RELOADS}:$(same_404)" "0:5:same same"
NGINX_ACTIVE=0
unset -f nginx systemctl
rm -rf "${M404_DIR}"
run_404_upgrade
check "a server without the files is fine, and gets none" "${RUN}:${RELOADS}:$([[ -e "${M404_DIR}" ]] && echo created || echo absent)" "0:5:absent"

# The "if" in php-fpm.conf must run wherever it is included: "break", "last", and "return" end
# the rewrite rules of their location
early_rewrites() {
  awk '
    FNR == 1 { early = "" }
    /^[[:space:]]*location[[:space:]]/ { early = "" }
    /^[[:space:]]*rewrite[[:space:]].*[[:space:]](break|last|redirect|permanent);/ || /^[[:space:]]*(break|return)[[:space:];]/ { early = FNR }
    /^[[:space:]]*include[[:space:]].*\/php-fpm[.]conf;/ && early != "" { print FILENAME ":" early }
  ' "$@"
}
mapfile -t NGINX_FILES < <(find "${REPO_ROOT}/config/etc/nginx" -name '*.conf')
check "no Nginx location ends its rewrite rules before php-fpm.conf" "$(early_rewrites "${NGINX_FILES[@]}")" ""
old_feed_file
check "(that check finds the old order)" "$(early_rewrites "${FEED_CONF}" | grep -c ':')" "1"

echo "install_fail2ban"
printf '#!/bin/bash\necho run >> "%s/f2b-runs"\n' "${WORK}" > "${WORK}/fail2ban.sh"
chmod +x "${WORK}/fail2ban.sh"
F2B_STATUS="unknown ok not-installed"
dpkg-query() { echo "${F2B_STATUS}"; }
ES_FAIL2BAN_SCRIPT="${WORK}/fail2ban.sh" install_fail2ban > /dev/null
check "a server without fail2ban runs the install script" "$(wc -l < "${WORK}/f2b-runs" | tr -d ' ')" "1"
F2B_STATUS="${INSTALLED}"
ES_FAIL2BAN_SCRIPT="${WORK}/fail2ban.sh" install_fail2ban > /dev/null
check "a server with fail2ban is left alone" "$(wc -l < "${WORK}/f2b-runs" | tr -d ' ')" "1"
unset -f dpkg-query

echo "add_auto_update_options"
NOTES=0
notify_admin() { NOTES=$((NOTES + 1)); }
# An options file from before the automatic software updates
sed '/^## Automatic Software Updates/,/^AUTO_UPDATE_NGINX=/d' "${REPO_ROOT}/config/home/enginescript-install-options.txt" > "${WORK}/options.txt"
chmod 600 "${WORK}/options.txt"
check "the old options file has none of the options" "$(grep -c '^AUTO_UPDATE_' "${WORK}/options.txt")" "0"
ENGINESCRIPT_INSTALL_OPTIONS_FILE="${WORK}/options.txt" add_auto_update_options > /dev/null
check "Nginx's option is added, switched on, and no other" "$(grep '^AUTO_UPDATE_' "${WORK}/options.txt" | tr '\n' ' ')" "AUTO_UPDATE_NGINX=1 "
check "it follows ENGINESCRIPT_AUTO_UPDATE" "$(grep -A2 '^ENGINESCRIPT_AUTO_UPDATE=' "${WORK}/options.txt" | tail -n 1)" "## Automatic Software Updates (Recommended) ##"
check "the file still loads, with every other option" "$(bash -c 'source "$1" && echo "${ENGINESCRIPT_AUTO_UPDATE}${AUTO_UPDATE_NGINX}${TEST_MODE}"' _ "${WORK}/options.txt")" "110"
check "the file keeps its mode" "$(stat -c %a "${WORK}/options.txt")" "600"
check "the admin gets one note" "${NOTES}" "1"
ENGINESCRIPT_INSTALL_OPTIONS_FILE="${WORK}/options.txt" add_auto_update_options > /dev/null
check "running it again changes nothing" "$(grep -c '^AUTO_UPDATE_' "${WORK}/options.txt"):${NOTES}" "1:1"
sed -i 's/^AUTO_UPDATE_NGINX=1/AUTO_UPDATE_NGINX=0/' "${WORK}/options.txt"
ENGINESCRIPT_INSTALL_OPTIONS_FILE="${WORK}/options.txt" add_auto_update_options > /dev/null
check "an option the admin switched off stays off" "$(grep '^AUTO_UPDATE_' "${WORK}/options.txt" | tr '\n' ' ')" "AUTO_UPDATE_NGINX=0 "
printf 'DEBUG_INSTALL=0\n' > "${WORK}/short-options.txt"
ENGINESCRIPT_INSTALL_OPTIONS_FILE="${WORK}/short-options.txt" add_auto_update_options > /dev/null
check "a file without ENGINESCRIPT_AUTO_UPDATE gets it at the end" "$(tail -n 1 "${WORK}/short-options.txt")" "AUTO_UPDATE_NGINX=1"
NOTES_BEFORE="${NOTES}"
ENGINESCRIPT_INSTALL_OPTIONS_FILE="${WORK}/missing.txt" add_auto_update_options
check "a server without an options file is fine, gets none, and sends no note" "$?:$([[ -e "${WORK}/missing.txt" ]] && echo created || echo absent):$((NOTES - NOTES_BEFORE))" "0:absent:0"

echo "remove_apt_auto_update_options"
# The three texts servers have: the templates of 2026-11-13 and 2026-11-26, and the one that
# add_auto_update_options added
HEAD_TEXT="ENGINESCRIPT_AUTO_UPDATE=1

## Automatic Software Updates (Recommended) ##"
PHP_TEMPLATE="# PHP: patch releases of the installed version only (for example 8.5.1 to 8.5.2).
# Switching to a new version (8.5 to 8.6) is never automatic.
AUTO_UPDATE_PHP=1"
NGINX_TEXT="# Nginx: rebuilt when Nginx, OpenSSL, PCRE2, or zlib has a new release
AUTO_UPDATE_NGINX=1"
TAIL_TEXT="
## Pushbullet (Optional) ##
PUSHBULLET_TOKEN=\"x\""
OLD_INTRO="# Installs new releases of Nginx, PHP, and MariaDB about a day after EngineScript has tested"
printf '%s\n' "${HEAD_TEXT}" "${OLD_INTRO}" "${NGINX_TEXT}" "${PHP_TEMPLATE}" \
  "# MariaDB: patch releases of the installed series only (for example 11.8.1 to 11.8.2)." \
  "# Every database is backed up first. MariaDB restarts (a few seconds without a database)." \
  "AUTO_UPDATE_MARIADB=1" "${TAIL_TEXT}" > "${WORK}/options-1113.txt"
printf '%s\n' "${HEAD_TEXT}" "${OLD_INTRO}" "${NGINX_TEXT}" "${PHP_TEMPLATE}" \
  "# MariaDB: patch releases of the installed series only (for example 12.3.4 to 12.3.5, or 11.8.9" \
  "# to 11.8.10 on a server that keeps the previous series). A new series is never automatic." \
  "# Every database is backed up first. MariaDB restarts (a few seconds without a database)." \
  "AUTO_UPDATE_MARIADB=0" "${TAIL_TEXT}" > "${WORK}/options-1126.txt"
printf '%s\n' "${HEAD_TEXT}" "${OLD_INTRO}" "${NGINX_TEXT}" \
  "# PHP: patch releases of the installed version only. Switching to a new version is never automatic." \
  "AUTO_UPDATE_PHP=\"0\"" \
  "# MariaDB: patch releases of the installed series only. Every database is backed up first. MariaDB restarts." \
  "AUTO_UPDATE_MARIADB='0'" "${TAIL_TEXT}" > "${WORK}/options-added.txt"
printf '%s\n' "${HEAD_TEXT}" "# Installs new releases of Nginx about a day after EngineScript has tested" \
  "${NGINX_TEXT}" "${TAIL_TEXT}" > "${WORK}/options-expected.txt"
NOTE_TEXT=""
notify_admin() { NOTES=$((NOTES + 1)); NOTE_TEXT="$2"; }
# Usage: remove_options <options file> <ENGINESCRIPT_AUTO_UPDATE>. Sets RESULT to the status and
# the notes sent (not in a subshell: NOTE_TEXT is checked)
remove_options() {
  local status=0
  NOTES=0
  NOTE_TEXT=""
  ENGINESCRIPT_INSTALL_OPTIONS_FILE="$1" ENGINESCRIPT_AUTO_UPDATE="$2" ES_AUTO_UPDATE_DIR="${WORK}/auto-update" \
    remove_apt_auto_update_options > /dev/null || status=$?
  RESULT="${status}:${NOTES}"
}
mkdir -p "${WORK}/auto-update"
touch "${WORK}/auto-update/"{php,mariadb,nginx}.{pending,failed,last} "${WORK}/auto-update/php-version.notified"
cp "${WORK}/options-1113.txt" "${WORK}/options-es-off.txt"
chmod 600 "${WORK}/options-1113.txt"
remove_options "${WORK}/options-1113.txt" 1
check "a server that had both on gets one note, which names both" "${RESULT}:$(grep -c 'PHP MariaDB' <<< "${NOTE_TEXT}")" "0:1:1"
check "the options file keeps its mode" "$(stat -c %a "${WORK}/options-1113.txt")" "600"
check "only the PHP and MariaDB update records are removed" "$(find "${WORK}/auto-update" -mindepth 1 -printf '%f\n' | sort | tr '\n' ' ')" \
  "nginx.failed nginx.last nginx.pending php-version.notified "
remove_options "${WORK}/options-1113.txt" 1
check "running it again sends no note" "${RESULT}" "0:0"
remove_options "${WORK}/options-1126.txt" 1
check "a server that had only PHP on gets a note about PHP only" "${RESULT}:$(grep -c 'PHP' <<< "${NOTE_TEXT}"):$(grep -c 'MariaDB' <<< "${NOTE_TEXT}" || true)" "0:1:1:0"
remove_options "${WORK}/options-added.txt" 1
check "a server that had both off gets no note" "${RESULT}" "0:0"
for text in 1113 1126 added; do
  check "the ${text} text: both options and their comments are removed, and nothing else" \
    "$(cmp "${WORK}/options-${text}.txt" "${WORK}/options-expected.txt" && echo same)" "same"
done
remove_options "${WORK}/options-es-off.txt" 0
check "a server with EngineScript's updates off gets no note" "${RESULT}" "0:0"
remove_options "${WORK}/missing.txt" 1
check "a server without an options file is fine" "${RESULT}" "0:0"
check "the options template has neither option" \
  "$(grep -cE 'AUTO_UPDATE_(PHP|MARIADB)' "${REPO_ROOT}/config/home/enginescript-install-options.txt" || true)" "0"
unset -f notify_admin remove_options

echo "add_manual_updates_text"
TEMPLATE="${REPO_ROOT}/config/home/enginescript-install-options.txt"
# Usage: manual_text <options file>. Sets RESULT to the status
manual_text() {
  RESULT=0
  ENGINESCRIPT_INSTALL_OPTIONS_FILE="$1" add_manual_updates_text > /dev/null || RESULT=$?
}
# The template from before the text: the two lines and the "#" line below them are missing
sed '/^# PHP and MariaDB are not updated automatically/,/^#$/d' "${TEMPLATE}" > "${WORK}/options-manual.txt"
chmod 600 "${WORK}/options-manual.txt"
check "the old options file is the template without three lines" "$(( $(wc -l < "${TEMPLATE}") - $(wc -l < "${WORK}/options-manual.txt") ))" "3"
manual_text "${WORK}/options-manual.txt"
check "the text is added where the template has it" "${RESULT}:$(cmp "${WORK}/options-manual.txt" "${TEMPLATE}" && echo same)" "0:same"
check "the options file keeps its mode" "$(stat -c %a "${WORK}/options-manual.txt")" "600"
manual_text "${WORK}/options-manual.txt"
check "running it again changes nothing" "${RESULT}:$(cmp "${WORK}/options-manual.txt" "${TEMPLATE}" && echo same)" "0:same"
printf 'TEST_MODE=0\nAUTO_UPDATE_NGINX=0\nPUSHBULLET_TOKEN="x"\n' > "${WORK}/options-bare.txt"
manual_text "${WORK}/options-bare.txt"
check "without the comment on Nginx it goes above the option, which keeps its value" \
  "${RESULT}:$(sed 's/^# PHP and MariaDB .*/text/' "${WORK}/options-bare.txt" | tr '\n' '|')" \
  '0:TEST_MODE=0|text|# them regularly: es.menu > Update Software > Update Ubuntu Software|#|AUTO_UPDATE_NGINX=0|PUSHBULLET_TOKEN="x"|'
printf 'TEST_MODE=0\n' > "${WORK}/options-none.txt"
manual_text "${WORK}/options-none.txt"
check "a file without Nginx's option is left alone" "${RESULT}:$(cat "${WORK}/options-none.txt")" "0:TEST_MODE=0"
manual_text "${WORK}/missing.txt"
check "a server without an options file is fine, and gets none" "${RESULT}:$([[ -e "${WORK}/missing.txt" ]] && echo created || echo absent)" "0:absent"
unset -f manual_text

echo "add_missing_ppas (the weekly job)"
# shellcheck disable=SC2034  # read by add_missing_ppas
ENGINESCRIPT_PPAS=("ppa:example/one")
# shellcheck disable=SC2034
UBUNTU_VERSION="26.04"
# shellcheck disable=SC2034
UBUNTU_CODENAME="resolute"
PPA_ADDS=0
APT_FAILS=0
export ES_APT_RETRY_SECONDS=0
ppa_is_added() { return 1; }
add-apt-repository() { PPA_ADDS=$((PPA_ADDS + 1)); }
# apt-get runs in a command substitution, so its calls are counted in a file
apt-get() { echo call >> "${WORK}/apt-calls"; (( $(grep -c . "${WORK}/apt-calls") > APT_FAILS )); }
curl() { printf '%s' "${PPA_STATUS}"; }
apt_calls() { grep -c . "${WORK}/apt-calls" 2> /dev/null || true; }
PPA_STATUS=404
add_missing_ppas > "${WORK}/ppa.txt" 2>&1
check "a PPA without packages yet: the log says so, and nothing is added" "$(cat "${WORK}/ppa.txt"):${PPA_ADDS}" \
  "ppa:example/one still has no packages for Ubuntu 26.04 (resolute); trying again next week.:0"
PPA_STATUS=000
add_missing_ppas > "${WORK}/ppa.txt" 2>&1
check "no connection to Launchpad: the log says that, not 'no packages'" \
  "$(grep -c 'Could not ask Launchpad about ppa:example/one (HTTP status 000' "${WORK}/ppa.txt"):$(grep -c 'no packages' "${WORK}/ppa.txt"):${PPA_ADDS}" "1:0:0"
PPA_STATUS=503
add_missing_ppas > "${WORK}/ppa.txt" 2>&1
check "a Launchpad error: the same, with its status" "$(grep -c 'HTTP status 503' "${WORK}/ppa.txt"):${PPA_ADDS}" "1:0"
PPA_STATUS=200
add_missing_ppas > "${WORK}/ppa.txt" 2>&1
check "a PPA with packages is added and apt's lists are refreshed once" "${PPA_ADDS}:$(apt_calls):$(grep -c '^Added ppa:example/one' "${WORK}/ppa.txt")" "1:1:1"
rm -f "${WORK}/apt-calls"
APT_FAILS=2
add_missing_ppas > "${WORK}/ppa.txt" 2>&1
check "apt busy twice: it tries again, without a warning" "$(apt_calls):$(grep -c 'Warning' "${WORK}/ppa.txt")" "3:0"
rm -f "${WORK}/apt-calls"
APT_FAILS=99
add_missing_ppas > "${WORK}/ppa.txt" 2>&1
check "apt busy throughout: six tries, a warning, and the job still succeeds" "$?:$(apt_calls):$(grep -c 'package lists were not refreshed' "${WORK}/ppa.txt")" "0:6:1"
unset -f ppa_is_added add-apt-repository apt-get curl apt_calls

echo "migrate_gcc_15_on_ubuntu_26_04"
cat > "${WORK}/gcc-install.sh" <<STUB
#!/bin/bash
echo gcc >> "${WORK}/gcc-calls"
exit "\${GCC_SCRIPT_STATUS:-0}"
STUB
chmod +x "${WORK}/gcc-install.sh"
export GCC_SCRIPT_STATUS=0
dpkg-query() { echo "${GCC16_STATUS}"; }
apt-get() { echo "apt-get $*" >> "${WORK}/gcc-calls"; }
gcc_calls() { cat "${WORK}/gcc-calls" 2> /dev/null | tr '\n' ';'; }
# Prints the upgrade's exit status and the commands it ran
run_gcc_upgrade() {
  local status=0
  rm -f "${WORK}/gcc-calls"
  UBUNTU_VERSION="$1" GCC16_STATUS="$2" ES_GCC_INSTALL_SCRIPT="${WORK}/gcc-install.sh" migrate_gcc_15_on_ubuntu_26_04 > /dev/null 2>&1 || status=$?
  echo "${status}:$(gcc_calls)"
}
check "24.04 keeps its compilers" "$(run_gcc_upgrade 24.04 "${INSTALLED}")" "0:"
check "26.04 without the GCC 16 snapshot is left alone" "$(run_gcc_upgrade 26.04 "")" "0:"
check "26.04 with the snapshot: GCC 15 is set up, then the snapshot is removed" "$(run_gcc_upgrade 26.04 "${INSTALLED}")" "0:gcc;apt-get remove --purge -y g++-16 gcc-16;"
check "a failed GCC 15 setup fails the upgrade and keeps the snapshot" "$(GCC_SCRIPT_STATUS=1 run_gcc_upgrade 26.04 "${INSTALLED}")" "1:gcc;"
unset -f dpkg-query apt-get gcc_calls run_gcc_upgrade

echo "remove_source_built_liburing"
LR="${WORK}/liburing-root"
mkdir -p "${LR}/usr/lib/pkgconfig" "${LR}/usr/include/liburing/io_uring" "${LR}/usr/man/man2" "${LR}/usr/man/man3" \
  "${LR}/usr/man/man7" "${LR}/usr/src/liburing-liburing-2.15" "${LR}/usr/lib/x86_64-linux-gnu"
touch "${LR}/usr/lib/liburing.so.2.15" "${LR}/usr/lib/liburing.a" "${LR}/usr/lib/liburing-ffi.so.2.15" \
  "${LR}/usr/lib/pkgconfig/liburing.pc" "${LR}/usr/lib/pkgconfig/zlib.pc" \
  "${LR}/usr/include/liburing.h" "${LR}/usr/include/liburing/io_uring.h" "${LR}/usr/include/liburing/io_uring/query.h" \
  "${LR}/usr/man/man2/io_uring_setup.2" "${LR}/usr/man/man3/IO_URING_VERSION_MAJOR.3" "${LR}/usr/man/man3/__io_uring_buf_ring_cq_advance.3" \
  "${LR}/usr/man/man7/io_uring.7" "${LR}/usr/lib/x86_64-linux-gnu/liburing.so.2.14"
ln -s liburing.so.2.15 "${LR}/usr/lib/liburing.so.2"
ln -s liburing.so.2.15 "${LR}/usr/lib/liburing.so"
# A header a package owns (liburing-dev) is kept
dpkg-query() {
  local option="$1" path="$2"
  [[ "${option}" == "-S" && "${path}" == "/usr/include/liburing/io_uring.h" ]]
}
ES_LIBURING_ROOT="${LR}" remove_source_built_liburing > /dev/null
check "the library, headers, pkg-config files, man pages, and sources are removed" \
  "$(find "${LR}" \( -type f -o -type l \) ! -path '*/x86_64-linux-gnu/*' | sed "s|${LR}||" | grep 'uring' | sort | tr '\n' ' ')" \
  "/usr/include/liburing/io_uring.h "
check "Ubuntu's liburing and other pkg-config files stay" \
  "$([[ -f "${LR}/usr/lib/x86_64-linux-gnu/liburing.so.2.14" && -f "${LR}/usr/lib/pkgconfig/zlib.pc" ]] && echo kept || echo removed)" "kept"
check "the emptied man folders are removed, and the folder with a kept header stays" \
  "$([[ -e "${LR}/usr/man" ]] && echo man-kept || echo man-removed):$([[ -d "${LR}/usr/include/liburing" ]] && echo include-kept || echo include-removed)" \
  "man-removed:include-kept"
ES_LIBURING_ROOT="${LR}" remove_source_built_liburing > /dev/null
check "running it again succeeds" "$?" "0"
unset -f dpkg-query

echo "remove_pipx_recommended_packages"
# Prints the upgrade's exit status and the apt-get commands it ran
run_mkdocs_upgrade() {
  local status=0
  rm -f "${WORK}/mkdocs-calls"
  MKDOCS_STATUS="$1" MKDOCS_AUTO="$2" remove_pipx_recommended_packages > /dev/null 2>&1 || status=$?
  echo "${status}:$(tr '\n' ';' 2> /dev/null < "${WORK}/mkdocs-calls")"
}
dpkg-query() { echo "${MKDOCS_STATUS}"; }
apt-mark() { [[ "${MKDOCS_AUTO}" == "auto" ]] && echo "mkdocs"; return 0; }
apt-get() { echo "apt-get $*" >> "${WORK}/mkdocs-calls"; }
check "without mkdocs, nothing is removed" "$(run_mkdocs_upgrade "" auto)" "0:"
check "mkdocs the admin installed is kept" "$(run_mkdocs_upgrade "${INSTALLED}" manual)" "0:"
check "mkdocs pipx brought in is removed, then what only it needed" "$(run_mkdocs_upgrade "${INSTALLED}" auto)" \
  "0:apt-get purge -y mkdocs;apt-get autoremove --purge -y;"
unset -f dpkg-query apt-mark apt-get run_mkdocs_upgrade

echo "remove_ktls_utils"
run_ktls_upgrade() {
  local status=0
  rm -f "${WORK}/ktls-calls"
  KTLS_STATUS="$1" remove_ktls_utils > /dev/null 2>&1 || status=$?
  echo "${status}:$(tr '\n' ';' 2> /dev/null < "${WORK}/ktls-calls")"
}
dpkg-query() { echo "${KTLS_STATUS}"; }
apt-get() { echo "apt-get $*" >> "${WORK}/ktls-calls"; }
check "without ktls-utils, nothing is removed" "$(run_ktls_upgrade "")" "0:"
check "ktls-utils is purged" "$(run_ktls_upgrade "${INSTALLED}")" "0:apt-get purge -y ktls-utils;"
unset -f dpkg-query apt-get run_ktls_upgrade

echo "remove_unused_dev_libraries"
# Prints the upgrade's exit status and the apt-mark and apt-get commands it ran. DEV_INSTALLED
# is what dpkg-query finds; apt-get -s autoremove lists DEV_BEFORE until apt-mark has run, then
# DEV_AFTER.
run_dev_upgrade() {
  local status=0
  rm -f "${WORK}/dev-calls" "${WORK}/dev-marked"
  DEV_INSTALLED="$1" DEV_BEFORE="$2" DEV_AFTER="$3" remove_unused_dev_libraries > /dev/null 2>&1 || status=$?
  echo "${status}:$(tr '\n' ';' 2> /dev/null < "${WORK}/dev-calls")"
}
dpkg-query() {
  local p
  for p in ${DEV_INSTALLED}; do echo "ii  ${p}"; done
  echo "un  libmcrypt-dev"
}
apt-mark() { echo "apt-mark $*" >> "${WORK}/dev-calls"; touch "${WORK}/dev-marked"; }
apt-get() {
  local option="$1" p list="${DEV_BEFORE}"
  if [[ "${option}" == "-s" ]]; then
    [[ -f "${WORK}/dev-marked" ]] && list="${DEV_AFTER}"
    for p in ${list}; do echo "Remv ${p} [1.0]"; done
    return 0
  fi
  echo "apt-get $*" >> "${WORK}/dev-calls"
}
check "without the libraries, nothing is changed" "$(run_dev_upgrade "" "" "")" "0:"
check "the libraries and what only they needed are purged; a needed one and packages unneeded before stay" \
  "$(run_dev_upgrade "libssl-dev libjemalloc2" "linux-image-old" "linux-image-old libssl-dev libssl-doc")" \
  "0:apt-mark auto libssl-dev libjemalloc2;apt-get purge -y libssl-dev libssl-doc;"
check "when every library is still needed, nothing is purged" \
  "$(run_dev_upgrade "libjemalloc2" "" "")" "0:apt-mark auto libjemalloc2;"
unset -f dpkg-query apt-mark apt-get run_dev_upgrade
check "the system zlib's headers are not among the libraries removed" \
  "$(printf '%s\n' "${UNUSED_DEV_LIBRARIES[@]}" | grep -cxF zlib1g-dev)" "0"

echo "restore_zlib_dev"
run_zlib_dev_upgrade() {
  local status=0
  rm -f "${WORK}/zlib-calls"
  ZLIB_DEV_STATUS="$1" restore_zlib_dev > /dev/null 2>&1 || status=$?
  echo "${status}:$(tr '\n' ';' 2> /dev/null < "${WORK}/zlib-calls")"
}
dpkg-query() { echo "${ZLIB_DEV_STATUS}"; }
apt-get() { echo "apt-get $*" >> "${WORK}/zlib-calls"; }
check "zlib1g-dev that is installed is left alone" "$(run_zlib_dev_upgrade "${INSTALLED}")" "0:"
check "zlib1g-dev that was removed is installed again" "$(run_zlib_dev_upgrade "")" "0:apt-get install -y zlib1g-dev;"
unset -f dpkg-query apt-get run_zlib_dev_upgrade

echo "grant_site_users_table_stats"
# Credentials files: an existing user, one MariaDB does not have, a name that is not a valid
# user, a file that is not a credentials file, and a user whose GRANT fails (MDB_FAIL)
export ES_MYSQL_CREDENTIALS_DIR="${WORK}/mysql-credentials"
mkdir -p "${ES_MYSQL_CREDENTIALS_DIR}"
printf 'DB="one_db"\nUSR="userOne123"\nPSWD="x"\n' > "${ES_MYSQL_CREDENTIALS_DIR}/one.com.txt"
printf 'DB="gone_db"\nUSR="userGone456"\nPSWD="x"\n' > "${ES_MYSQL_CREDENTIALS_DIR}/gone.com.txt"
printf 'DB="bad_db"\nUSR="bad'"'"'; DROP"\nPSWD="x"\n' > "${ES_MYSQL_CREDENTIALS_DIR}/bad.com.txt"
printf 'USR="userBak789"\n' > "${ES_MYSQL_CREDENTIALS_DIR}/one.com-credentials.bak"
# Prints the upgrade's exit status and the GRANT statements it sent
run_table_stats_upgrade() {
  local status=0
  rm -f "${WORK}/grant-calls"
  grant_site_users_table_stats > /dev/null 2>&1 || status=$?
  echo "${status}:$(tr '\n' ';' 2> /dev/null < "${WORK}/grant-calls")"
}
mariadb() {
  local sql="${*: -1}"
  case "${sql}" in
    SELECT\ COUNT*) [[ "${sql}" == *"'userOne123'"* || "${sql}" == *"'userFail000'"* ]] && echo 1 || echo 0 ;;
    GRANT*)
      echo "${sql}" >> "${WORK}/grant-calls"
      [[ "${sql}" != *userFail000* ]]
      ;;
    *) echo "unexpected SQL: ${sql}" >> "${WORK}/grant-calls" ;;
  esac
}
check "only the existing site user gets SELECT on mysql.table_stats" "$(run_table_stats_upgrade)" \
  "0:GRANT SELECT ON mysql.table_stats TO 'userOne123'@'localhost';;"
printf 'DB="fail_db"\nUSR="userFail000"\nPSWD="x"\n' > "${ES_MYSQL_CREDENTIALS_DIR}/fail.com.txt"
check "a GRANT that fails is reported, so the next update tries again" "$(run_table_stats_upgrade)" \
  "1:GRANT SELECT ON mysql.table_stats TO 'userFail000'@'localhost';;GRANT SELECT ON mysql.table_stats TO 'userOne123'@'localhost';;"
rm -rf "${ES_MYSQL_CREDENTIALS_DIR:?}"/*
check "a server without sites is fine" "$(run_table_stats_upgrade)" "0:"
unset -f mariadb run_table_stats_upgrade
unset ES_MYSQL_CREDENTIALS_DIR

echo "ensure_php_soap"
# PHP 8.4 and 8.5 installed; SOAP_HAVE lists the versions that already have php-soap,
# SOAP_FAIL the one whose install fails, and SOAP_UPDATE_FAIL=1 makes refreshing apt's lists
# fail. Prints the exit status, the list refreshes, and the apt-get and systemctl calls.
run_soap_upgrade() {
  local status=0
  rm -f "${WORK}/soap-calls"
  SOAP_HAVE="$1" SOAP_FAIL="$2" SOAP_UPDATE_FAIL="${3:-}" ensure_php_soap > /dev/null 2>&1 || status=$?
  echo "${status}:$(tr '\n' ';' 2> /dev/null < "${WORK}/soap-calls")"
}
apt_update_with_retry() {
  echo "apt lists refreshed" >> "${WORK}/soap-calls"
  [[ "${SOAP_UPDATE_FAIL:-}" != "1" ]]
}
get_installed_php_versions() { printf '%s\n' 8.4 8.5; }
dpkg-query() {
  local pkg="${*: -1}" ver
  for ver in ${SOAP_HAVE:-}; do
    [[ "${pkg}" == "php${ver}-soap" ]] && echo "install ok installed" && return 0
  done
  for ver in ${IGBINARY_HAVE:-}; do
    [[ "${pkg}" == "php${ver}-igbinary" ]] && echo "install ok installed" && return 0
  done
  return 1
}
# The install must run without questions, and keep EngineScript's configuration files
apt-get() {
  if [[ "${DEBIAN_FRONTEND:-}" != "noninteractive" || "$*" != *"--force-confdef"*"--force-confold"* ]]; then
    echo "apt-get could stop to ask" >> "${WORK}/soap-calls"
  fi
  echo "apt-get ${*: -1}" >> "${WORK}/soap-calls"
  [[ "${*: -1}" != "php${SOAP_FAIL}-soap" ]]
}
systemctl() {
  local action="$1"
  [[ "${action}" == "is-active" ]] && return 0
  echo "systemctl $*" >> "${WORK}/soap-calls"
}
check "SOAP is installed where it is missing, from refreshed lists, and that version's PHP-FPM reloaded" "$(run_soap_upgrade "8.4" "")" \
  "0:apt lists refreshed;apt-get php8.5-soap;systemctl reload php8.5-fpm;"
check "versions that have SOAP are left alone, and the lists are not refreshed" "$(run_soap_upgrade "8.4 8.5" "")" "0:"
check "a failed install is reported, so the next update tries again; the lists are refreshed once" "$(run_soap_upgrade "" "8.4")" \
  "1:apt lists refreshed;apt-get php8.4-soap;apt-get php8.5-soap;systemctl reload php8.5-fpm;"
check "lists that cannot be refreshed: nothing is installed, and the next update tries again" "$(run_soap_upgrade "" "" 1)" \
  "1:apt lists refreshed;"
echo "ensure_php_igbinary"
# The same stand-ins: IGBINARY_HAVE lists the versions that already have php-igbinary
run_igbinary_upgrade() {
  local status=0
  rm -f "${WORK}/soap-calls"
  SOAP_HAVE="" SOAP_FAIL="" IGBINARY_HAVE="$1" SOAP_UPDATE_FAIL="${2:-}" ensure_php_igbinary > /dev/null 2>&1 || status=$?
  echo "${status}:$(tr '\n' ';' 2> /dev/null < "${WORK}/soap-calls")"
}
apt-mark() { echo "apt-mark $*" >> "${WORK}/soap-calls"; }
check "igbinary is installed the same way, from lists refreshed once" "$(run_igbinary_upgrade "")" \
  "0:apt lists refreshed;apt-get php8.4-igbinary;systemctl reload php8.4-fpm;apt-get php8.5-igbinary;systemctl reload php8.5-fpm;"
check "installed copies are only marked as installed by hand, and the lists are not refreshed" "$(run_igbinary_upgrade "8.4 8.5")" \
  "0:apt-mark manual php8.4-igbinary;apt-mark manual php8.5-igbinary;"
check "lists that cannot be refreshed: nothing is installed, and the next update tries again" "$(run_igbinary_upgrade "8.4" 1)" \
  "1:apt-mark manual php8.4-igbinary;apt lists refreshed;"
unset -f get_installed_php_versions dpkg-query apt-get apt-mark systemctl run_soap_upgrade run_igbinary_upgrade apt_update_with_retry

echo "migrate_php_fpm_oom_policy"
# PHP 8.5 has EngineScript's override as earlier versions wrote it; PHP 8.4's folder holds only
# another drop-in, which is not EngineScript's to change
export ES_SYSTEMD_DIR="${WORK}/systemd"
mkdir -p "${ES_SYSTEMD_DIR}/php8.5-fpm.service.d" "${ES_SYSTEMD_DIR}/php8.4-fpm.service.d"
printf '[Service]\nMemoryHigh=1285M\nMemoryMax=1428M\n' > "${ES_SYSTEMD_DIR}/php8.5-fpm.service.d/enginescript.conf"
printf '[Service]\nNice=5\n' > "${ES_SYSTEMD_DIR}/php8.4-fpm.service.d/admin.conf"
tuning_load() { :; }
tuning_get() {
  local key="$1"
  case "${key}" in
    PHP_MEMORY_HIGH_MB) echo 1285 ;;
    PHP_MEMORY_MAX_MB) echo 1428 ;;
    *) return 0 ;;
  esac
}
RELOADS=0
systemctl() {
  local command="$1"
  [[ "${command}" == "daemon-reload" ]] && RELOADS=$((RELOADS + 1))
  return 0
}
status=0
migrate_php_fpm_oom_policy > /dev/null || status=$?
check "the override keeps the plan's ceiling and adds OOMPolicy=continue" \
  "${status}:$(tr '\n' ';' < "${ES_SYSTEMD_DIR}/php8.5-fpm.service.d/enginescript.conf")" \
  "0:[Service];MemoryHigh=1285M;MemoryMax=1428M;OOMPolicy=continue;"
check "systemd reloads its units once" "${RELOADS}" "1"
# shellcheck disable=SC2012  # the test's own drop-in names: plain, and listed in order
check "another version's own drop-in is left alone, and gets no override" \
  "$(cat "${ES_SYSTEMD_DIR}/php8.4-fpm.service.d/admin.conf"):$(ls "${ES_SYSTEMD_DIR}/php8.4-fpm.service.d" | tr '\n' ' ')" \
  "[Service]
Nice=5:admin.conf "
migrate_php_fpm_oom_policy > /dev/null
check "running it again changes nothing" "${RELOADS}" "1"
tuning_get() { :; }
printf '[Service]\nMemoryHigh=1285M\nMemoryMax=1428M\n' > "${ES_SYSTEMD_DIR}/php8.5-fpm.service.d/enginescript.conf"
status=0
migrate_php_fpm_oom_policy > /dev/null 2>&1 || status=$?
check "without a plan to rewrite it from, the upgrade reports failure, so the next update tries again" "${status}" "1"
rm -rf "${ES_SYSTEMD_DIR}"
migrate_php_fpm_oom_policy
check "a server without the override is fine" "$?" "0"
unset -f tuning_load tuning_get systemctl
unset ES_SYSTEMD_DIR

echo "install_redis_apt_key and migrate_redis_apt_key"
check "the key is Redis's apt key, from its key address" "${REDIS_APT_KEY_URL}:${REDIS_APT_KEY_FINGERPRINT}" \
  "https://packages.redis.io/keys/deb:7D18B3118601AE8E7164060C1DAFBC586C45B649"
# Throwaway keys stand in for Redis's new key, its revoked one, and someone else's
make_key() {
  mkdir -p "${WORK}/gnupg-$1" && chmod 700 "${WORK}/gnupg-$1"
  gpg --batch --quiet --homedir "${WORK}/gnupg-$1" --passphrase '' --quick-gen-key "$1 <$1@example.com>" ed25519 sign never 2> /dev/null
  gpg --batch --quiet --homedir "${WORK}/gnupg-$1" --armor --export > "${WORK}/$1.asc"
  gpg --batch --quiet --homedir "${WORK}/gnupg-$1" --export > "${WORK}/$1.gpg"
  gpgconf --homedir "${WORK}/gnupg-$1" --kill gpg-agent > /dev/null 2>&1 || true
}
make_key redis-new
make_key redis-old
make_key someone-else
REDIS_APT_KEY_FINGERPRINT="$(key_file_fingerprints "${WORK}/redis-new.asc")"
REDIS_APT_OLD_KEY_FINGERPRINT="$(key_file_fingerprints "${WORK}/redis-old.asc")"
check "a key file's fingerprint is read" "${#REDIS_APT_KEY_FINGERPRINT}" "40"
export ES_REDIS_KEYRING="${WORK}/keyrings/redis-archive-keyring.gpg"
mkdir -p "${WORK}/keyrings"
cat "${WORK}/redis-old.gpg" > "${ES_REDIS_KEYRING}"
# Usage: run_key_install <key file>; prints "<status>:<fingerprints in the keyring>"
run_key_install() {
  local status=0
  ES_REDIS_KEY_FILE="$1" install_redis_apt_key > /dev/null 2>&1 || status=$?
  echo "${status}:$(key_file_fingerprints "${ES_REDIS_KEYRING}" | tr '\n' ' ')"
}
check "someone else's key is refused, and the keyring is left as it was" "$(run_key_install "${WORK}/someone-else.asc")" \
  "1:${REDIS_APT_OLD_KEY_FINGERPRINT} "
cat "${WORK}/redis-new.asc" "${WORK}/someone-else.asc" > "${WORK}/two-keys.asc"
check "a file with another key beside Redis's is refused" "$(run_key_install "${WORK}/two-keys.asc")" \
  "1:${REDIS_APT_OLD_KEY_FINGERPRINT} "
printf 'not a key\n' > "${WORK}/not-a-key.asc"
check "a file that is not a key is refused" "$(run_key_install "${WORK}/not-a-key.asc")" \
  "1:${REDIS_APT_OLD_KEY_FINGERPRINT} "
check "Redis's key replaces the old one" "$(run_key_install "${WORK}/redis-new.asc")" "0:${REDIS_APT_KEY_FINGERPRINT} "
check "the keyring is binary, as apt's signed-by reads it, and everyone can read it" \
  "$(grep -c 'BEGIN PGP' "${ES_REDIS_KEYRING}" || true):$(stat -c %a "${ES_REDIS_KEYRING}")" "0:644"
cat "${WORK}/redis-old.gpg" > "${ES_REDIS_KEYRING}"
check "a binary key file is installed too" "$(run_key_install "${WORK}/redis-new.gpg")" "0:${REDIS_APT_KEY_FINGERPRINT} "
# shellcheck disable=SC2012  # the test's own file names
check "no staged copy is left beside the keyring" "$(ls -A "${WORK}/keyrings" | tr '\n' ' ')" "redis-archive-keyring.gpg "

export ES_APT_SOURCES_DIR="${WORK}/apt/sources.list.d" ES_APT_ETC="${WORK}/apt"
mkdir -p "${ES_APT_SOURCES_DIR}" "${ES_APT_ETC}/trusted.gpg.d"
cat "${WORK}/redis-old.gpg" > "${ES_REDIS_KEYRING}"
export ES_REDIS_KEY_FILE="${WORK}/redis-new.asc"
status=0
migrate_redis_apt_key > /dev/null 2>&1 || status=$?
check "a server without Redis's repository is left alone" "${status}:$(key_file_fingerprints "${ES_REDIS_KEYRING}")" \
  "0:${REDIS_APT_OLD_KEY_FINGERPRINT}"
echo "deb [signed-by=/usr/share/keyrings/redis-archive-keyring.gpg] https://packages.redis.io/deb noble main" > "${ES_APT_SOURCES_DIR}/redis.list"
cat "${WORK}/redis-old.gpg" > "${ES_APT_ETC}/trusted.gpg.d/redis.gpg"
cat "${WORK}/someone-else.gpg" > "${ES_APT_ETC}/trusted.gpg.d/other.gpg"
status=0
migrate_redis_apt_key > /dev/null 2> "${WORK}/redis-key.err" || status=$?
check "a server with the repository gets the new key" "${status}:$(key_file_fingerprints "${ES_REDIS_KEYRING}")" \
  "0:${REDIS_APT_KEY_FINGERPRINT}"
check "a copy of the old key that apt trusts for every repository is reported, once, and left in place" \
  "$(grep -c 'trusted.gpg.d/redis.gpg holds Redis' "${WORK}/redis-key.err"):$(grep -c 'other.gpg' "${WORK}/redis-key.err" || true):$(key_file_fingerprints "${ES_APT_ETC}/trusted.gpg.d/redis.gpg")" \
  "1:0:${REDIS_APT_OLD_KEY_FINGERPRINT}"
cat "${WORK}/redis-old.gpg" > "${ES_REDIS_KEYRING}"
status=0
ES_REDIS_KEY_FILE="${WORK}/someone-else.asc" migrate_redis_apt_key > /dev/null 2>&1 || status=$?
check "a key that is not Redis's fails the upgrade, so the next update tries again" \
  "${status}:$(key_file_fingerprints "${ES_REDIS_KEYRING}")" "1:${REDIS_APT_OLD_KEY_FINGERPRINT}"
unset -f make_key run_key_install
unset ES_REDIS_KEYRING ES_REDIS_KEY_FILE ES_APT_SOURCES_DIR ES_APT_ETC

echo "migrate_wp_cli_packages_shared"
export ES_COMPOSER_HOME="${WORK}/composer" ES_WP_CLI_PACKAGES_DIR="${WORK}/share/wp-cli/packages"
export ES_OLD_WP_CLI_PACKAGES_DIR="${WORK}/root/.wp-cli/packages" WP_LOG="${WORK}/wp.log"
# A stand-in for WP-CLI: it logs its arguments and installs a package by making its vendor folder;
# a package named fail/... fails
cat > "${WORK}/wp" << 'STUB'
#!/usr/bin/env bash
echo "$*" >> "${WP_LOG}"
package="${3%%:*}"
[[ "${package}" == fail/* ]] && exit 1
mkdir -p "${WP_CLI_PACKAGES_DIR}/vendor/${package}"
STUB
chmod 755 "${WORK}/wp"
export WP_CLI_BIN="${WORK}/wp"
mkdir -p "${ES_OLD_WP_CLI_PACKAGES_DIR}"
# An older install's folder: doctor-command pinned, a package the admin added, and entries that
# are not plain Composer names or constraints
cat > "${ES_OLD_WP_CLI_PACKAGES_DIR}/composer.json" << 'JSON'
{"require": {"wp-cli/doctor-command": "2.3.1", "pantheon-systems/wp_launch_check": "^0.6",
  "admin/extra-command": ">=1.0 <2.0", "wp-cli/wp-cli": "*", "bad name/x": "1", "bad/constraint": "1; rm -rf /"}}
JSON
check "the old folder's requirements are read, without what is not a plain name or constraint" \
  "$(wp_cli_package_requirements "${ES_OLD_WP_CLI_PACKAGES_DIR}/composer.json" | tr '\n' ';')" \
  "wp-cli/doctor-command 2.3.1;pantheon-systems/wp_launch_check ^0.6;admin/extra-command >=1.0 <2.0;"
status=0
(cd "${WORK}" && migrate_wp_cli_packages_shared > /dev/null 2>&1) || status=$?
check "EngineScript's packages are installed at @stable and the admin's own with its constraint" "${status}:$(tr '\n' ';' < "${WP_LOG}")" \
  "0:package install pantheon-systems/wp_launch_check:@stable --allow-root;package install wp-cli/doctor-command:@stable --allow-root;package install admin/extra-command:>=1.0 <2.0 --allow-root;"
check "the old folder is removed once all are in" "$(test -e "${ES_OLD_WP_CLI_PACKAGES_DIR}" && echo kept || echo removed)" "removed"
check "the shared folder can be read by everyone" "$(stat -c %a "${ES_WP_CLI_PACKAGES_DIR}")" "755"
check "Composer's settings stay in the upgrade" "${COMPOSER_HOME:-unset}:${WP_CLI_PACKAGES_DIR:-unset}" "unset:unset"
: > "${WP_LOG}"
status=0
migrate_wp_cli_packages_shared > /dev/null 2>&1 || status=$?
check "a server without the old folder: nothing is installed again" "${status}:$(cat "${WP_LOG}")" "0:"
mkdir -p "${ES_OLD_WP_CLI_PACKAGES_DIR}"
printf '{"require": {"fail/package": "^1.0"}}\n' > "${ES_OLD_WP_CLI_PACKAGES_DIR}/composer.json"
status=0
migrate_wp_cli_packages_shared > /dev/null 2>&1 || status=$?
check "a package that fails keeps the old folder, and the next update tries again" \
  "${status}:$(test -e "${ES_OLD_WP_CLI_PACKAGES_DIR}/composer.json" && echo kept || echo removed)" "1:kept"
unset ES_COMPOSER_HOME ES_WP_CLI_PACKAGES_DIR ES_OLD_WP_CLI_PACKAGES_DIR WP_LOG WP_CLI_BIN

echo "migrate_nginx_purge_anchor"
export ES_NGINX_GLOBALS="${WORK}/purge"
PURGE_CONF="${ES_NGINX_GLOBALS}/purge-cache.conf"
PURGE_TEMPLATE="${REPO_ROOT}/config/etc/nginx/globals/purge-cache.conf"
mkdir -p "${ES_NGINX_GLOBALS}"
NGINX_T=0 RELOADS=0 NGINX_ACTIVE=0
nginx() { return "${NGINX_T}"; }
systemctl() {
  case "$1" in
    is-active) return "${NGINX_ACTIVE}" ;;
    reload) RELOADS=$((RELOADS + 1)) ;;
  esac
}
# The file before 2026-12-18: the pattern without its ^ anchor
old_purge_conf() { sed 's|^location ~ \^/purge(/\.\*) {$|location ~ /purge(/.*) {|' "${PURGE_TEMPLATE}" > "${PURGE_CONF}"; }
run_purge_upgrade() {
  RUN=0
  migrate_nginx_purge_anchor > /dev/null 2>&1 || RUN=$?
}
old_purge_conf
check "the template's purge location is anchored, and the old file's is not" \
  "$(grep -cxF 'location ~ ^/purge(/.*) {' "${PURGE_TEMPLATE}"):$(grep -cxF 'location ~ /purge(/.*) {' "${PURGE_CONF}")" "1:1"
check "no other Nginx location matches /purge/ unanchored" \
  "$(grep -rhE '^[[:space:]]*location[[:space:]]+~\*?[[:space:]]+/purge' "${REPO_ROOT}/config/etc/nginx" | wc -l | tr -d ' ')" "0"
run_purge_upgrade
check "it anchors the pattern, and Nginx reloads once" "${RUN}:${RELOADS}" "0:1"
check "the file is then the same as the template" "$(cmp -s "${PURGE_CONF}" "${PURGE_TEMPLATE}" && echo same)" "same"
check "no backup file is left" "$(find "${ES_NGINX_GLOBALS}" -type f | wc -l | tr -d ' ')" "1"
run_purge_upgrade
check "running it again changes nothing" "${RUN}:${RELOADS}:$(cmp -s "${PURGE_CONF}" "${PURGE_TEMPLATE}" && echo same)" "0:1:same"
old_purge_conf
NGINX_ACTIVE=1
run_purge_upgrade
check "a stopped Nginx is not reloaded" "${RUN}:${RELOADS}:$(cmp -s "${PURGE_CONF}" "${PURGE_TEMPLATE}" && echo same)" "0:1:same"
NGINX_ACTIVE=0
old_purge_conf
cp "${PURGE_CONF}" "${WORK}/purge.before"
NGINX_T=1
run_purge_upgrade
check "a failed nginx -t is reported, and does not reload Nginx" "${RUN}:${RELOADS}" "1:1"
check "and puts the file back" "$(cmp -s "${PURGE_CONF}" "${WORK}/purge.before" && find "${ES_NGINX_GLOBALS}" -type f | wc -l | tr -d ' ')" "1"
NGINX_T=0
sed -i 's|^location ~ /purge(/\.\*) {$|location ~ /purge/(.*) {|' "${PURGE_CONF}"
cp "${PURGE_CONF}" "${WORK}/purge.custom"
run_purge_upgrade
check "an owner's own purge location is left alone, with an error" \
  "${RUN}:${RELOADS}:$(cmp -s "${PURGE_CONF}" "${WORK}/purge.custom" && echo same)" "1:1:same"
rm -f "${PURGE_CONF}"
run_purge_upgrade
check "a server without the file is fine" "${RUN}:${RELOADS}" "0:1"
unset -f nginx systemctl old_purge_conf run_purge_upgrade
unset ES_NGINX_GLOBALS

echo "migrate_nginx_uploads_folder_index, migrate_nginx_cache_inactive, migrate_nginx_admin_real_ip, and migrate_nginx_oom_policy"
export ES_NGINX_GLOBALS="${WORK}/audit/globals" ES_NGINX_CONF="${WORK}/audit/nginx.conf" ES_NGINX_ADMIN="${WORK}/audit/admin" ES_SYSTEMD_DIR="${WORK}/audit/systemd"
AUDIT_NGINX="${REPO_ROOT}/config/etc/nginx"
AUDIT_UNIT="${REPO_ROOT}/config/etc/systemd/system/nginx.service"
AUDIT_MAPS="${ES_NGINX_GLOBALS}/map-cache.conf"
AUDIT_VHOST="${ES_NGINX_ADMIN}/admin.example.com.conf"
mkdir -p "${ES_NGINX_GLOBALS}" "${ES_NGINX_ADMIN}" "${ES_SYSTEMD_DIR}"
nginx() { return "${NGINX_T}"; }
systemctl() {
  case "$1" in
    is-active) return 0 ;;
    reload) RELOADS=$((RELOADS + 1)) ;;
    daemon-reload) DAEMON_RELOADS=$((DAEMON_RELOADS + 1)) ;;
  esac
}
# The four files as they were before 2026-12-22
old_audit_files() {
  RELOADS=0 DAEMON_RELOADS=0 NGINX_T=0
  sed -e '/^  # Look the path up again after an internal redirect/,/^  volatile;$/d' "${AUDIT_NGINX}/globals/map-cache.conf" > "${AUDIT_MAPS}"
  sed 's/ inactive=9h / inactive=1d /' "${AUDIT_NGINX}/nginx.conf" > "${ES_NGINX_CONF}"
  sed '/^RestartSec=5s$/,/^OOMPolicy=continue$/{/^RestartSec=5s$/!d}' "${AUDIT_UNIT}" > "${ES_SYSTEMD_DIR}/nginx.service"
  sed -e 's/YOURDOMAIN/example.com/g' -e "/^  # The visitor's address instead of Cloudflare's/,/real-ip\.conf;\$/d" "${AUDIT_NGINX}/admin/admin.your-domain.conf" \
    | awk '/^  server_name admin\./ { print; getline; next } { print }' > "${AUDIT_VHOST}"
  cp "${AUDIT_NGINX}/admin/admin.localhost.conf" "${ES_NGINX_ADMIN}/"
  cp "${AUDIT_NGINX}/globals/real-ip.conf" "${ES_NGINX_GLOBALS}/"
  echo 'real_ip_header CF-Connecting-IP;' > "${ES_NGINX_GLOBALS}/cloudflare.conf"
}
run_audit_upgrades() {
  local upgrade
  RUN=""
  for upgrade in migrate_nginx_uploads_folder_index migrate_nginx_cache_inactive migrate_nginx_admin_real_ip migrate_nginx_oom_policy; do
    if "${upgrade}" > /dev/null 2>&1; then RUN+="0"; else RUN+="1"; fi
  done
}
# Which of the four files are the same as the templates
audit_same() {
  cmp -s "${AUDIT_MAPS}" "${AUDIT_NGINX}/globals/map-cache.conf" && printf 'maps '
  cmp -s "${ES_NGINX_CONF}" "${AUDIT_NGINX}/nginx.conf" && printf 'nginx '
  cmp -s "${AUDIT_VHOST}" <(sed 's/YOURDOMAIN/example.com/g' "${AUDIT_NGINX}/admin/admin.your-domain.conf") && printf 'admin '
  cmp -s "${ES_SYSTEMD_DIR}/nginx.service" "${AUDIT_UNIT}" && printf 'unit'
}
old_audit_files
check "the old files differ from the templates" "$(audit_same)" ""
run_audit_upgrades
check "they run, Nginx reloads for its three files, and systemd reads the unit" "${RUN}:${RELOADS}:${DAEMON_RELOADS}" "0000:3:1"
check "every file is then the same as its template" "$(audit_same)" "maps nginx admin unit"
check "the default server's file is left alone" \
  "$(cmp -s "${ES_NGINX_ADMIN}/admin.localhost.conf" "${AUDIT_NGINX}/admin/admin.localhost.conf" && echo same)" "same"
check "no backup files are left" "$(find "${WORK}/audit" -type f | wc -l | tr -d ' ')" "7"
run_audit_upgrades
check "running them again changes nothing" "${RUN}:${RELOADS}:${DAEMON_RELOADS}:$(audit_same)" "0000:3:1:maps nginx admin unit"
old_audit_files
cp -R "${WORK}/audit" "${WORK}/audit.before"
NGINX_T=1
run_audit_upgrades
check "a failed nginx -t is reported for each Nginx file, without a reload" "${RUN}:${RELOADS}" "1110:0"
check "and puts all three back" "$(diff -rq -x systemd "${WORK}/audit" "${WORK}/audit.before" && echo same)" "same"
old_audit_files
sed -i 's/ inactive=1d / inactive=2d /' "${ES_NGINX_CONF}"
sed -i 's/^map \$uri \$es_uploads_php {$/map $uri $my_uploads {/' "${AUDIT_MAPS}"
sed -i 's/^RestartSec=5s$/RestartSec=9s/' "${ES_SYSTEMD_DIR}/nginx.service"
sed -i 's|^  server_name admin\..*|&\n  include /etc/nginx/globals/cloudflare.conf;|' "${AUDIT_VHOST}"
rm -rf "${WORK}/audit.before"
cp -R "${WORK}/audit" "${WORK}/audit.before"
run_audit_upgrades
check "an owner's own values are left alone, with an error where the protection is missing" \
  "${RUN}:${RELOADS}:${DAEMON_RELOADS}:$(diff -rq "${WORK}/audit" "${WORK}/audit.before" && echo same)" "1001:0:0:same"
rm -rf "${WORK}/audit" "${WORK}/audit.before"
run_audit_upgrades
check "a server without the files is fine" "${RUN}" "0000"
unset -f nginx systemctl old_audit_files run_audit_upgrades audit_same
unset ES_NGINX_GLOBALS ES_NGINX_CONF ES_NGINX_ADMIN ES_SYSTEMD_DIR

echo "migrate_nginx_css_js_file_cache"
export ES_NGINX_GLOBALS="${WORK}/css-js"
CSS_JS_TEMPLATE="${REPO_ROOT}/config/etc/nginx/globals/static-files.conf"
CSS_JS_CONF="${ES_NGINX_GLOBALS}/static-files.conf"
mkdir -p "${ES_NGINX_GLOBALS}"
nginx() { return "${NGINX_T}"; }
systemctl() {
  if [[ "$1" == "reload" ]]; then RELOADS=$((RELOADS + 1)); fi
}
# static-files.conf as it was before 2026-12-23
old_static_files() {
  RELOADS=0 NGINX_T=0
  sed -e '/^  # Look on the disk for every request/,/^  open_file_cache off;$/d' "${CSS_JS_TEMPLATE}" > "${CSS_JS_CONF}"
}
run_css_js_upgrade() {
  if migrate_nginx_css_js_file_cache > /dev/null 2>&1; then RUN=0; else RUN=1; fi
}
check "the template turns the file cache off in two locations" "$(grep -c '^  open_file_cache off;$' "${CSS_JS_TEMPLATE}")" "2"
old_static_files
check "the old file does not" "$(grep -c 'open_file_cache' "${CSS_JS_CONF}")" "0"
run_css_js_upgrade
check "it runs, and Nginx reloads" "${RUN}:${RELOADS}" "0:1"
check "the file is then the same as the template" "$(cmp -s "${CSS_JS_CONF}" "${CSS_JS_TEMPLATE}" && echo same)" "same"
run_css_js_upgrade
check "running it again changes nothing" "${RUN}:${RELOADS}:$(cmp -s "${CSS_JS_CONF}" "${CSS_JS_TEMPLATE}" && echo same)" "0:1:same"
check "no backup file is left" "$(find "${ES_NGINX_GLOBALS}" -type f | wc -l | tr -d ' ')" "1"
old_static_files
cp "${CSS_JS_CONF}" "${WORK}/static-files.before"
NGINX_T=1
run_css_js_upgrade
check "a failed nginx -t puts the file back, without a reload" "${RUN}:${RELOADS}:$(cmp -s "${CSS_JS_CONF}" "${WORK}/static-files.before" && echo same)" "1:0:same"
old_static_files
sed -i 's|^location ~\* \\\.(?:css.*|&\n  open_file_cache max=50;|' "${CSS_JS_CONF}"
run_css_js_upgrade
check "a location with an owner's own value keeps it; the other gets the line" \
  "${RUN}:$(grep -c 'open_file_cache max=50;' "${CSS_JS_CONF}"):$(grep -c '^  open_file_cache off;$' "${CSS_JS_CONF}"):$(grep -A3 'boost-cache/static/' "${CSS_JS_CONF}" | grep -c 'open_file_cache off;')" "0:1:1:1"
old_static_files
sed -i 's|^location ~\* \\\.(?:css.*|location ~* \\.(?:css\|js)$ {|' "${CSS_JS_CONF}"
cp "${CSS_JS_CONF}" "${WORK}/static-files.before"
run_css_js_upgrade
check "a file without EngineScript's location is left alone, with an error" "${RUN}:${RELOADS}:$(cmp -s "${CSS_JS_CONF}" "${WORK}/static-files.before" && echo same)" "1:0:same"
rm -rf "${ES_NGINX_GLOBALS}" "${WORK}/static-files.before"
run_css_js_upgrade
check "a server without the file is fine" "${RUN}" "0"
unset -f nginx systemctl old_static_files run_css_js_upgrade
unset ES_NGINX_GLOBALS

echo "migrate_nginx_page_aio"
export ES_NGINX_GLOBALS="${WORK}/page-aio"
AIO_TEMPLATE="${REPO_ROOT}/config/etc/nginx/globals/php-fpm.conf"
AIO_CONF="${ES_NGINX_GLOBALS}/php-fpm.conf"
mkdir -p "${ES_NGINX_GLOBALS}"
nginx() { return "${NGINX_T}"; }
systemctl() {
  if [[ "$1" == "reload" ]]; then RELOADS=$((RELOADS + 1)); fi
}
# php-fpm.conf as it was before 2026-12-26
old_page_aio() {
  RELOADS=0 NGINX_T=0
  sed -e '/^# Read cached pages directly/,/^$/d' "${AIO_TEMPLATE}" > "${AIO_CONF}"
}
run_page_aio() {
  if migrate_nginx_page_aio > /dev/null 2>&1; then RUN=0; else RUN=1; fi
}
aio_same() { if cmp -s "${AIO_CONF}" "$1"; then echo same; else echo different; fi; }
check "the template turns asynchronous reads off once" "$(grep -c '^aio off;$' "${AIO_TEMPLATE}")" "1"
old_page_aio
cp "${AIO_CONF}" "${WORK}/php-fpm.before"
check "the old file does not" "$(grep -c 'aio' "${AIO_CONF}")" "0"
run_page_aio
check "it runs, and Nginx reloads" "${RUN}:${RELOADS}" "0:1"
check "the file is then the same as the template" "$(aio_same "${AIO_TEMPLATE}")" "same"
run_page_aio
check "running it again changes nothing" "${RUN}:${RELOADS}:$(aio_same "${AIO_TEMPLATE}")" "0:1:same"
check "no backup file is left" "$(find "${ES_NGINX_GLOBALS}" -type f | wc -l | tr -d ' ')" "1"
old_page_aio
NGINX_T=1
run_page_aio
check "a failed nginx -t puts the file back, without a reload" "${RUN}:${RELOADS}:$(aio_same "${WORK}/php-fpm.before")" "1:0:same"
old_page_aio
echo "aio threads;" >> "${AIO_CONF}"
cp "${AIO_CONF}" "${WORK}/php-fpm.before"
run_page_aio
check "an owner's own aio line stays, without a reload" "${RUN}:${RELOADS}:$(aio_same "${WORK}/php-fpm.before")" "0:0:same"
old_page_aio
sed -i 's/^fastcgi_cache EngineScriptWP;$/fastcgi_cache MyCache;/' "${AIO_CONF}"
cp "${AIO_CONF}" "${WORK}/php-fpm.before"
run_page_aio
check "a file without EngineScript's cache line is left alone, with an error" "${RUN}:${RELOADS}:$(aio_same "${WORK}/php-fpm.before")" "1:0:same"
rm -rf "${ES_NGINX_GLOBALS}" "${WORK}/php-fpm.before"
run_page_aio
check "a server without the file is fine" "${RUN}" "0"
unset -f nginx systemctl old_page_aio run_page_aio aio_same
unset ES_NGINX_GLOBALS

echo "keep_ufw_log_martians"
export ES_UFW_SYSCTL="${WORK}/ufw-sysctl.conf"
printf '%s\n' '# Martians' 'net/ipv4/icmp_echo_ignore_all=0' 'net/ipv4/conf/all/log_martians=0' 'net/ipv4/conf/default/log_martians=0' > "${ES_UFW_SYSCTL}"
keep_ufw_log_martians
check "UFW's own file no longer turns log_martians off, and keeps its other lines" "$(paste -sd';' "${ES_UFW_SYSCTL}")" \
  "# Martians;net/ipv4/icmp_echo_ignore_all=0;net/ipv4/conf/all/log_martians=1;net/ipv4/conf/default/log_martians=1"
rm -f "${ES_UFW_SYSCTL}"
keep_ufw_log_martians
check "a server without UFW's file is fine" "$?:$(test -e "${ES_UFW_SYSCTL}" && echo created)" "0:"
unset ES_UFW_SYSCTL

echo "forget_upgrade_done"
record_upgrade_done es_test_forget
record_upgrade_done es_test_forget_keep
forget_upgrade_done es_test_forget
check "the upgrade's record is removed, and only that one" "$(upgrade_is_done es_test_forget && echo kept || echo removed):$(upgrade_is_done es_test_forget_keep && echo kept || echo removed)" "removed:kept"
forget_upgrade_done es_test_forget_missing
check "forgetting an upgrade that has no record succeeds" "$?" "0"

echo "run_upgrades and the update's summary"
export ENGINESCRIPT_UPGRADES_FAILED_FILE="${WORK}/var/lib/enginescript/upgrades-failed.conf"
ES_STEP_ERROR_LOG="${WORK}/step-errors.log"
# The errors each upgrade left, collected rather than appended to the server's log
print_last_errors() {
  if [[ -s "${ES_STEP_ERROR_LOG}" ]]; then
    cat "${ES_STEP_ERROR_LOG}" >> "${WORK}/upgrade-errors.log"
  fi
  : > "${ES_STEP_ERROR_LOG}"
}
NOTES=0
NOTE_TEXT=""
notify_admin() { NOTES=$((NOTES + 1)); NOTE_TEXT="$2"; }
RUNS=0
es_test_new_upgrade() { RUNS=$((RUNS + 1)); echo "Doing the new upgrade..."; }
es_test_broken_upgrade() { echo "it broke" >&2; return 1; }
ENTRIES=("es_test_upgrade|An upgrade that ran before" "es_test_new_upgrade|A new upgrade" "es_test_broken_upgrade|A broken upgrade")
run_upgrades "${ENTRIES[@]}" > "${WORK}/run.out"
check "an upgrade that ran before is skipped" "${RUNS}:$(grep -c 'An upgrade that ran before' <(print_upgrade_summary))" "1:0"
check "the new upgrade is applied" "${UPGRADES_APPLIED[*]}" "es_test_new_upgrade|A new upgrade"
check "the broken upgrade failed" "${UPGRADES_FAILED[*]}" "es_test_broken_upgrade|A broken upgrade"
check "the upgrades still print as they run" "$(cat "${WORK}/run.out")" "Doing the new upgrade..."
check "the broken upgrade's error is kept" "$(grep -c 'it broke' "${WORK}/upgrade-errors.log")" "1"
check "the summary lists both, by description" "$(print_upgrade_summary)" "One-time upgrades applied in this update:
  - A new upgrade

WARNING: These one-time upgrades did not finish. Each runs again on the next EngineScript update.
  - A broken upgrade (es_test_broken_upgrade)
Their errors are in /var/log/EngineScript/install-error-log.log."
notify_upgrade_results 0
check "a manual update sends a note for the failure only" "${NOTES}:$(grep -c 'es_test_broken_upgrade' <<< "${NOTE_TEXT}")" "1:1"
check "the failure is remembered" "$(cat "${ENGINESCRIPT_UPGRADES_FAILED_FILE}")" "es_test_broken_upgrade"

echo "The next update"
run_upgrades "${ENTRIES[@]}" > /dev/null
check "only the broken upgrade runs again" "${RUNS}:${#UPGRADES_APPLIED[@]}:${#UPGRADES_FAILED[@]}" "1:0:1"
check "the summary lists only the failure" "$(print_upgrade_summary | head -n 1)" "WARNING: These one-time upgrades did not finish. Each runs again on the next EngineScript update."
notify_upgrade_results 1
check "the same failure sends no second note" "${NOTES}" "1"

echo "A scheduled update that applies upgrades"
es_test_scheduled_upgrade() { :; }
es_test_broken_upgrade() { :; }
run_upgrades "${ENTRIES[@]}" "es_test_scheduled_upgrade|A scheduled upgrade" > /dev/null
notify_upgrade_results 1
check "the admin gets a note listing them" "${NOTES}:${NOTE_TEXT}" "2:EngineScript's daily update applied these one-time upgrades:
- A broken upgrade
- A scheduled upgrade"
check "the failure record is gone once nothing fails" "$([[ -e "${ENGINESCRIPT_UPGRADES_FAILED_FILE}" ]] && echo kept || echo removed)" "removed"
check "the summary has no warning" "$(print_upgrade_summary | grep -c 'WARNING')" "0"

echo "A manual update that applies upgrades"
es_test_manual_upgrade() { :; }
run_upgrades "es_test_manual_upgrade|A manual upgrade" > /dev/null
notify_upgrade_results 0
check "no note: the admin is watching the update" "${NOTES}:${#UPGRADES_APPLIED[@]}" "2:1"

echo "An update with nothing to do"
run_upgrades "${ENTRIES[@]}" "es_test_manual_upgrade|A manual upgrade" > /dev/null
check "the summary is empty" "$(print_upgrade_summary | wc -c | tr -d ' ')" "0"
notify_upgrade_results 1
check "no note" "${NOTES}" "2"
unset -f print_last_errors notify_admin
unset ENGINESCRIPT_UPGRADES_FAILED_FILE

echo ""
echo "Passed: ${TESTS_PASSED}, failed: ${TESTS_FAILED}"
[[ "${TESTS_FAILED}" -eq 0 ]]
