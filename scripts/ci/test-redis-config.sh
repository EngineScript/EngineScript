#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript CI Test: Redis Configuration of Sites and Existing Servers
#----------------------------------------------------------------------------------
# assign_site_redis_database must give each site the lowest Redis database number no other
# site uses, and double "databases" in redis.conf when every number is taken;
# migrate_redis_databases must raise older servers to 128 databases and move sites that share
# a number; new_site_redis_prefix must never give a site a key prefix that another site uses, and
# migrate_redis_prefixes must replace the shared, empty, and missing ones; migrate_redis_lazy_user_flush must add lazyfree-lazy-user-flush to older servers'
# redis.conf and apply it to the running Redis; migrate_redis_tcp_off must set port 0 in older
# servers' redis.conf, and apply_redis_port_setting apply it to the running Redis without a
# restart; clear_redis_cache must use the socket. Sites are wp-config.php copies of EngineScript's
# template in a temporary sites directory; restart_service, systemctl, and redis-cli are replaced
# with stand-ins that record what they were asked to do.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
export ES_REDIS_CONF="${WORK}/redis.conf"
export ES_SITES_ROOT="${WORK}/sites"
TEMPLATE="${REPO_ROOT}/config/var/www/wordpress/wp-config.php"

# redis-cli stand-in: records its arguments, answers OK unless REDIS_DOWN is set. CONFIG GET port
# answers REDIS_LIVE_PORT; CONFIG SET port fails when REDIS_PORT_SET_FAILS is set.
mkdir -p "${WORK}/bin"
export REDIS_CLI_LOG="${WORK}/redis-cli.log"
# --scan prints the keys listed in REDIS_SCAN_KEYS that match its --pattern (a glob)
export REDIS_SCAN_KEYS="${WORK}/scan-keys.txt"
: > "${REDIS_SCAN_KEYS}"
cat > "${WORK}/bin/redis-cli" << 'EOF'
#!/usr/bin/env bash
echo "$*" >> "${REDIS_CLI_LOG}"
[[ -n "${REDIS_DOWN:-}" ]] && exit 1
if [[ " $* " == *" --scan "* ]]; then
  pattern=""
  while [[ $# -gt 0 ]]; do [[ "$1" == "--pattern" ]] && pattern="$2"; shift; done
  while IFS= read -r key; do
    # shellcheck disable=SC2053 # the pattern is a glob on purpose
    [[ "${key}" == ${pattern} ]] && echo "${key}"
  done < "${REDIS_SCAN_KEYS}"
  exit 0
fi
if [[ " $* " == *" CONFIG GET port "* ]]; then
  printf 'port\n%s\n' "${REDIS_LIVE_PORT:-6379}"
  exit 0
fi
if [[ " $* " == *" CONFIG SET port "* && -n "${REDIS_PORT_SET_FAILS:-}" ]]; then
  echo "ERR CONFIG SET failed"
  exit 0
fi
echo "OK"
EOF
chmod +x "${WORK}/bin/redis-cli"
export PATH="${WORK}/bin:${PATH}"

# Read by enginescript-common.sh
# shellcheck disable=SC2034
SUPPORTED_PHP_VERSIONS=(
  "8.3"
  "8.4"
  "8.5"
)
source "${REPO_ROOT}/scripts/functions/shared/enginescript-common.sh"
# shellcheck source=scripts/functions/shared/enginescript-upgrades.sh
source "${REPO_ROOT}/scripts/functions/shared/enginescript-upgrades.sh"
# shellcheck source=scripts/functions/shared/enginescript-shared-vhost.sh
source "${REPO_ROOT}/scripts/functions/shared/enginescript-shared-vhost.sh"

RESTARTS=0
restart_service() {
  RESTARTS=$((RESTARTS + 1))
}

# PHP-FPM runs; its reloads go to the same log as redis-cli's calls, to check their order
# shellcheck disable=SC2034  # read by clear_moved_redis_keys (enginescript-upgrades.sh)
PHP_VER="8.5"
systemctl() {
  if [[ "$1" == "reload" ]]; then
    echo "reload $2" >> "${REDIS_CLI_LOG}"
  fi
}

TESTS_PASSED=0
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

# Start from EngineScript's redis.conf with the given "databases" value and no sites
reset_server() {
  sed "s/^databases .*/databases $1/" "${REPO_ROOT}/config/etc/redis/redis.conf" > "${ES_REDIS_CONF}"
  rm -rf "${ES_SITES_ROOT}"
  mkdir -p "${ES_SITES_ROOT}"
  RESTARTS=0
}

# Create a site from the template; with a number, set it as an older version would have
add_site() {
  mkdir -p "${ES_SITES_ROOT}/$1/html"
  cp "${TEMPLATE}" "${ES_SITES_ROOT}/$1/html/wp-config.php"
  if [[ -n "${2:-}" ]]; then
    sed -i "s/WP_REDIS_DATABASE', 0/WP_REDIS_DATABASE', $2/" "${ES_SITES_ROOT}/$1/html/wp-config.php"
  fi
}

new_site() {
  add_site "$1"
  assign_site_redis_database "${ES_SITES_ROOT}/$1/html/wp-config.php" > /dev/null
}

db_of() {
  get_site_redis_database "${ES_SITES_ROOT}/$1/html/wp-config.php"
}

# Create a site with a database number, a key prefix, and the table prefix wp_
add_prefixed_site() {
  add_site "$1" "$2"
  sed -i -e "s/SEDREDISPREFIX/$3/" -e "s/SEDPREFIX_/wp_/" "${ES_SITES_ROOT}/$1/html/wp-config.php"
}

prefix_of() {
  get_site_redis_prefix "${ES_SITES_ROOT}/$1/html/wp-config.php"
}

# Usage: matches "<description>" "<value>" "<regular expression>"
matches() {
  if [[ "$2" =~ $3 ]]; then
    pass "$1"
  else
    fail "$1 ('$2' does not match $3)"
  fi
}

echo "Template and redis.conf"
check "the template sets WP_REDIS_DATABASE 0" "$(get_site_redis_database "${TEMPLATE}")" "0"
check "redis.conf sets 128 databases" "$(ES_REDIS_CONF="${REPO_ROOT}/config/etc/redis/redis.conf" get_redis_database_count)" "128"

echo "New sites take the lowest free number"
reset_server 128
new_site a.test
new_site b.test
new_site c.test
check "first three sites" "$(db_of a.test) $(db_of b.test) $(db_of c.test)" "0 1 2"
rm -rf "${ES_SITES_ROOT}/b.test"
new_site d.test
check "a site added after a removal takes the freed number" "$(db_of d.test)" "1"
new_site e.test
check "the next site takes the next free number" "$(db_of e.test)" "3"
check "no Redis restart while numbers are free" "${RESTARTS}" "0"
check "databases unchanged" "$(get_redis_database_count)" "128"
assign_site_redis_database "${ES_SITES_ROOT}/e.test/html/wp-config.php" > /dev/null
check "assigning again keeps a site on its own number (it does not count itself)" "$(db_of e.test)" "3"
if grep -q "define( 'WP_REDIS_DATABASE', 3 ); // EngineScript gives each site its own database number" "${ES_SITES_ROOT}/e.test/html/wp-config.php"; then
  pass "only the number changes in wp-config.php"
else
  fail "the WP_REDIS_DATABASE line was changed beyond its number"
fi

echo "All numbers taken: the number of databases doubles"
reset_server 4
for site in s0 s1 s2 s3; do new_site "${site}.test"; done
check "four sites fill four databases" "$(db_of s0.test) $(db_of s1.test) $(db_of s2.test) $(db_of s3.test)" "0 1 2 3"
check "no restart yet" "${RESTARTS}" "0"
new_site s4.test
check "the fifth site gets number 4" "$(db_of s4.test)" "4"
check "databases doubled to 8" "$(get_redis_database_count)" "8"
check "Redis restarted once" "${RESTARTS}" "1"
if grep -qx 'databases 8' "${ES_REDIS_CONF}"; then
  pass "redis.conf has exactly 'databases 8'"
else
  fail "redis.conf 'databases' line is wrong: $(grep '^databases' "${ES_REDIS_CONF}")"
fi

echo "No 'databases' setting: the site keeps its number"
reset_server 128
sed -i '/^databases /d' "${ES_REDIS_CONF}"
add_site x.test
if assign_site_redis_database "${ES_SITES_ROOT}/x.test/html/wp-config.php" > /dev/null 2>&1; then
  fail "assigning without a 'databases' setting should fail"
else
  pass "assigning without a 'databases' setting fails"
fi
check "the site keeps 0" "$(db_of x.test)" "0"

echo "Update from an older version"
# An older server: 3 sites added, one removed, one added (shares 2), and the count of sites
# as databases. "databases 12" checks that the setting is replaced exactly.
reset_server 12
add_site a.test 0
add_site c.test 2
add_site d.test 2
add_site e.test 15
migrate_redis_databases > /dev/null
check "databases raised to 128" "$(get_redis_database_count)" "128"
check "Redis restarted once" "${RESTARTS}" "1"
check "the first site keeps a shared number" "$(db_of c.test)" "2"
check "the other site moves to the lowest free number" "$(db_of d.test)" "1"
check "unshared sites keep their numbers" "$(db_of a.test) $(db_of e.test)" "0 15"
RESTARTS=0
migrate_redis_databases > /dev/null
check "a second run changes nothing" "$(db_of a.test) $(db_of c.test) $(db_of d.test) $(db_of e.test) $(get_redis_database_count) ${RESTARTS}" "0 2 1 15 128 0"

echo "Update on a server with more databases than the minimum"
reset_server 256
add_site a.test 0
add_site b.test 200
add_site c.test 200
migrate_redis_databases > /dev/null
check "databases kept at 256, no restart" "$(get_redis_database_count) ${RESTARTS}" "256 0"
check "the shared number is split" "$(db_of b.test) $(db_of c.test)" "200 1"

echo "Update: a number out of range moves"
reset_server 128
add_site a.test 0
add_site b.test 300
migrate_redis_databases > /dev/null
check "the out-of-range site moves to the lowest free number" "$(db_of b.test)" "1"

echo "Update: lazyfree-lazy-user-flush"
check "the template sets it" "$(grep -c '^lazyfree-lazy-user-flush yes$' "${REPO_ROOT}/config/etc/redis/redis.conf")" "1"
# An older server's redis.conf: the template without the setting
reset_server 128
sed -i '/^lazyfree-lazy-user-flush /d' "${ES_REDIS_CONF}"
: > "${REDIS_CLI_LOG}"
migrate_redis_lazy_user_flush > /dev/null
check "added once" "$(grep -c '^lazyfree-lazy-user-flush yes$' "${ES_REDIS_CONF}")" "1"
check "added right after lazyfree-lazy-user-del" "$(grep -A1 '^lazyfree-lazy-user-del ' "${ES_REDIS_CONF}" | tail -1)" "lazyfree-lazy-user-flush yes"
check "applied to the running Redis over the socket" "$(cat "${REDIS_CLI_LOG}")" "-s /run/redis/redis-server.sock CONFIG SET lazyfree-lazy-user-flush yes"
check "no Redis restart" "${RESTARTS}" "0"
: > "${REDIS_CLI_LOG}"
migrate_redis_lazy_user_flush > /dev/null
check "a second run changes nothing" "$(grep -c '^lazyfree-lazy-user-flush ' "${ES_REDIS_CONF}") $(wc -c < "${REDIS_CLI_LOG}" | tr -d ' ')" "1 0"
# A server where the administrator set it to no: kept
reset_server 128
sed -i 's/^lazyfree-lazy-user-flush yes$/lazyfree-lazy-user-flush no/' "${ES_REDIS_CONF}"
migrate_redis_lazy_user_flush > /dev/null
check "an existing 'no' is kept" "$(grep '^lazyfree-lazy-user-flush ' "${ES_REDIS_CONF}")" "lazyfree-lazy-user-flush no"
# Redis not running: the file still gets the setting
reset_server 128
sed -i '/^lazyfree-lazy-user-flush /d' "${ES_REDIS_CONF}"
if REDIS_DOWN=1 migrate_redis_lazy_user_flush > /dev/null; then
  check "Redis not running: still added to the file" "$(grep -c '^lazyfree-lazy-user-flush yes$' "${ES_REDIS_CONF}")" "1"
else
  fail "migrate_redis_lazy_user_flush failed with Redis not running"
fi

echo "Removing a site: only its own Redis keys are deleted"
reset_server 128
add_site gone.test 3
sed -i -e "s/SEDREDISPREFIX/es_aaaaaaaaaaaa/" -e "s/SEDPREFIX_/abc_/" "${ES_SITES_ROOT}/gone.test/html/wp-config.php"
cat > "${REDIS_SCAN_KEYS}" << 'EOF'
es_aaaaaaaaaaaaabc:options:alloptions
es_aaaaaaaaaaaaabc:posts:12
es_aaaaaaaaaaaaabcd:options:alloptions
es_bbbbbbbbbbbbxyz:options:alloptions
EOF
: > "${REDIS_CLI_LOG}"
flush_site_redis_cache "${ES_SITES_ROOT}/gone.test/html/wp-config.php" > /dev/null
check "scans the site's database for its exact key prefix" "$(grep -c -- '-n 3 --scan --pattern es_aaaaaaaaaaaaabc:\*' "${REDIS_CLI_LOG}")" "1"
check "deletes only the site's keys" "$(grep 'UNLINK' "${REDIS_CLI_LOG}")" "-s /run/redis/redis-server.sock -n 3 UNLINK es_aaaaaaaaaaaaabc:options:alloptions es_aaaaaaaaaaaaabc:posts:12"
check "no FLUSHDB, FLUSHALL, or restart" "$(grep -c 'FLUSH' "${REDIS_CLI_LOG}") ${RESTARTS}" "0 0"
add_site placeholder.test
: > "${REDIS_CLI_LOG}"
flush_site_redis_cache "${ES_SITES_ROOT}/placeholder.test/html/wp-config.php" > /dev/null
check "an unfilled template prefix deletes nothing" "$(grep -c 'UNLINK' "${REDIS_CLI_LOG}")" "0"
if flush_site_redis_cache "${ES_SITES_ROOT}/missing.test/html/wp-config.php" > /dev/null; then
  pass "a missing wp-config.php: nothing to do"
else
  fail "flush_site_redis_cache failed without wp-config.php"
fi
: > "${REDIS_SCAN_KEYS}"

echo "A site without a database number uses 0"
reset_server 128
add_site a.test
sed -i '/WP_REDIS_DATABASE/d' "${ES_SITES_ROOT}/a.test/html/wp-config.php"
check "a site that sets no number counts as 0" "$(db_of a.test)" "0"
new_site b.test
check "so a new site does not take 0" "$(db_of b.test)" "1"
add_site quoted.test
sed -i "s/WP_REDIS_DATABASE', 0/WP_REDIS_DATABASE', '2'/" "${ES_SITES_ROOT}/quoted.test/html/wp-config.php"
check "a number in quotes counts too" "$(db_of quoted.test)" "2"
add_site c.test
sed -i "s|^define( 'WP_REDIS_DATABASE'|//&|" "${ES_SITES_ROOT}/c.test/html/wp-config.php"
check "so does a site whose line is commented out" "$(db_of c.test)" "0"
migrate_redis_databases > /dev/null
check "the update moves the second site on 0 by adding the line" "$(db_of a.test) $(db_of c.test)" "0 3"
check "the line is above the one that loads WordPress" \
  "$(grep -B1 'wp-settings.php' "${ES_SITES_ROOT}/c.test/html/wp-config.php" | head -n 1)" "define( 'WP_REDIS_DATABASE', 3 );"
if command -v php > /dev/null; then
  if php -l "${ES_SITES_ROOT}/c.test/html/wp-config.php" > /dev/null; then
    pass "wp-config.php is still valid PHP"
  else
    fail "wp-config.php is not valid PHP after the line was added"
  fi
fi

echo "New sites: a key prefix no other site uses"
reset_server 128
add_site example.com
configure_redis example.com "${ES_SITES_ROOT}/example.com/html/wp-config.php" > /dev/null
check "made from the whole domain" "$(prefix_of example.com)" "es_$(printf 'example.com' | sha256sum | cut -c1-12)"
add_site example.org
configure_redis example.org "${ES_SITES_ROOT}/example.org/html/wp-config.php" > /dev/null
matches "a domain with the same first letters gets another" "$(prefix_of example.org)" '^es_[0-9a-f]{12}$'
check "the two differ" "$([[ "$(prefix_of example.com)" != "$(prefix_of example.org)" ]] && echo differ)" "differ"
# Another site already has the prefix the new domain would get
taken_prefix="es_$(printf 'new.test' | sha256sum | cut -c1-12)"
add_prefixed_site other.test 5 "${taken_prefix}"
add_site new.test
configure_redis new.test "${ES_SITES_ROOT}/new.test/html/wp-config.php" > /dev/null
matches "a prefix that is taken is replaced by a random one" "$(prefix_of new.test)" '^es_[A-Za-z0-9]{12}$'
check "which is not the taken one" "$([[ "$(prefix_of new.test)" != "${taken_prefix}" ]] && echo differ)" "differ"
check "the other site keeps its prefix" "$(prefix_of other.test)" "${taken_prefix}"
check "a site does not count its own prefix as taken" \
  "$(new_site_redis_prefix new.test "${ES_SITES_ROOT}/other.test/html/wp-config.php")" "${taken_prefix}"
add_site noline.test
sed -i '/WP_REDIS_PREFIX/d' "${ES_SITES_ROOT}/noline.test/html/wp-config.php"
if configure_redis noline.test "${ES_SITES_ROOT}/noline.test/html/wp-config.php" > /dev/null; then
  fail "configure_redis succeeded without setting a prefix"
else
  pass "configure_redis fails when the prefix is not set"
fi
for script in vhost-install vhost-import; do
  check "${script}.sh stops then" "$(grep -c 'configure_redis .* || die ' "${REPO_ROOT}/scripts/functions/vhost/${script}.sh")" "1"
done
check "vhost-staging.sh takes a prefix no other site uses" \
  "$(grep -c 'redis_prefix="$(new_site_redis_prefix "${STAGING}" "${wp_config}")" || return 1' "${REPO_ROOT}/scripts/functions/vhost/vhost-staging.sh")" "1"

echo "Update: shared, empty, and missing key prefixes"
reset_server 128
add_prefixed_site example.com 0 examp
add_prefixed_site example.net 1 other
add_prefixed_site example.org 2 examp
add_prefixed_site noprefix.test 3 ""
add_prefixed_site placeholder.test 4 SEDREDISPREFIX
add_prefixed_site missing.test 5 gone
sed -i '/WP_REDIS_PREFIX/d' "${ES_SITES_ROOT}/missing.test/html/wp-config.php"
cp "${ES_SITES_ROOT}/example.org/html/wp-config.php" "${WORK}/wp-config.before"
cat > "${REDIS_SCAN_KEYS}" << 'EOF'
exampwp:options:alloptions
otherwp:options:alloptions
EOF
: > "${REDIS_CLI_LOG}"
migrate_redis_prefixes > /dev/null
check "the first site keeps the shared prefix, an unshared one stays" "$(prefix_of example.com) $(prefix_of example.net)" "examp other"
check "the second site gets its own" "$(prefix_of example.org)" "es_$(printf 'example.org' | sha256sum | cut -c1-12)"
check "only that line of its wp-config.php changes" \
  "$(diff "${WORK}/wp-config.before" "${ES_SITES_ROOT}/example.org/html/wp-config.php" | grep -c '^[<>]')" "2"
matches "an empty prefix is replaced" "$(prefix_of noprefix.test)" '^es_[0-9a-f]{12}$'
matches "so is the template's placeholder" "$(prefix_of placeholder.test)" '^es_[0-9a-f]{12}$'
matches "a missing one is added" "$(prefix_of missing.test)" '^es_[0-9a-f]{12}$'
check "every site has a different prefix" \
  "$(for site in "${ES_SITES_ROOT}"/*; do prefix_of "${site##*/}"; done | sort -u | wc -l | tr -d ' ')" "6"
check "database numbers stay" "$(db_of example.com) $(db_of example.org) $(db_of missing.test)" "0 2 5"
check "PHP-FPM reloads once, before any key is deleted" \
  "$(grep -c '^reload ' "${REDIS_CLI_LOG}") $(head -n 1 "${REDIS_CLI_LOG}")" "1 reload php8.5-fpm"
check "the old keys are deleted from the changed site's database only" "$(grep 'UNLINK' "${REDIS_CLI_LOG}")" \
  "-s /run/redis/redis-server.sock -n 2 UNLINK exampwp:options:alloptions"
check "no FLUSHDB, FLUSHALL, or restart" "$(grep -c 'FLUSH' "${REDIS_CLI_LOG}" || true) ${RESTARTS}" "0 0"
prefixes_before="$(cat "${ES_SITES_ROOT}"/*/html/wp-config.php | sha256sum)"
: > "${REDIS_CLI_LOG}"
migrate_redis_prefixes > /dev/null
check "a second run changes nothing" "$(cat "${ES_SITES_ROOT}"/*/html/wp-config.php | sha256sum) $(wc -l < "${REDIS_CLI_LOG}" | tr -d ' ')" "${prefixes_before} 0"

echo "Update: sites that share the database number and the prefix"
reset_server 128
add_prefixed_site example.com 0 examp
add_prefixed_site example.org 0 examp
: > "${REDIS_CLI_LOG}"
migrate_redis_prefixes > /dev/null
check "both are separated" "$(db_of example.com) $(db_of example.org) $(prefix_of example.com)" "0 1 examp"
matches "the second site has a new prefix" "$(prefix_of example.org)" '^es_[0-9a-f]{12}$'
check "the keys the two mixed are deleted from the database they shared" \
  "$(grep -c -- '-n 0 UNLINK exampwp:options:alloptions' "${REDIS_CLI_LOG}")" "1"
: > "${REDIS_SCAN_KEYS}"

echo "Update: a prefix that cannot be written"
reset_server 128
add_prefixed_site example.com 0 examp
add_prefixed_site example.org 1 examp
sed -i -e '/WP_REDIS_PREFIX/d' -e '/wp-settings.php/d' "${ES_SITES_ROOT}/example.org/html/wp-config.php"
if migrate_redis_prefixes > /dev/null 2>&1; then
  fail "migrate_redis_prefixes succeeded without setting the prefix"
else
  pass "migrate_redis_prefixes fails, so it runs again on the next update"
fi

echo "No TCP: port 0"
check "the template sets port 0" "$(grep -c '^port 0$' "${REPO_ROOT}/config/etc/redis/redis.conf")" "1"
check "the template keeps the socket" "$(grep -c '^unixsocket /run/redis/redis-server.sock$' "${REPO_ROOT}/config/etc/redis/redis.conf")" "1"
# An older server's redis.conf: the template with TCP on
reset_server 128
sed -i 's/^port 0$/port 6379/' "${ES_REDIS_CONF}"
cp "${ES_REDIS_CONF}" "${WORK}/redis.conf.before"
migrate_redis_tcp_off > /dev/null
check "the update sets port 0" "$(grep -c '^port 0$' "${ES_REDIS_CONF}")" "1"
check "it changes only the port line" "$(diff "${WORK}/redis.conf.before" "${ES_REDIS_CONF}" | grep -c '^[<>]')" "2"
check "no Redis restart" "${RESTARTS}" "0"
check "running it again prints nothing" "$(migrate_redis_tcp_off)" ""
sed -i '/^port /d' "${ES_REDIS_CONF}"
migrate_redis_tcp_off > /dev/null
check "a redis.conf without a port line gets port 0" "$(grep -c '^port 0$' "${ES_REDIS_CONF}")" "1"

echo "Port applied to the running Redis"
: > "${REDIS_CLI_LOG}"
REDIS_LIVE_PORT=6379 apply_redis_port_setting > /dev/null
check "Redis on 6379 is set to port 0 through the socket, without a restart" \
  "$(grep -c '^-s /run/redis/redis-server.sock CONFIG SET port 0$' "${REDIS_CLI_LOG}") ${RESTARTS}" "1 0"
: > "${REDIS_CLI_LOG}"
REDIS_LIVE_PORT=0 apply_redis_port_setting > /dev/null
check "Redis already on port 0 is left alone" "$(grep -c 'CONFIG SET' "${REDIS_CLI_LOG}")" "0"
: > "${REDIS_CLI_LOG}"
REDIS_DOWN=1 apply_redis_port_setting > /dev/null
check "Redis not running: nothing is set, no error" "$?:$(grep -c 'CONFIG SET' "${REDIS_CLI_LOG}")" "0:0"
check "a refused change says it applies at the next start" \
  "$(REDIS_LIVE_PORT=6379 REDIS_PORT_SET_FAILS=1 apply_redis_port_setting 2>&1 > /dev/null | grep -c 'applies when Redis next starts')" "1"

echo "clear_redis_cache"
: > "${REDIS_CLI_LOG}"
clear_redis_cache > /dev/null
check "flushes through the socket" "$(cat "${REDIS_CLI_LOG}")" "-s /run/redis/redis-server.sock FLUSHALL ASYNC"

echo "Update without Redis"
reset_server 128
rm -f "${ES_REDIS_CONF}"
if migrate_redis_databases > /dev/null; then
  pass "no redis.conf: databases step does nothing"
else
  fail "migrate_redis_databases failed without redis.conf"
fi
if migrate_redis_prefixes > /dev/null; then
  pass "no redis.conf: key prefix step does nothing"
else
  fail "migrate_redis_prefixes failed without redis.conf"
fi
if migrate_redis_lazy_user_flush > /dev/null; then
  pass "no redis.conf: lazy flush step does nothing"
else
  fail "migrate_redis_lazy_user_flush failed without redis.conf"
fi
if migrate_redis_tcp_off > /dev/null && apply_redis_port_setting > /dev/null; then
  pass "no redis.conf: the port steps do nothing"
else
  fail "migrate_redis_tcp_off or apply_redis_port_setting failed without redis.conf"
fi

echo ""
echo "Passed: ${TESTS_PASSED}, failed: ${TESTS_FAILED}"
[[ "${TESTS_FAILED}" -eq 0 ]]
