#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript CI Test: Root's Reads and Writes of Files Others Control
#----------------------------------------------------------------------------------
# write_admin_login must refuse the template's PLACEHOLDER login, write a login Nginx accepts,
# leave the file alone when it already holds that login, and replace it when the password changes.
# configure_wp_cli_package_fetching must keep Composer's home in a folder only root can open and
# refuse a home or config.json that is a symbolic link. run_as_www_data must give the command a
# new environment, without root's exported values such as the Cloudflare key. read_as_www_data and
# write_as_www_data must reach the file only through run_as_www_data. chown, runuser, getent, and
# later run_as_www_data are stand-ins, so the test runs without root. Needs openssl and php.

# shellcheck disable=SC2034  # ADMIN_CONTROL_PANEL_* are read by write_admin_login (enginescript-common.sh)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

source "${REPO_ROOT}/scripts/functions/shared/enginescript-common.sh"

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
  local description="$1" actual="$2" expected="$3"
  if [[ "${actual}" == "${expected}" ]]; then
    pass "${description}"
  else
    fail "${description} (expected '${expected}', got '${actual}')"
  fi
}

# Usage: holds "<description>" <command> [arguments]
holds() {
  local description="$1"
  shift
  if "$@" > /dev/null 2>&1; then pass "${description}"; else fail "${description}"; fi
}

# Usage: lacks "<description>" <command> [arguments]: passes when the command fails
lacks() {
  local description="$1"
  shift
  if "$@" > /dev/null 2>&1; then fail "${description}"; else pass "${description}"; fi
}

# The test user stands in for root and www-data
chown() { echo "$*" >> "${WORK}/chown-calls"; }

# True when the password matches the login line's APR1 hash
login_accepts() {
  local line="$1" password="$2" salt # nosemgrep: codacy.bash.security.hard-coded-password -- a parameter, not a password
  salt="$(cut -d '$' -f 3 <<< "${line#*:}")"
  [[ "${line#*:}" == "$(printf '%s' "${password}" | openssl passwd -apr1 -salt "${salt}" -stdin)" ]]
}

echo "The admin login (write_admin_login)"
export ES_ADMIN_HTPASSWD="${WORK}/restricted-access/.htpasswd"

ADMIN_CONTROL_PANEL_USERNAME="PLACEHOLDER"
ADMIN_CONTROL_PANEL_PASSWORD="PLACEHOLDER" # nosemgrep: generic.secrets.gitleaks.hashicorp-tf-password.hashicorp-tf-password -- the template's placeholder, not a password
lacks "the template's PLACEHOLDER login is refused" write_admin_login
lacks "and no file is written" test -e "${ES_ADMIN_HTPASSWD}"
ADMIN_CONTROL_PANEL_USERNAME="owner"
ADMIN_CONTROL_PANEL_PASSWORD=""
lacks "an empty password is refused" write_admin_login
ADMIN_CONTROL_PANEL_USERNAME="own:er"
ADMIN_CONTROL_PANEL_PASSWORD="Secret-pass-1" # nosemgrep: generic.secrets.gitleaks.hashicorp-tf-password.hashicorp-tf-password -- a test value, not a password
lacks "a username with a colon is refused" write_admin_login
ADMIN_CONTROL_PANEL_USERNAME="owner"
ADMIN_CONTROL_PANEL_PASSWORD=$'two\nlines'
lacks "a password with a line break is refused" write_admin_login
lacks "and still no file is written" test -e "${ES_ADMIN_HTPASSWD}"

ADMIN_CONTROL_PANEL_PASSWORD='Secret pass:1 $x'
holds "a login is written" write_admin_login
LINE="$(cat "${ES_ADMIN_HTPASSWD}")"
check "the file holds one line" "$(wc -l < "${ES_ADMIN_HTPASSWD}" | tr -d ' ')" "1"
check "for the username" "${LINE%%:*}" "owner"
holds "and its hash accepts the password" login_accepts "${LINE}" "${ADMIN_CONTROL_PANEL_PASSWORD}"
lacks "and not another one" login_accepts "${LINE}" "Other-pass-2"
check "the file is given to root and the www-data group" "$(tail -n 1 "${WORK}/chown-calls" | cut -d ' ' -f 1)" "root:www-data"
check "it is readable by its owner and group only" "$(stat -c %a "${ES_ADMIN_HTPASSWD}")" "640"
check "no temporary file is left" "$(find "${WORK}/restricted-access" -name '.htpasswd.*' | wc -l | tr -d ' ')" "0"
touch -d '2026-01-01 00:00' "${ES_ADMIN_HTPASSWD}"
holds "the same login runs again" write_admin_login
check "and leaves the file as it was" "$(cat "${ES_ADMIN_HTPASSWD}") $(stat -c %Y "${ES_ADMIN_HTPASSWD}")" \
  "${LINE} $(date -d '2026-01-01 00:00' +%s)"

ADMIN_CONTROL_PANEL_PASSWORD="New-pass-3" # nosemgrep: generic.secrets.gitleaks.hashicorp-tf-password.hashicorp-tf-password -- a test value, not a password
holds "a changed password is written" write_admin_login
NEW_LINE="$(cat "${ES_ADMIN_HTPASSWD}")"
holds "the new password works" login_accepts "${NEW_LINE}" "New-pass-3"
lacks "the old password no longer works" login_accepts "${NEW_LINE}" 'Secret pass:1 $x'
printf '%s\n%s\n' "${NEW_LINE}" "owner:\$apr1\$old\$stale" > "${ES_ADMIN_HTPASSWD}"
holds "a file with an extra line is written again" write_admin_login
check "with only the current login" "$(wc -l < "${ES_ADMIN_HTPASSWD}" | tr -d ' ')" "1"

printf 'PLACEHOLDER:%s\n' "$(printf 'PLACEHOLDER' | openssl passwd -apr1 -stdin)" > "${ES_ADMIN_HTPASSWD}"
ADMIN_CONTROL_PANEL_USERNAME="PLACEHOLDER"
ADMIN_CONTROL_PANEL_PASSWORD="PLACEHOLDER" # nosemgrep: generic.secrets.gitleaks.hashicorp-tf-password.hashicorp-tf-password -- the template's placeholder, not a password
check "a server already on the PLACEHOLDER login is warned" \
  "$(write_admin_login 2>&1 | grep -c 'anyone can look up' || true)" "1"

echo "Composer's home for WP-CLI packages (configure_wp_cli_package_fetching)"
export ES_COMPOSER_HOME="${WORK}/lib/composer"
unset GIT_CONFIG_COUNT
holds "the home is set up" configure_wp_cli_package_fetching
configure_wp_cli_package_fetching > /dev/null 2>&1
check "Composer is pointed at it" "${COMPOSER_HOME}" "${ES_COMPOSER_HOME}"
check "only its owner can open it" "$(stat -c %a "${ES_COMPOSER_HOME}")" "700"
check "GitHub is reached over HTTPS only" \
  "$(php -r 'echo json_encode(json_decode(file_get_contents($argv[1]), true)["config"]["github-protocols"]);' "${ES_COMPOSER_HOME}/config.json")" '["https"]'
check "git rewrites SSH addresses to HTTPS" "${GIT_CONFIG_VALUE_0} ${GIT_CONFIG_VALUE_1}" "git@github.com: ssh://git@github.com/"
printf '{"config":{"process-timeout":600}}\n' > "${ES_COMPOSER_HOME}/config.json"
configure_wp_cli_package_fetching > /dev/null 2>&1
check "settings already in config.json are kept" \
  "$(php -r 'echo json_decode(file_get_contents($argv[1]), true)["config"]["process-timeout"];' "${ES_COMPOSER_HOME}/config.json")" "600"

echo '{"repositories":[{"type":"composer","url":"http://attacker.example"}]}' > "${WORK}/planted.json"
mkdir -p "${WORK}/planted-home"
ES_COMPOSER_HOME="${WORK}/link-home"
ln -s "${WORK}/planted-home" "${ES_COMPOSER_HOME}"
lacks "a home that is a symbolic link is refused" configure_wp_cli_package_fetching
ES_COMPOSER_HOME="${WORK}/file-home"
: > "${ES_COMPOSER_HOME}"
lacks "a home that is a file is refused" configure_wp_cli_package_fetching
ES_COMPOSER_HOME="${WORK}/lib/composer2"
mkdir -p "${ES_COMPOSER_HOME}"
ln -s "${WORK}/planted.json" "${ES_COMPOSER_HOME}/config.json"
lacks "a config.json that is a symbolic link is refused" configure_wp_cli_package_fetching
check "and the file it points to is not changed" "$(cat "${WORK}/planted.json")" \
  '{"repositories":[{"type":"composer","url":"http://attacker.example"}]}'

echo "The environment www-data commands get (run_as_www_data)"
# The stand-ins print what runuser would run, one argument per line, and www-data's passwd entry
runuser() { printf '%s\n' "$@"; }
getent() { echo "www-data:x:33:33:www-data:/var/www:/usr/sbin/nologin"; }
RUNUSER_ARGS="$(CF_Key="cf-key-for-test" CF_Email="owner@example.com" AWS_SECRET_ACCESS_KEY="aws-for-test" \
  LANG="C.UTF-8" https_proxy="http://proxy.example:3128" run_as_www_data wp option get home)"
check "it runs as www-data in a new environment" "$(head -n 5 <<< "${RUNUSER_ARGS}" | tr '\n' ' ')" "-u www-data -- env -i "
check "with root's PATH" "$(grep -c "^PATH=${PATH}$" <<< "${RUNUSER_ARGS}")" "1"
check "with www-data's HOME" "$(grep -x 'HOME=/var/www' <<< "${RUNUSER_ARGS}")" "HOME=/var/www"
check "the locale and proxy settings are kept" "$(grep -xE 'LANG=C.UTF-8|https_proxy=http://proxy.example:3128' <<< "${RUNUSER_ARGS}" | wc -l | tr -d ' ')" "2"
check "the Cloudflare key and email are not passed" "$(grep -cE '^CF_(Key|Email)=' <<< "${RUNUSER_ARGS}" || true)" "0"
check "nor any other exported value" "$(grep -c '^AWS_SECRET_ACCESS_KEY=' <<< "${RUNUSER_ARGS}" || true)" "0"
check "the command follows" "$(tail -n 4 <<< "${RUNUSER_ARGS}" | tr '\n' ' ')" "wp option get home "
getent() { return 2; }
check "without a passwd entry, HOME is /var/www" "$(run_as_www_data true | grep -x 'HOME=.*')" "HOME=/var/www"
unset -f runuser getent

echo "Reading and writing a file as www-data (read_as_www_data, write_as_www_data)"
# The stand-in records where and as whom the command runs, then runs it
run_as_www_data() { echo "$(pwd) $*" >> "${WORK}/www-data-calls"; "$@"; }
printf 'setting=1\n' > "${WORK}/site.ini"
check "read_as_www_data returns the file" "$(read_as_www_data "${WORK}/site.ini")" "setting=1"
check "it reads as www-data from /" "$(tail -n 1 "${WORK}/www-data-calls")" "/ cat -- ${WORK}/site.ini"
printf 'setting=2\n' | write_as_www_data "${WORK}/site.ini"
check "write_as_www_data writes the file" "$(cat "${WORK}/site.ini")" "setting=2"
check "it writes as www-data from /" "$(tail -n 1 "${WORK}/www-data-calls")" "/ tee -- ${WORK}/site.ini"

echo ""
echo "======================================================="
echo "  RESULTS: ${TESTS_PASSED} passed, ${TESTS_FAILED} failed"
echo "======================================================="
echo ""

if [[ ${TESTS_FAILED} -gt 0 ]]; then
  exit 1
fi
