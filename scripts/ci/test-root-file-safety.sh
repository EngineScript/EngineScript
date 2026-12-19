#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript CI Test: Root's Reads and Writes of Files Others Control
#----------------------------------------------------------------------------------
# write_admin_login must refuse the template's PLACEHOLDER login, write a login Nginx accepts,
# leave the file alone when it already holds that login, and replace it when the password changes.
# configure_wp_cli_package_fetching must keep Composer's home in a folder only root can open and
# refuse a home or config.json that is a symbolic link. WP-CLI's packages must be in a folder
# everyone can read, installed from / so that no site's wp-cli.yml is loaded; only the WP-CLI
# release and package steps may run WP-CLI as root, and the doctor scan runs as www-data.
# run_as_www_data must give the command a new environment, without root's exported values such as
# the Cloudflare key. read_as_www_data and write_as_www_data must reach the file only through
# run_as_www_data. set_www_data_tree must refuse a folder reached through a link; EngineScript's
# plugins are unpacked and swapped in as www-data; downloaded salts must be exactly WordPress's
# eight lines; run_as_www_data must close root's lock files; the disk benchmark writes a new file
# as the folder's owner; php-fpm-check.php gives up on a reply that is too large or too slow.
# chown, WP-CLI, runuser, getent, and later run_as_www_data are stand-ins, so the test runs without
# root. Needs openssl, php, zip, and unzip.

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
export ES_WP_CLI_PACKAGES_DIR="${WORK}/share/wp-cli/packages"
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

echo "WP-CLI's shared packages folder (configure_wp_cli_package_fetching, install_wp_cli_packages)"
ES_COMPOSER_HOME="${WORK}/lib/composer"
rm -rf "${WORK}/share"
umask 077
configure_wp_cli_package_fetching > /dev/null 2>&1
check "WP-CLI is pointed at it" "${WP_CLI_PACKAGES_DIR}" "${ES_WP_CLI_PACKAGES_DIR}"
check "everyone can open it and the folder above it, whatever the umask" \
  "$(stat -c %a "${ES_WP_CLI_PACKAGES_DIR}") $(stat -c %a "${WORK}/share/wp-cli")" "755 755"
umask 022
# A stand-in for WP-CLI: it logs the folder it runs in and its arguments, and installs a package
# by making its vendor folder, with a file only its owner can read (as a umask of 077 leaves it).
# A package named fail/... fails.
cat > "${WORK}/wp" << 'STUB'
#!/usr/bin/env bash
echo "$(pwd) $*" >> "${WP_LOG}"
[[ "$1 $2" == "package install" ]] || exit 0
package="${3%%:*}"
[[ "${package}" == fail/* ]] && { echo "Composer could not resolve ${package}"; exit 1; }
mkdir -p "${WP_CLI_PACKAGES_DIR}/vendor/${package}"
( umask 077 && echo '<?php' > "${WP_CLI_PACKAGES_DIR}/vendor/${package}/command.php" )
STUB
chmod 755 "${WORK}/wp"
export WP_CLI_BIN="${WORK}/wp" WP_LOG="${WORK}/wp.log"
mkdir -p "${WORK}/site/html"
status=0
(cd "${WORK}/site/html" && install_wp_cli_packages > /dev/null 2>&1) || status=$?
check "both packages are installed, from / and not the current folder, as root" "${status}:$(cat "${WP_LOG}")" \
  "0:/ package install pantheon-systems/wp_launch_check:@stable --allow-root
/ package install wp-cli/doctor-command:@stable --allow-root"
check "and everyone can read their files" \
  "$(stat -c %a "${ES_WP_CLI_PACKAGES_DIR}/vendor/wp-cli/doctor-command/command.php")" "644"
: > "${WP_LOG}"
install_wp_cli_packages > /dev/null 2>&1
check "installed packages are not installed again" "$(cat "${WP_LOG}")" ""
lacks "a package that fails is reported in the status" install_wp_cli_package "fail/package" "@stable"
check "with Composer's output" "$(install_wp_cli_package "fail/package" "@stable" 2>&1 | head -n 1)" \
  "Composer could not resolve fail/package"
rm -rf "${ES_WP_CLI_PACKAGES_DIR}"
ln -s "${WORK}/planted-home" "${ES_WP_CLI_PACKAGES_DIR}"
lacks "a packages folder that is a symbolic link is refused" configure_wp_cli_package_fetching
rm -f "${ES_WP_CLI_PACKAGES_DIR}"
: > "${ES_WP_CLI_PACKAGES_DIR}"
lacks "a packages folder that is a file is refused" configure_wp_cli_package_fetching
rm -f "${ES_WP_CLI_PACKAGES_DIR}"
unset WP_CLI_BIN WP_LOG

echo "Root runs no site code through WP-CLI"
# --allow-root is left only where root manages WP-CLI itself, from /
ALLOW_ROOT="$(grep -rlF --include='*.sh' -e '--allow-root' "${REPO_ROOT}/scripts" | grep -v '/scripts/ci/' | sed "s|${REPO_ROOT}/||" | sort | tr '\n' ' ')"
check "only the WP-CLI release and package steps use --allow-root" "${ALLOW_ROOT}" \
  "scripts/functions/shared/enginescript-common.sh scripts/update/wp-cli-update.sh "
check "the doctor scan runs as www-data, with the shared packages folder" \
  "$(grep -c '^run_as_www_data env WP_CLI_PACKAGES_DIR="${WP_CLI_PACKAGES_DIR}" wp doctor check --all$' "${REPO_ROOT}/scripts/functions/security/wp-cli-doctor.sh")" "1"
check "the WP-CLI install and update run from /" \
  "$(grep -lx 'cd / || exit 1' "${REPO_ROOT}/scripts/install/wp-cli/wp-cli-install.sh" "${REPO_ROOT}/scripts/update/wp-cli-update.sh" | wc -l | tr -d ' ')" "2"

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

echo "Replacing a file as www-data (replace_as_www_data, replace_private_as_www_data, sed_in_place)"
# A file only root may change, and a site file that a site's PHP swapped for a link to it
printf 'root:x:0:0\n' > "${WORK}/root-file"
mkdir -p "${WORK}/site/html"
ln -s "${WORK}/root-file" "${WORK}/site/html/robots.txt"
printf 'new\n' | replace_as_www_data "${WORK}/site/html/robots.txt"
check "the link is replaced by a file with the new content" \
  "$(test -L "${WORK}/site/html/robots.txt" && echo link || cat "${WORK}/site/html/robots.txt")" "new"
check "and the file it pointed to is not changed" "$(cat "${WORK}/root-file")" "root:x:0:0"
check "it runs as www-data from /" "$(tail -n 1 "${WORK}/www-data-calls" | cut -d ' ' -f 1-2)" "/ sh"
ln -s "${WORK}/root-file" "${WORK}/site/html/wp-config.php"
printf 'secret\n' | replace_private_as_www_data "${WORK}/site/html/wp-config.php"
check "the private version makes a file only its owner can read, in place of the link" \
  "$(test -L "${WORK}/site/html/wp-config.php" && echo link || stat -c %a "${WORK}/site/html/wp-config.php"):$(cat "${WORK}/root-file")" \
  "600:root:x:0:0"
printf 'a\n' > "${WORK}/draft"
: > "${WORK}/www-data-calls"
sed_in_place "${WORK}/draft" 's/a/b/'
check "sed_in_place edits a file outside /var/www as root" "$(cat "${WORK}/draft"):$(wc -l < "${WORK}/www-data-calls" | tr -d ' ')" "b:0"
run_as_www_data() { echo "$(pwd) $*" >> "${WORK}/www-data-calls"; }
sed_in_place /var/www/sites/example.com/html/wp-config.php -e 's/a/b/'
check "and a file in /var/www as www-data, from /" "$(tail -n 1 "${WORK}/www-data-calls")" \
  "/ sed -i -e s/a/b/ -- /var/www/sites/example.com/html/wp-config.php"
run_as_www_data() { echo "$(pwd) $*" >> "${WORK}/www-data-calls"; "$@"; }

echo "A new site's files (create_site_folder, create_extra_wp_dirs, create_robots_txt, wp-config.php)"
source "${REPO_ROOT}/scripts/functions/shared/enginescript-shared-vhost.sh"
export ES_SITES_DIR="${WORK}/sites" ES_WP_TEMPLATES="${REPO_ROOT}/config/var/www/wordpress"
mkdir -p "${ES_SITES_DIR}"
: > "${WORK}/chown-calls"
holds "create_site_folder makes the site's folder" create_site_folder example.com
check "with html in it, both 755 and given to www-data" \
  "$(stat -c %a "${ES_SITES_DIR}/example.com" "${ES_SITES_DIR}/example.com/html" | tr '\n' ' ')$(cut -d ' ' -f 1 "${WORK}/chown-calls")" \
  "755 755 www-data:www-data"
lacks "a site folder that already exists is refused" create_site_folder example.com
ln -s "${WORK}/planted-home" "${ES_SITES_DIR}/linked.com"
lacks "so is a link at its name" create_site_folder linked.com
ln -s "${WORK}/nowhere" "${ES_SITES_DIR}/dangling.com"
lacks "even one that leads nowhere" create_site_folder dangling.com
HTML="${ES_SITES_DIR}/example.com/html"

mkdir -p "${WORK}/elsewhere"
ln -s "${WORK}/elsewhere" "${HTML}/wp-content"
: > "${WORK}/www-data-calls"
create_extra_wp_dirs example.com
check "the extra WordPress folders are made as www-data" \
  "$(cut -d ' ' -f 1-3 "${WORK}/www-data-calls"):$(cd "${WORK}/elsewhere" && find . -mindepth 1 -type d | sort | tr '\n' ' ')" \
  "/ mkdir -p:./fonts ./languages ./upgrade-temp-backup ./uploads ./uploads/fonts "
rm -f "${HTML}/wp-content"

ln -s "${WORK}/root-file" "${HTML}/robots.txt"
create_robots_txt example.com "${HTML}"
check "robots.txt is written in place of a link, and names the site" \
  "$(test -L "${HTML}/robots.txt" && echo link || grep -c 'example.com' "${HTML}/robots.txt"):$(grep -c SEDURL "${HTML}/robots.txt"):$(cat "${WORK}/root-file")" \
  "$(grep -c SEDURL "${ES_WP_TEMPLATES}/robots.txt"):0:root:x:0:0"

DRAFT="$(new_wp_config_draft)"
check "the wp-config.php draft is the template, in a folder only root can open" \
  "$(cmp -s "${DRAFT}" "${ES_WP_TEMPLATES}/wp-config.php" && echo same):$(stat -c %a "$(dirname "${DRAFT}")")" "same:700"
sed -i 's/SEDWPDB/example_db/' "${DRAFT}"
ln -s "${WORK}/root-file" "${HTML}/wp-config.php"
holds "install_wp_config puts it in the site" install_wp_config "${DRAFT}" "${HTML}"
check "in place of a link, readable by its owner only, with the edits" \
  "$(test -L "${HTML}/wp-config.php" && echo link || stat -c %a "${HTML}/wp-config.php"):$(grep -c example_db "${HTML}/wp-config.php"):$(cat "${WORK}/root-file")" \
  "600:1:root:x:0:0"
check "and removes the draft's folder" "$(test -e "$(dirname "${DRAFT}")" && echo kept || echo removed)" "removed"
mkdir -p "${WORK}/keep"
lacks "a path that is not a draft is refused" install_wp_config "" "${HTML}"
lacks "nor one that is not wp-config.php" install_wp_config "${WORK}/keep" "${HTML}"
check "and nothing is removed" "$(test -d "${WORK}/keep" && echo kept)" "kept"
unset ES_SITES_DIR ES_WP_TEMPLATES

echo "Create Domain, Import Domain, staging, and Wordfence remediation write site files as www-data"
for script in vhost-install.sh vhost-import.sh; do
  check "${script}: wp-config.php is built as a draft and put in place as www-data" \
    "$(grep -c 'WP_CONFIG_DRAFT="$(new_wp_config_draft)"' "${REPO_ROOT}/scripts/functions/vhost/${script}"):$(grep -c 'install_wp_config "${WP_CONFIG_DRAFT}"' "${REPO_ROOT}/scripts/functions/vhost/${script}"):$(grep -cE '^ *(cp|sed -i|configure_redis|fetch_wp_salts|configure_wpconfig_settings) .*(html|TARGET_WP_PATH\})/wp-config\.php|^ *"\$\{TARGET_WP_PATH\}/wp-config\.php"' "${REPO_ROOT}/scripts/functions/vhost/${script}")" \
    "1:1:0"
  check "${script}: the site's folder is made with create_site_folder" \
    "$(grep -c 'create_site_folder' "${REPO_ROOT}/scripts/functions/vhost/${script}")" "1"
done
STAGING_SCRIPT="${REPO_ROOT}/scripts/functions/vhost/vhost-staging.sh"
check "staging: no root write, sed -i, or chmod on the copy's files" \
  "$(grep -cE '> "\$\{STAGING_ROOT\}|^ *(sed -i|chmod|mkdir -p) .*STAGING_ROOT\}/' "${STAGING_SCRIPT}")" "0"
check "staging: the copy is unpacked in the private staging area, then renamed into place" \
  "$(grep -c 'private_staging_dir "${STAGING_DIR}"' "${STAGING_SCRIPT}"):$(grep -c 'mv -T "${work}" "${STAGING_ROOT}"' "${STAGING_SCRIPT}")" "1:1"
check "Wordfence remediation runs as www-data" \
  "$(grep -cE '^\(cd / && run_as_www_data wordfence remediate ' "${REPO_ROOT}/scripts/functions/security/wordfence-cli-remediate.sh"):$(grep -cE '^wordfence remediate' "${REPO_ROOT}/scripts/functions/security/wordfence-cli-remediate.sh")" "1:0"
UPDATE_SCRIPT="${REPO_ROOT}/scripts/update/enginescript-update.sh"
check "EngineScript update: Tiny File Manager's config.php is written as www-data, with no root copy into the tools" \
  "$(grep -c 'replace_as_www_data "${TOOLS_DIR}/tinyfilemanager/config.php"' "${UPDATE_SCRIPT}"):$(grep -cE '^ *(cp|install|mv)( .*)? "?\$\{TOOLS_DIR\}/' "${UPDATE_SCRIPT}")" "1:0"

echo "Giving a folder to www-data (set_www_data_tree)"
chown() { echo "$(pwd) $*" >> "${WORK}/chown-calls"; }
: > "${WORK}/chown-calls"
mkdir -p "${WORK}/tree/site/html" "${WORK}/tree/target/html"
holds "set_www_data_tree gives a folder to www-data" set_www_data_tree "${WORK}/tree/site/html"
check "chown -R runs on . from inside the folder" "$(cat "${WORK}/chown-calls")" "${WORK}/tree/site/html -R www-data:www-data ."
mv "${WORK}/tree/site" "${WORK}/tree/site.moved"
ln -s "${WORK}/tree/target" "${WORK}/tree/site"
: > "${WORK}/chown-calls"
lacks "a folder whose path leads through a link is refused" set_www_data_tree "${WORK}/tree/site/html"
check "and nothing is given to www-data" "$(cat "${WORK}/chown-calls")" ""
check "the daily permissions job goes through it" \
  "$(grep -c 'set_www_data_tree "/var/www/sites/$i/html"' "${REPO_ROOT}/scripts/functions/cron/permissions.sh")" "1"

echo "Log, Redis, and backup folders: no root chown or chmod that follows a link"
PERMS="${REPO_ROOT}/scripts/functions/shared/enginescript-permissions.sh"
check "the log folders go to root with chown -R before anything else is changed" \
  "$(grep -A2 'for log_dir in /var/log/nginx /var/log/domains' "${PERMS}" | grep -c 'chown -R root:root "${log_dir}"')" "1"
check "with no find -exec chown on their directories" "$(grep -c 'find "${log_dir}" -type d -exec chown' "${PERMS}")" "0"
check "Redis's folders: chown -R, then chmod as redis" \
  "$(grep -cE '^ +chown -R redis:(redis|adm) /var/(lib|log)/redis$' "${PERMS}"):$(grep -c 'runuser -u redis -- find /var/' "${PERMS}"):$(grep -cE '^ +find /var/(lib|log)/redis .*-exec (chown|chmod)' "${PERMS}")" \
  "2:3:0"
check "the daily backup reads wp-config.php as www-data" \
  "$(grep -c 'run_as_www_data timeout 60 cat -- "${site_root}/wp-config.php"' "${REPO_ROOT}/scripts/functions/backup/enginescript-backup.sh"):$(grep -c 'es_compress < "${site_root}' "${REPO_ROOT}/scripts/functions/backup/enginescript-backup.sh")" \
  "1:0"

echo "EngineScript's plugins are unpacked and swapped in as www-data (install_plugin_as_www_data)"
PLUG="${WORK}/plugins"
mkdir -p "${PLUG}/es-test" "${WORK}/zip-source/es-test"
echo old > "${PLUG}/es-test/old.php"
echo new > "${WORK}/zip-source/es-test/new.php"
chmod 600 "${WORK}/zip-source/es-test/new.php"
(cd "${WORK}/zip-source" && zip -qr "${WORK}/es-test.zip" es-test)
: > "${WORK}/www-data-calls"
holds "the new copy is swapped in" install_plugin_as_www_data "${WORK}/es-test.zip" "${PLUG}" es-test
check "with only the new files, at 644, and no unpacking folder left" \
  "$(ls "${PLUG}/es-test") $(stat -c %a "${PLUG}/es-test/new.php") $(find "${PLUG}" -mindepth 1 -maxdepth 1 -name '.*' | wc -l | tr -d ' ')" \
  "new.php 644 0"
check "it runs as www-data, from /" "$(head -n 1 "${WORK}/www-data-calls" | cut -d ' ' -f 1-3)" "/ sh -c"
printf 'not a zip' > "${WORK}/bad.zip"
lacks "a zip that does not unpack is refused" install_plugin_as_www_data "${WORK}/bad.zip" "${PLUG}" es-test
check "and the installed copy stays" "$(ls "${PLUG}/es-test") $(find "${PLUG}" -mindepth 1 -maxdepth 1 -name '.*' | wc -l | tr -d ' ')" "new.php 0"
(cd "${WORK}/zip-source" && mv es-test other && zip -qr "${WORK}/other.zip" other)
lacks "so is a zip without the plugin's folder" install_plugin_as_www_data "${WORK}/other.zip" "${PLUG}" es-test
check "install_enginescript_plugins swaps through it, with no root unpack in the site" \
  "$(sed -n '/^function install_enginescript_plugins/,/^}/p' "${REPO_ROOT}/scripts/functions/shared/enginescript-common.sh" | grep -cE 'install_plugin_as_www_data|replace_directory|set_www_data_tree|unzip -q')" "1"

echo "WordPress salts (valid_wp_salts, fetch_wp_salts)"
SALT_VALUE='A1!#$%&()*+,-./:;<=>?@[]^_`{|}~ zZ'
SALT_VALUE="${SALT_VALUE}${SALT_VALUE}"
SALT_VALUE="${SALT_VALUE:0:64}"
SALTS=""
for name in AUTH_KEY SECURE_AUTH_KEY LOGGED_IN_KEY NONCE_KEY AUTH_SALT SECURE_AUTH_SALT LOGGED_IN_SALT NONCE_SALT; do
  SALTS+="$(printf "define('%s',%*s'%s');" "${name}" "$((18 - ${#name}))" '' "${SALT_VALUE}")"$'\n'
done
SALTS="${SALTS%$'\n'}"
holds "the eight lines api.wordpress.org writes pass" valid_wp_salts "${SALTS}"
lacks "a line holding only a dot (the end of ed's input) and a command after it are refused" valid_wp_salts "${SALTS}"$'\n.\n!touch /tmp/es-salt-test'
lacks "so is an ed command in place of a line" valid_wp_salts "$(sed '3s/.*/!touch \/tmp\/es-salt-test/' <<< "${SALTS}")"
lacks "seven lines" valid_wp_salts "$(head -n 7 <<< "${SALTS}")"
lacks "a name twice" valid_wp_salts "$(sed '2s/SECURE_AUTH_KEY/AUTH_KEY/' <<< "${SALTS}")"
lacks "a quote in a value" valid_wp_salts "$(sed "1s/A1/A'/" <<< "${SALTS}")"
lacks "a value that is not 64 characters long" valid_wp_salts "$(sed '1s/A1/A/' <<< "${SALTS}")"
printf '<?php\n/* put your unique phrase here */\n' > "${WORK}/salt-config.php"
cp "${WORK}/salt-config.php" "${WORK}/salt-config.before"
curl() { printf '%s\n.\n!touch %s/salt-ran\n' "$(head -n 7 <<< "${SALTS}")" "${WORK}"; }
sleep() { :; }
# fetch_wp_salts ends the script when it gives up, so it runs in a subshell here
in_subshell() { ("$@"); }
lacks "fetch_wp_salts gives up on a reply that is not the salts" in_subshell fetch_wp_salts "${WORK}/salt-config.php"
check "and neither runs it nor changes wp-config.php" \
  "$(test -e "${WORK}/salt-ran" && echo ran)$(cmp -s "${WORK}/salt-config.php" "${WORK}/salt-config.before" && echo same)" "same"
curl() { printf '%s\n' "${SALTS}"; }
holds "it applies the real salts" in_subshell fetch_wp_salts "${WORK}/salt-config.php"
check "in place of the placeholder" \
  "$(grep -c "^define('" "${WORK}/salt-config.php"):$(grep -c 'put your unique phrase here' "${WORK}/salt-config.php" || true)" "8:0"
unset -f curl sleep
printf "<?php\n// before\ndefine( 'AUTH_KEY', 'put your unique phrase here' );\ndefine( 'NONCE_SALT', 'put your unique phrase here' );\n// after\n" > "${WORK}/salt-config.php"
holds "apply_wp_salts puts the salts where the first placeholder was" apply_wp_salts "${WORK}/salt-config.php" "${SALTS}"
check "between the lines around the placeholders, with nothing else changed" \
  "$(sed -n '2p;11p' "${WORK}/salt-config.php" | tr '\n' ' ')$(sed -n '3,10p' "${WORK}/salt-config.php" | cmp -s - <(printf '%s\n' "${SALTS}") && echo same)" \
  "// before // after same"
cp "${WORK}/salt-config.php" "${WORK}/salt-config.before"
lacks "a file with no placeholder is refused" apply_wp_salts "${WORK}/salt-config.php" "${SALTS}"
check "and left as it was, with no temporary file" \
  "$(cmp -s "${WORK}/salt-config.php" "${WORK}/salt-config.before" && echo same) $(find "${WORK}" -maxdepth 1 -name 'salt-config.php.*' | wc -l | tr -d ' ')" "same 0"
check "no script runs ed" "$(grep -rlE '\| *ed( |$)|^ *ed -' --include='*.sh' "${REPO_ROOT}/scripts" | grep -v '/scripts/ci/' || true)" ""

echo "Root's lock files do not reach www-data's commands (acquire_lock, run_as_www_data)"
LOCK_STATE="$(
  ES_LOCK_DIR="${WORK}" acquire_lock audit-test
  LOCK_FD="${ES_LOCK_FDS##* }"
  source "${REPO_ROOT}/scripts/functions/shared/enginescript-permissions.sh"
  getent() { echo "www-data:x:33:33::/var/www:/usr/sbin/nologin"; }
  runuser() { if [[ -e "/proc/${BASHPID}/fd/${LOCK_FD}" ]]; then echo open; else echo closed; fi; }
  printf '%s %s ' "$(readlink "/proc/${BASHPID}/fd/${LOCK_FD}")" "$(run_as_www_data true)"
  ES_LOCK_FDS="" run_as_www_data true
)"
check "acquire_lock records its lock file; run_as_www_data closes it, and only it" \
  "${LOCK_STATE}" "${WORK}/enginescript-audit-test.lock closed open"

echo "The disk benchmark writes as the folder's owner, in a new file (tuning_benchmark_disk)"
BENCH="$(
  mkdir -p "${WORK}/mysql"
  ln -s "${WORK}/bench-victim" "${WORK}/mysql/.enginescript-fio-test"
  stat() { echo mysql; }
  runuser() { echo "$1 $2 ${4}" >> "${WORK}/runuser-calls"; shift 3; "$@"; }
  fio() {
    local arg
    for arg in "$@"; do [[ "${arg}" == --filename=* ]] && echo "${arg#--filename=}" > "${WORK}/fio-file"; done
    printf 'x;%.0s' {1..48}; echo 2000
  }
  tuning_set_value() { echo "$1=$2"; }
  tuning_benchmark_disk "${WORK}/mysql" 2> /dev/null | tail -n 1
)"
check "innodb_io_capacity is half the measured rate" "${BENCH}" "MARIADB_IO_CAPACITY=1000"
check "fio wrote a new file, not the fixed name, and it is removed" \
  "$(grep -c "^${WORK}/mysql/.enginescript-fio-test\.......$" "${WORK}/fio-file"):$(find "${WORK}/mysql" -mindepth 1 | wc -l | tr -d ' ')" "1:1"
check "the file is made, written, and removed as mysql" "$(sort -u "${WORK}/runuser-calls" | tr '\n' ',')" \
  "-u mysql fio,-u mysql mktemp,-u mysql rm,"

echo "The PHP-FPM check gives up on a reply that never ends (php-fpm-check.php)"
cat > "${WORK}/fcgi-peer.php" << 'PHP'
<?php
// A peer on the PHP-FPM socket: "flood" sends output records without end, "silent" never answers
[$path, $mode] = [$argv[1], $argv[2]];
$server = stream_socket_server('unix://' . $path, $code, $message);
$client = stream_socket_accept($server, 20);
fread($client, 8192);
if ($mode === 'flood') {
    $record = pack('CCnnCx', 1, 6, 1, 65535, 0) . str_repeat('x', 65535);
    for ($i = 0; $i < 64; $i++) {
        if (@fwrite($client, $record) === false) {
            break;
        }
    }
} else {
    sleep(20);
}
PHP
fcgi_peer() {
  local mode="$1" socket="${WORK}/fcgi-${1}.sock" pid start status=0
  php "${WORK}/fcgi-peer.php" "${socket}" "${mode}" &
  pid=$!
  for _ in {1..50}; do [[ -S "${socket}" ]] && break; command sleep 0.1; done
  start="${SECONDS}"
  ES_PHP_CHECK_DEADLINE=2 timeout 15 php "${REPO_ROOT}/scripts/functions/shared/php-fpm-check.php" "${socket}" /x.php > /dev/null 2>&1 || status=$?
  echo "${status}:$((SECONDS - start < 6 ? 1 : 0))"
  kill "${pid}" 2> /dev/null || true
  wait "${pid}" 2> /dev/null || true
}
check "a reply larger than 1 MB ends the check, with an error" "$(fcgi_peer flood)" "1:1"
check "so does a peer that never answers, at the time limit" "$(fcgi_peer silent)" "1:1"
check "php_fpm_answers also puts a time limit on it" \
  "$(grep -c 'timeout --kill-after=5 60 php /usr/local/bin/enginescript/scripts/functions/shared/php-fpm-check.php' "${REPO_ROOT}/scripts/functions/shared/enginescript-common.sh")" "1"

echo ""
echo "======================================================="
echo "  RESULTS: ${TESTS_PASSED} passed, ${TESTS_FAILED} failed"
echo "======================================================="
echo ""

if [[ ${TESTS_FAILED} -gt 0 ]]; then
  exit 1
fi
