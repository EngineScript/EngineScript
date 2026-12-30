#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript - A High-Performance WordPress Server Built on Ubuntu and Cloudflare
#----------------------------------------------------------------------------------
# Website:      https://EngineScript.com
# GitHub:       https://github.com/Enginescript/EngineScript
# License:      GPL v3.0
#----------------------------------------------------------------------------------
# Shared Functions
# Common functions for every EngineScript script: install steps and state, services, caches,
# sites, and logging. Prompts, permissions, Cloudflare, and the tuning appliers are in their
# own files, loaded below.
#----------------------------------------------------------------------------------


# The parts of the shared functions, each in its own file next to this one. The one-time
# upgrades (enginescript-upgrades.sh) are loaded only by normal-auto-upgrade.sh.
# shellcheck source=scripts/functions/shared/enginescript-cloudflare.sh
source "$(dirname "${BASH_SOURCE[0]}")/enginescript-cloudflare.sh" || return 1
# shellcheck source=scripts/functions/shared/enginescript-origin-pull.sh
source "$(dirname "${BASH_SOURCE[0]}")/enginescript-origin-pull.sh" || return 1
# shellcheck source=scripts/functions/shared/enginescript-prompts.sh
source "$(dirname "${BASH_SOURCE[0]}")/enginescript-prompts.sh" || return 1
# shellcheck source=scripts/functions/shared/enginescript-permissions.sh
source "$(dirname "${BASH_SOURCE[0]}")/enginescript-permissions.sh" || return 1
# shellcheck source=scripts/functions/shared/enginescript-compression.sh
source "$(dirname "${BASH_SOURCE[0]}")/enginescript-compression.sh" || return 1
# shellcheck source=scripts/functions/shared/enginescript-tuning-apply.sh
source "$(dirname "${BASH_SOURCE[0]}")/enginescript-tuning-apply.sh" || return 1


# The errors of the install or update step that is running. print_last_errors adds them to
# /var/log/EngineScript/install-error-log.log and empties this file for the next step.
ES_STEP_ERROR_LOG="/var/log/EngineScript/step-errors.log"

# The optional tools the install's Tools step could not install (report_tools_not_installed);
# the installer shows the list at the end and removes the file
ES_TOOLS_NOT_INSTALLED_FILE="${ES_TOOLS_NOT_INSTALLED_FILE:-/var/log/EngineScript/tools-not-installed.txt}"
ES_TOOLS_NOT_CONFIGURED_FILE="${ES_TOOLS_NOT_CONFIGURED_FILE:-/var/log/EngineScript/tools-not-configured.txt}"


# ----------------------------------------------------------------
# Messages: log prints, warn and die print to stderr, and die stops the script. Scripts with a
# log file of their own (backup, staging) define their own log and die.
function log() {
    echo "$*"
}

function warn() {
    echo "Warning: $*" >&2
}

function die() {
    echo "Error: $*" >&2
    exit 1
}


# ----------------------------------------------------------------
# Run one install or update step. Its errors go to the step error log, print_last_errors then
# adds them to the install error log (and shows them in debug mode), and debug mode pauses after
# a step that succeeded. Returns the command's exit status, so a caller can add "|| die".
# Usage: run_step "<label>" <command> [arguments]
function run_step() {
    local label="$1" status=0
    shift
    mkdir -p "$(dirname "${ES_STEP_ERROR_LOG}")"
    "$@" 2>> "${ES_STEP_ERROR_LOG}" || status=$?
    print_last_errors
    if [[ "${status}" -eq 0 ]]; then
        debug_pause "${label}"
    fi
    return "${status}"
}


# Debug pause function
# With DEBUG_INSTALL=1, waits after a step until the user presses Enter, or types 'exit' to stop.
# It talks to the terminal directly: the install and update scripts send stderr to the error log,
# a cron job sends stdout to its log, and stdin can be a file a loop is reading. With no terminal,
# as in cron, it does not pause.
function debug_pause() {
    if [[ "${DEBUG_INSTALL}" != "1" ]]; then
        return 0
    fi

    local last_step="${1:-Unknown step}"
    local user_input

    if ! { : > /dev/tty; } 2> /dev/null; then
        echo "[DEBUG] Completed step: ${last_step} (no terminal, so not pausing)"
        return 0
    fi

    {
        echo ""
        echo "[DEBUG] Completed step: ${last_step}"
        echo "[DEBUG] Press Enter to continue, or type 'exit' to stop."
        echo "Some displayed text may contain only general information. Logged output does not always indicate an error."
        echo ""
        echo "If you encountered errors above, you can copy the error text for a GitHub bug report."
        echo "For more server details, run: es.debug"
    } > /dev/tty

    while true; do
        printf '%s' "[DEBUG] Continue or exit? (Enter/exit): " > /dev/tty
        # The end of input (Ctrl+D, or the terminal closing) continues, as Enter does
        if ! IFS= read -r user_input < /dev/tty; then
            echo "" 2> /dev/null > /dev/tty
            return 0
        fi
        if [[ -z "${user_input}" ]]; then
            return 0
        elif [[ "${user_input}" =~ ^[Ee][Xx][Ii][Tt]$ ]]; then
            echo "Stopping as requested." > /dev/tty
            # The pause often runs in a script that another script started, where exit alone would
            # end only that script and its caller would carry on. An interrupt to the process group
            # stops every script of the run, as Ctrl+C does.
            kill -INT 0
            exit 1
        else
            echo "Please press Enter to continue or type 'exit' to stop." > /dev/tty
        fi
    done
}


# ----------------------------------------------------------------
# es.debugmode: turn debug mode (DEBUG_INSTALL in the install options file) on or off, and say
# which it is now. Debug mode makes es.install, es.update, and the software updates run from
# es.menu pause after each step and show that step's errors.
# Usage: set_debug_mode [on|off|status] (no argument switches it)
function set_debug_mode() {
    local file="${ENGINESCRIPT_INSTALL_OPTIONS_FILE:-/home/EngineScript/enginescript-install-options.txt}"
    local current new
    if [[ ! -f "${file}" ]]; then
        echo "Error: ${file} was not found." >&2
        return 1
    fi
    current="$(sed -n 's/^DEBUG_INSTALL="\{0,1\}\([0-9]\).*/\1/p' "${file}" | tail -n 1)"
    [[ "${current}" == "1" ]] || current=0
    case "${1:-}" in
        "") new=$((1 - current)) ;;
        on) new=1 ;;
        off) new=0 ;;
        status) new="${current}" ;;
        *)
            echo "Usage: es.debugmode [on|off|status] (no argument switches it)" >&2
            return 1
            ;;
    esac
    if [[ "${new}" != "${current}" ]]; then
        if grep -q '^DEBUG_INSTALL=' "${file}"; then
            sed -i "s/^DEBUG_INSTALL=.*/DEBUG_INSTALL=${new}/" "${file}" || return 1
        else
            printf '\nDEBUG_INSTALL=%s\n' "${new}" >> "${file}" || return 1
        fi
    fi
    if [[ "${new}" == "1" ]]; then
        echo "Debug mode is on: es.install, es.update, and the software updates in es.menu pause after each step and show its errors."
    else
        echo "Debug mode is off: es.install, es.update, and the software updates in es.menu run without pausing."
    fi
}


# ----------------------------------------------------------------
# Print errors from the last script section if any
function print_last_errors() {
    # A log of only blank lines (some tools print an empty line to stderr) counts as no errors
    local has_errors=0
    if [[ -s "${ES_STEP_ERROR_LOG}" ]] && grep -q '[^[:space:]]' "${ES_STEP_ERROR_LOG}"; then
        has_errors=1
    fi
    # Always append errors to persistent log if any
    if [[ "${has_errors}" -eq 1 ]]; then
        cat "${ES_STEP_ERROR_LOG}" >> /var/log/EngineScript/install-error-log.log
    fi
    # Only show errors to user if debug mode is enabled
    if [[ "${DEBUG_INSTALL}" == "1" ]] && [[ "${has_errors}" -eq 1 ]]; then
        echo -e "\n\n===============================================================\n"
        echo -e "${BOLD}[ERRORS DETECTED IN LAST STEP]${NORMAL}"
        cat "${ES_STEP_ERROR_LOG}"
        echo -e "${BOLD}[END OF ERRORS]${NORMAL}\n\n"
        echo -e "If you encounter errors and want to submit a GitHub issue, please run: es.debug"
    fi
    # Always clear the step log for the next step
    if [[ -e "${ES_STEP_ERROR_LOG}" ]]; then
        : > "${ES_STEP_ERROR_LOG}"
    fi
}


# ----------------------------------------------------------------
# The install state: /etc/enginescript/install-state.conf holds one FLAG=0 or FLAG=1 line per
# install step (1 = done). ENGINESCRIPT_INSTALL_STATE_FILE overrides the path (for tests).
#
# The file is data. It is read line by line and never sourced, and only the flags below are
# loaded: before November 2026 the web server user owned its folder, so on a server with a hacked
# site the file may hold anything.
ENGINESCRIPT_INSTALL_STATE_FLAGS=(
    "ALIAS"
    "REPOS"
    "REMOVES"
    "BLOCK"
    "UBUNTU_PRO"
    "DEPENDS"
    "CRON"
    "ACME"
    "GCC"
    "SWAP"
    "KERNEL_TWEAKS"
    "THP"
    "SFL"
    "NTP"
    "DO_CONSOLE"
    "UFW"
    "MARIADB"
    "PHP"
    "REDIS"
    "NGINX"
    "PHPMYADMIN"
    "ADMIN_CONTROL_PANEL"
    "WP_CLI"
    "TOOLS"
)

# Set every install flag (REPOS, NGINX, ...) to 0 or 1 from install-state.conf. A flag the file
# does not have is 0, and so is every flag when there is no file (then it returns 1). Lines that
# are not exactly FLAG=0 or FLAG=1, and flags not in ENGINESCRIPT_INSTALL_STATE_FLAGS, are
# ignored; when a flag has several lines, the last one counts.
function load_install_state() {
    local state_file="${ENGINESCRIPT_INSTALL_STATE_FILE:-/etc/enginescript/install-state.conf}"
    local state_flag state_line

    for state_flag in "${ENGINESCRIPT_INSTALL_STATE_FLAGS[@]}"; do
        printf -v "${state_flag}" '%s' "0"
    done
    if [[ ! -f "${state_file}" ]]; then
        return 1
    fi
    while IFS= read -r state_line || [[ -n "${state_line}" ]]; do
        if [[ ! "${state_line}" =~ ^([A-Z0-9_]+)=([01])$ ]]; then
            continue
        fi
        state_flag="${BASH_REMATCH[1]}"
        if [[ " ${ENGINESCRIPT_INSTALL_STATE_FLAGS[*]} " == *" ${state_flag} "* ]]; then
            printf -v "${state_flag}" '%s' "${BASH_REMATCH[2]}"
        fi
    done < "${state_file}"
}

# True once es.install has finished at least one step (ALIAS is setup.sh's own flag). Call
# load_install_state first.
function install_has_started() {
    local state_flag
    for state_flag in "${ENGINESCRIPT_INSTALL_STATE_FLAGS[@]}"; do
        if [[ "${state_flag}" != "ALIAS" && "${!state_flag:-0}" == "1" ]]; then
            return 0
        fi
    done
    return 1
}

# Set one flag in install-state.conf. The new file is written beside the old one and moved into
# place, so a link at that path is replaced, never written through. Lines that are not FLAG=0
# or FLAG=1 are dropped.
# Usage: set_install_state <FLAG> [0|1]
function set_install_state() {
    local flag_name="$1"
    local flag_value="${2:-1}"
    local state_file="${ENGINESCRIPT_INSTALL_STATE_FILE:-/etc/enginescript/install-state.conf}"
    local state_dir
    local tmp_file
    local current_file="/dev/null"

    if [[ ! "${flag_name}" =~ ^[A-Z0-9_]+$ ]]; then
        echo "Error: Invalid install-state flag name: ${flag_name}" >&2
        return 1
    fi

    if [[ "${flag_value}" != "0" && "${flag_value}" != "1" ]]; then
        echo "Error: Invalid install-state value for ${flag_name}: ${flag_value}" >&2
        return 1
    fi

    state_dir="$(dirname "${state_file}")"
    mkdir -p "${state_dir}" || return 1
    if [[ -f "${state_file}" && ! -L "${state_file}" ]]; then
        current_file="${state_file}"
    fi

    tmp_file="$(mktemp "${state_dir}/.install-state.XXXXXX")" || return 1
    awk -v key="${flag_name}" -v assignment="${flag_name}=${flag_value}" '
        BEGIN { replaced = 0 }
        !/^[A-Z0-9_]+=[01]$/ { next }
        $0 ~ "^" key "=" {
            if (replaced == 0) {
                print assignment
                replaced = 1
            }
            next
        }
        { print }
        END {
            if (replaced == 0) {
                print assignment
            }
        }
    ' "${current_file}" > "${tmp_file}" || {
        rm -f "${tmp_file}"
        return 1
    }
    replace_install_state_file "${tmp_file}" "${state_file}"
}


# ----------------------------------------------------------------
# Ensure install-state.conf holds every install flag with a 0 or 1 value, and load the flags
# (load_install_state). Root takes over /etc/enginescript first (set_enginescript_etc_permissions).
# Flags of steps that no longer exist (OPENSSL, PCRE, ZLIB: the Nginx build fetches those sources)
# stay in older files, unused; anything that is not a FLAG=0 or FLAG=1 line is removed. The file is
# only rewritten when it changes.
function initialize_install_state_file() {
    local state_file="${ENGINESCRIPT_INSTALL_STATE_FILE:-/etc/enginescript/install-state.conf}"
    local state_dir
    local tmp_file
    local state_flag

    state_dir="$(dirname "${state_file}")"
    mkdir -p "${state_dir}" || return 1
    if [[ "${state_dir}" == "${ES_ETC_DIR:-/etc/enginescript}" ]]; then
        set_enginescript_etc_permissions || return 1
    fi
    load_install_state || true

    tmp_file="$(mktemp "${state_dir}/.install-state.XXXXXX")" || return 1
    {
        for state_flag in "${ENGINESCRIPT_INSTALL_STATE_FLAGS[@]}"; do
            echo "${state_flag}=${!state_flag}"
        done
        if [[ -f "${state_file}" && ! -L "${state_file}" ]]; then
            awk -F= -v known=" ${ENGINESCRIPT_INSTALL_STATE_FLAGS[*]} " \
                '/^[A-Z0-9_]+=[01]$/ && index(known, " " $1 " ") == 0' "${state_file}"
        fi
    } > "${tmp_file}" || {
        rm -f "${tmp_file}"
        return 1
    }

    if [[ -f "${state_file}" && ! -L "${state_file}" ]] && cmp -s "${tmp_file}" "${state_file}"; then
        rm -f "${tmp_file}"
        return 0
    fi
    replace_install_state_file "${tmp_file}" "${state_file}"
}

# Move a new install state file into place (mode 644), replacing the file or link at that path.
# The new file is removed when the move fails.
# Usage: replace_install_state_file <new file> <state file>
function replace_install_state_file() {
    local new_file="$1" state_file="$2"
    if ! chmod 644 "${new_file}" || ! mv -fT "${new_file}" "${state_file}"; then
        rm -f "${new_file}"
        return 1
    fi
}


# ----------------------------------------------------------------
# Delete one site's pages from the Nginx FastCGI cache; every other site keeps its pages.
# Each cache file holds its key ("KEY: httpsGETexample.com/...", fastcgi_cache_key in
# globals/php-fpm.conf). Used when a site is removed or set up, so a domain that is set up again
# does not serve the cached pages of the site it had before. Pages cached for www.<domain>, the
# address of an imported site that kept www, go too.
#
# The search and the delete run as www-data, which owns the cache (Nginx writes it). A site's
# PHP runs as www-data too, and could swap a cache folder for a link between the two: the delete
# then reaches only what www-data could delete anyway, not a root file.
# Usage: clear_site_nginx_cache <domain>
function clear_site_nginx_cache() {
    local domain="$1"
    local cache_dir="${ES_NGINX_CACHE_DIR:-/var/cache/nginx}"

    if [[ -z "${domain}" || ! -d "${cache_dir}" ]]; then
        return 0
    fi
    (cd / && run_as_www_data grep -rlaZ -E -e "^KEY: [a-z]+[A-Z]+(www\\.)?${domain//./\\.}/" -- "${cache_dir}" 2> /dev/null \
        | run_as_www_data xargs -0 -r rm -f --)
}


# ----------------------------------------------------------------
# Reload Nginx (after nginx -t) and PHP-FPM, after a site's vhost was added or removed. Redis
# keeps running and every other site keeps its caches: Redis Object Cache shows an error page on
# every site while Redis is unreachable. Returns 1 when Nginx was not reloaded.
# Usage: reload_web_services
function reload_web_services() {
    echo "Reloading Nginx and PHP-FPM..."
    if ! nginx -t > /dev/null 2>&1; then
        echo "Error: nginx -t failed; Nginx was not reloaded. Check with: nginx -t" >&2
        return 1
    fi
    if ! systemctl reload nginx; then
        echo "Error: Nginx could not be reloaded. Check with: systemctl status nginx" >&2
        return 1
    fi
    if systemctl is-active --quiet "php${PHP_VER}-fpm"; then
        systemctl reload "php${PHP_VER}-fpm"
    fi
}


# ----------------------------------------------------------------
# Clear Nginx cache directory
function clear_nginx_cache() {
    echo "Clearing Nginx FastCGI cache"
    
    if [ -d "/var/cache/nginx" ]; then
        # Delete cache files while preserving directory structure
        find /var/cache/nginx -type f -delete 2>/dev/null || {
            echo "Error: Failed to clear Nginx cache."
            return 1
        }
        
        # Signal Nginx to reload cache state
        if command -v nginx >/dev/null 2>&1; then
            nginx -s reload 2>/dev/null || true
        fi
        
        echo "Nginx cache cleared successfully."
    else
        echo "Warning: Nginx cache directory not found at /var/cache/nginx."
        return 1
    fi
}


# ----------------------------------------------------------------
# Clear PHP OPcache. It is kept in PHP-FPM's memory, so a reload clears it; requests in progress
# finish first. php.ini leaves the file cache in /var/cache/opcache off; the folder is emptied
# in case it was turned on.
function clear_opcache() {
    echo "Clearing PHP OPcache"
    rm -rf /var/cache/opcache/* || {
        echo "Error: Failed to clear the OPcache file cache." >&2
    }
    if systemctl is-active --quiet "php${PHP_VER}-fpm"; then
        systemctl reload "php${PHP_VER}-fpm" || {
            echo "Error: Failed to reload PHP-FPM, so OPcache was not cleared."
        }
    fi
}


# ----------------------------------------------------------------
# Clear Redis object cache (through the socket: Redis listens on no TCP port)
function clear_redis_cache() {
    echo "Clearing Redis object cache"
    redis-cli -s /run/redis/redis-server.sock FLUSHALL ASYNC || {
        echo "Error: Failed to clear Redis cache."
    }
}


# ----------------------------------------------------------------
# Apply redis.conf's port to the running Redis without a restart (Redis 7 and later change it
# live). A restart would empty every site's object cache, and Redis Object Cache shows an error
# page while Redis is down. The control panel's installer runs it once the panel that reaches
# Redis through the socket is in place, so port 0 (TCP off) never leaves the old panel without
# Redis.
function apply_redis_port_setting() {
    local redis_conf="${ES_REDIS_CONF:-/etc/redis/redis.conf}" sock=/run/redis/redis-server.sock port live

    [[ -f "${redis_conf}" ]] || return 0
    port="$(awk '$1 == "port" {print $2; exit}' "${redis_conf}")"
    [[ "${port}" =~ ^[0-9]+$ ]] || return 0
    # Empty when Redis is not running: it then reads the file when it starts
    live="$(redis-cli -s "${sock}" CONFIG GET port 2> /dev/null | sed -n 2p)" || live=""
    [[ -n "${live}" && "${live}" != "${port}" ]] || return 0
    if [[ "$(redis-cli -s "${sock}" CONFIG SET port "${port}" 2> /dev/null)" == "OK" ]]; then
        echo "Redis: now on port ${port} (0 means no TCP, the socket only), without a restart."
    else
        echo "Warning: Redis did not take port ${port} without a restart; it applies when Redis next starts." >&2
    fi
}


# ----------------------------------------------------------------
# Flush WordPress cache (single site)
function flush_wordpress_cache() {
    echo "Flushing WordPress cache"
    run_as_www_data wp cache flush || {
        echo "Error: Failed to flush WordPress cache."
    }
}


# ----------------------------------------------------------------
# Flush WordPress rewrite rules (single site). Not --hard: that only writes .htaccess, which Nginx
# does not read, and warns that it cannot.
function flush_wordpress_rewrites() {
    echo "Flushing WordPress rewrite rules"
    run_as_www_data wp rewrite flush || {
        echo "Error: Failed to flush WordPress rewrite rules."
    }
}


# ----------------------------------------------------------------
# Delete WordPress transients (single site)
function clear_wordpress_transients() {
    echo "Deleting WordPress Transients"
    run_as_www_data wp transient delete --all || {
        echo "Error: Failed to delete WordPress transients."
    }
}


# ----------------------------------------------------------------
# Purge Nginx cache for a single site using Nginx Helper plugin
function purge_nginx_helper_cache() {
    echo "Purging Nginx Cache via Nginx Helper Plugin"
    run_as_www_data wp nginx-helper purge-all || {
        echo "Error: Failed to purge Nginx cache via plugin."
    }
}


# ----------------------------------------------------------------
# Clear EngineScript API cache directory (/var/cache/enginescript/api)
function clear_api_cache() {
    echo "Clearing EngineScript API cache"
    local cache_dir="/var/cache/enginescript/api"

    if [ -d "${cache_dir}" ]; then
        find "${cache_dir}" -type f -name '*.json' -delete 2>/dev/null || {
            echo "Error: Failed to clear API cache at ${cache_dir}."
            return 1
        }
        echo "API cache cleared successfully"
    else
        echo "Warning: API cache directory not found at ${cache_dir}"
        return 1
    fi
}


# ----------------------------------------------------------------
# Clear all WordPress caches for a single site (cache + rewrites)
function clear_wordpress_caches() {
    clear_wordpress_transients
    flush_wordpress_cache
    flush_wordpress_rewrites
    purge_nginx_helper_cache
}


# ----------------------------------------------------------------
# Clear WordPress caches for all sites (cache + rewrites)
function clear_all_wordpress_caches() {
    for_each_site clear_wordpress_caches
}


# ----------------------------------------------------------------
# Clear all system caches (Nginx, OPcache, Redis)
function clear_all_system_caches() {
    clear_api_cache
    clear_nginx_cache
    clear_opcache
    clear_redis_cache
}


# ----------------------------------------------------------------
# List the PHP-FPM versions installed on this server (for example "8.4"), newest first
# Any installed version is listed, including versions EngineScript no longer supports, so a
# server on such a version can still be detected and switched with php-update.sh.
function get_installed_php_versions() {
    local line
    local pattern='^php([0-9]+\.[0-9]+)-fpm install ok installed$'
    local versions=()

    if ! command -v dpkg-query > /dev/null 2>&1; then
        return 0
    fi
    while IFS= read -r line; do
        if [[ "${line}" =~ ${pattern} ]]; then
            versions+=("${BASH_REMATCH[1]}")
        fi
    done < <(dpkg-query -W -f='${Package} ${Status}\n' 'php*-fpm' 2> /dev/null || true)

    if [[ ${#versions[@]} -gt 0 ]]; then
        printf '%s\n' "${versions[@]}" | sort -rV
    fi
}


# ----------------------------------------------------------------
# Print the PHP-FPM version this server runs, or nothing when PHP-FPM is not installed
# With more than one installed (during a PHP version switch), a running version is preferred,
# then the newest.
function get_installed_php_version() {
    local versions=()
    local ver

    mapfile -t versions < <(get_installed_php_versions)
    if [[ ${#versions[@]} -eq 0 ]]; then
        return 0
    fi
    for ver in "${versions[@]}"; do
        if systemctl is-active --quiet "php${ver}-fpm" 2> /dev/null; then
            echo "${ver}"
            return 0
        fi
    done
    echo "${versions[0]}"
}


# ----------------------------------------------------------------
# Resolve the PHP version EngineScript works with
#
# PHP_CONFIGURED_VER is the version the install options select: PHP_VERSION_OVERRIDE when it
# names a supported version, otherwise the default PHP_VER. New installs use it, and
# php-update.sh uses it as the target when no version is given.
#
# PHP_VER is the version installed on this server, when PHP-FPM is installed. Scripts that
# configure an existing server (for example the Nginx update, which writes the PHP-FPM socket
# path) must use the version that is actually installed: the default changing in a later
# EngineScript release must not point Nginx at a PHP-FPM socket that does not exist. Changing
# versions is an explicit step: php-update.sh, or es.menu > Update Software > Switch PHP Version.
function resolve_php_version() {
    local ver installed

    PHP_CONFIGURED_VER="${PHP_VER:-}"
    if [[ -n "${PHP_VERSION_OVERRIDE:-}" ]]; then
        for ver in "${SUPPORTED_PHP_VERSIONS[@]}"; do
            if [[ "${PHP_VERSION_OVERRIDE}" == "${ver}" ]]; then
                PHP_CONFIGURED_VER="${PHP_VERSION_OVERRIDE}"
                break
            fi
        done
    fi

    installed="$(get_installed_php_version)"
    PHP_VER="${installed:-${PHP_CONFIGURED_VER}}"
}

# Resolve the PHP version (installed version, override, or default)
resolve_php_version


# ----------------------------------------------------------------
# Function to restart a service
function restart_service() {
    local service_name="$1"
    echo "Restarting ${service_name}"
    service "${service_name}" restart || {
        echo "Error: Failed to restart ${service_name}."
    }
}


# ----------------------------------------------------------------
# Function to restart PHP-FPM service
function restart_php_fpm() {
    if systemctl is-active --quiet "php${PHP_VER}-fpm"; then
        restart_service "php${PHP_VER}-fpm"
        return
    fi
    echo "Error: No active PHP-FPM service found."
}


# ----------------------------------------------------------------
# Print the PHP-FPM socket that /etc/nginx/globals/php-fpm.conf passes PHP requests to
function get_nginx_php_socket() {
    sed -n 's|^[[:space:]]*fastcgi_pass[[:space:]]*unix:\([^;[:space:]]*\);.*|\1|p' /etc/nginx/globals/php-fpm.conf 2> /dev/null | head -1
}


# ----------------------------------------------------------------
# Check that PHP-FPM runs PHP, by sending one FastCGI request straight to its socket
# (php-fpm-check.php). Works without any site, and is not affected by the FastCGI cache.
# Usage: php_fpm_answers "8.5"
function php_fpm_answers() {
    local ver="$1"
    local socket="/run/php/php${ver}-fpm.sock"
    local check_dir="/run/enginescript-php-check"
    local output

    if [[ ! -S "${socket}" ]]; then
        return 1
    fi
    mkdir -p "${check_dir}"
    chmod 755 "${check_dir}"
    printf '<?php echo "enginescript-php-ok ", PHP_VERSION;\n' > "${check_dir}/check.php"
    chmod 644 "${check_dir}/check.php"
    # The check script gives up after 25 seconds itself; timeout covers a PHP that stalls
    output="$(timeout --kill-after=5 60 php /usr/local/bin/enginescript/scripts/functions/shared/php-fpm-check.php "${socket}" "${check_dir}/check.php" 2> /dev/null)"
    rm -rf "${check_dir}"
    [[ "${output}" == "enginescript-php-ok ${ver}."* ]]
}


# ----------------------------------------------------------------
# Print the sites on this server that do not work through Nginx and PHP, one per line
#
# A site fails on a gateway error (502 or 504: Nginx could not reach PHP-FPM), on 500 (a fatal
# PHP error, such as a plugin that does not run on a new PHP version, or an Nginx error), or with
# no response. 503 is not counted: WordPress answers 503 in maintenance mode. The query string
# bypasses the FastCGI cache, so a cached page cannot hide a PHP-FPM that does not answer. Prints
# nothing when every site answers or there are no sites. Callers compare the result with a list
# taken before a change, so a site that was already failing does not count against the change.
function get_sites_without_php() {
    local SITES=() site code
    es_sites

    for site in "${SITES[@]}"; do
        code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 20 \
            --resolve "${site}:443:127.0.0.1" "https://${site}/?enginescript-check=${RANDOM}")"
        if [[ "${code}" == "000" || "${code}" == "500" || "${code}" == "502" || "${code}" == "504" ]]; then
            echo "${site}"
        fi
    done
}


# ----------------------------------------------------------------
# Print the WordPress sites on this server that cannot reach their database, one per line
#
# Runs a query with each site's own credentials from wp-config.php (WP-CLI, as www-data, so the
# site's wp-config.php never runs as root), so it checks the account WordPress uses. Sites without wp-config.php (no WordPress) are skipped. Prints nothing
# when every site reaches its database or there are no sites. Callers compare the result with a
# list taken before a change, as with get_sites_without_php.
function get_sites_without_database() {
    local SITES=() site site_root
    es_sites

    for site in "${SITES[@]}"; do
        site_root="/var/www/sites/${site}/html"
        if [[ ! -f "${site_root}/wp-config.php" ]]; then
            continue
        fi
        if ! (cd "${site_root}" && run_as_www_data timeout 60 wp db query "SELECT 1" --skip-plugins --skip-themes) > /dev/null 2>&1; then
            echo "${site}"
        fi
    done
}


# ----------------------------------------------------------------
# Print the sites in the second list that are not in the first (newline-separated lists)
# Usage: newly_failing_sites "${FAILING_BEFORE}" "${FAILING_AFTER}"
function newly_failing_sites() {
    local before="$1"
    local after="$2"
    local site

    while IFS= read -r site; do
        if [[ -n "${site}" ]] && ! grep -qxF -- "${site}" <<< "${before}"; then
            echo "${site}"
        fi
    done <<< "${after}"
}


# ----------------------------------------------------------------
# Print a random string of letters and digits, for passwords, database names and users, and
# table prefixes. Made when asked, from openssl's random bytes; base64 output also has + / =,
# which are dropped, so it reads more bytes until the string is long enough.
# Usage: es_random <length>
function es_random() {
    local length="$1" out=""
    if [[ ! "${length}" =~ ^[1-9][0-9]*$ ]]; then
        echo "Error: es_random needs a length, not '${length}'." >&2
        return 1
    fi
    while (( ${#out} < length )); do
        out+="$(openssl rand -base64 $(( length * 2 )) | tr -dc 'a-zA-Z0-9')"
    done
    printf '%s\n' "${out:0:length}"
}


# ----------------------------------------------------------------
# Hold a named lock until the script exits, so two runs cannot change the same things at once:
#   update: es.update and the Nginx, PHP, and MariaDB updates
#   sites:  Create, Import, and Remove Domain, and staging copies (site list, Redis numbers)
# The lock file is in /run, which only root can write to. Scripts this one starts inherit the
# lock, so an update that runs another update does not wait for itself. ES_LOCK_DIR overrides
# the folder (for tests). Returns 1, with a message, when another run holds the lock.
# Usage: acquire_lock <name> [seconds to wait, default 0]
function acquire_lock() {
    local name="$1" wait="${2:-0}" held_var lock_fd
    local lock_file="${ES_LOCK_DIR:-/run}/enginescript-${name}.lock"
    held_var="ES_LOCK_HELD_${name//[^A-Za-z0-9]/_}"

    if [[ "${!held_var:-}" == "1" ]]; then
        return 0
    fi
    exec {lock_fd}> "${lock_file}" || { echo "Error: Failed to open ${lock_file}" >&2; return 1; }
    if ! flock -w "${wait}" "${lock_fd}"; then
        exec {lock_fd}>&-
        echo "Error: Another EngineScript task is running (it holds ${lock_file}). Try again when it has finished." >&2
        return 1
    fi
    export "${held_var}=1"
    # Child processes inherit the open lock file, and a process that keeps it open keeps the
    # lock: run_as_www_data closes these before it starts a command as www-data, so a site's
    # PHP cannot hold the lock. Exported, because scripts this one runs inherit the files too.
    export ES_LOCK_FDS="${ES_LOCK_FDS:+${ES_LOCK_FDS} }${lock_fd}"
}


# ----------------------------------------------------------------
# The server's site list, /home/EngineScript/sites-list/sites.sh (ES_SITES_LIST overrides the path
# for tests). It sets SITES, with each domain in quotes on its own line.

# Load the site list into SITES; SITES is empty when there is no list yet. Declare
# "local SITES=()" first to keep SITES out of the caller's own variables.
function es_sites() {
    local sites_file="${ES_SITES_LIST:-/home/EngineScript/sites-list/sites.sh}"
    SITES=()
    if [[ -f "${sites_file}" ]]; then
        # shellcheck source=/dev/null
        source "${sites_file}"
    fi
}

# Return 0 when the domain is on the site list
function es_site_exists() {
    local SITES=() site
    es_sites
    for site in "${SITES[@]}"; do
        if [[ "${site}" == "$1" ]]; then
            return 0
        fi
    done
    return 1
}

# Add a domain to the site list, once. The list is created from its template when missing.
# Callers that change the list hold the "sites" lock (acquire_lock).
function es_site_add() {
    local domain="$1"
    local sites_file="${ES_SITES_LIST:-/home/EngineScript/sites-list/sites.sh}"

    if [[ ! "${domain}" =~ ^[a-z0-9.-]+$ ]]; then
        echo "Error: Invalid domain '${domain}' for the site list." >&2
        return 1
    fi
    if es_site_exists "${domain}"; then
        return 0
    fi
    if [[ ! -f "${sites_file}" ]]; then
        if ! { mkdir -p "$(dirname "${sites_file}")" \
            && cp /usr/local/bin/enginescript/scripts/functions/cron/sites.sh "${sites_file}"; }; then
            echo "Error: Failed to create the site list at ${sites_file}" >&2
            return 1
        fi
    fi
    if ! grep -q '^SITES=(' "${sites_file}"; then
        echo "Error: ${sites_file} has no SITES=( line, so ${domain} was not added." >&2
        return 1
    fi
    sed -i "/^SITES=(/a \"${domain}\"" "${sites_file}" \
        || { echo "Error: Failed to add ${domain} to ${sites_file}" >&2; return 1; }
}

# Remove a domain from the site list. Only the line that holds exactly the quoted domain goes.
# Callers that change the list hold the "sites" lock (acquire_lock).
function es_site_remove() {
    local domain="$1"
    local sites_file="${ES_SITES_LIST:-/home/EngineScript/sites-list/sites.sh}"

    if [[ ! "${domain}" =~ ^[a-z0-9.-]+$ ]]; then
        echo "Error: Invalid domain '${domain}' for the site list." >&2
        return 1
    fi
    if [[ ! -f "${sites_file}" ]]; then
        return 0
    fi
    sed -i "/^[[:space:]]*\"${domain//./\\.}\"[[:space:]]*$/d" "${sites_file}" \
        || { echo "Error: Failed to remove ${domain} from ${sites_file}" >&2; return 1; }
}


# ----------------------------------------------------------------
# Ask which of the server's sites to use, from the site list (es_sites). Choices given as
# arguments, such as "All sites", come after the sites.
# Sets SELECTED_SITE. Returns 1 when there are no sites, on Cancel, or at the end of input.
# Usage: select_site [other choice]...
function select_site() {
    local SITES=() site
    SELECTED_SITE=""
    es_sites
    if [[ "${#SITES[@]}" -eq 0 ]]; then
        echo "There are no sites on this server yet."
        return 1
    fi
    local PS3="Choose a site: "
    select site in "${SITES[@]}" "$@" "Cancel"; do
        if [[ "${site}" == "Cancel" ]]; then
            return 1
        fi
        if [[ -n "${site}" ]]; then
            # shellcheck disable=SC2034 # read by the caller
            SELECTED_SITE="${site}"
            return 0
        fi
        echo "Invalid option."
    done
    return 1
}


# ----------------------------------------------------------------
# Run a command or function in every site's WordPress folder. It runs as root: run WP-CLI
# through run_as_www_data. Prints each site's name before its output, and the sites where the
# command failed. Returns 1 when it failed for any site.
# Usage: for_each_site <command> [arguments]
function for_each_site() {
    local SITES=() site failed=()
    es_sites
    if [[ "${#SITES[@]}" -eq 0 ]]; then
        echo "There are no sites on this server yet."
        return 0
    fi
    for site in "${SITES[@]}"; do
        echo ""
        echo "${BOLD}${site}${NORMAL}"
        if ! (cd "/var/www/sites/${site}/html" && "$@"); then
            failed+=("${site}")
        fi
    done
    echo ""
    if [[ "${#failed[@]}" -gt 0 ]]; then
        echo "Failed for: ${failed[*]}"
        return 1
    fi
    echo "Done for all ${#SITES[@]} site(s)."
}


# ----------------------------------------------------------------
# Post-quantum key exchange (es.debug)
#
# Print how many requests in Nginx access logs (the "main" format, which ends with
# "$http_cf_ray $ssl_protocol $ssl_cipher $ssl_curve") reached this server over each key exchange,
# counting only requests that carry Cloudflare's CF-Ray header: "<count> <key exchange>", most
# used first. Lines from before $ssl_curve was logged are left out.
# Usage: key_exchange_counts <access log>...
function key_exchange_counts() {
    local file
    for file in "$@"; do
        [[ -r "${file}" ]] && tail -n 2000 "${file}"
    done | awk '
        NF >= 4 && $(NF - 2) ~ /^TLSv1\.[23]$/ && $(NF - 3) != "" && $(NF - 3) != "-" && $(NF - 3) !~ /"$/ && $NF != "" {
            count[$NF]++
        }
        END { for (k in count) print count[k], k }
    ' | LC_ALL=C sort -k1,1nr -k2,2
}

# Print the path of the OpenSSL command-line client that the running Nginx was built with
# (/usr/src/openssl-<version>/.openssl/bin/openssl, the version from "nginx -V"). After an
# EngineScript update, OPENSSL_VER can name a newer release that is not built until the next
# Nginx update, so OPENSSL_VER's client is only the fallback. ES_OPENSSL_CLIENT overrides the
# result; ES_OPENSSL_SRC (default /usr/src) is for tests.
# Usage: nginx_openssl_client
function nginx_openssl_client() {
    local src="${ES_OPENSSL_SRC:-/usr/src}" built
    if [[ -n "${ES_OPENSSL_CLIENT:-}" ]]; then
        echo "${ES_OPENSSL_CLIENT}"
        return 0
    fi
    built="$(nginx -V 2>&1 | sed -n 's/.*built with OpenSSL \([0-9][0-9.]*\).*/\1/p' | head -n 1)"
    if [[ -n "${built}" && -x "${src}/openssl-${built}/.openssl/bin/openssl" ]]; then
        echo "${src}/openssl-${built}/.openssl/bin/openssl"
    else
        echo "${src}/openssl-${OPENSSL_VER:-}/.openssl/bin/openssl"
    fi
}

# Print the key exchange this server negotiates with a client that offers <groups> over TLS 1.3
# (an OpenSSL -groups list; the first group gets the key share), or "failed". Uses the OpenSSL
# client the running Nginx was built with (nginx_openssl_client), since Ubuntu's own is too old
# on 24.04. ES_OPENSSL_CLIENT overrides the client for tests.
# Usage: nginx_key_exchange_probe <server name> <groups>
function nginx_key_exchange_probe() {
    local name="$1" groups="$2" client output
    client="$(nginx_openssl_client)"
    [[ -x "${client}" ]] || { echo "failed"; return 1; }
    output="$(echo | timeout 10 "${client}" s_client -connect 127.0.0.1:443 -servername "${name}" -tls1_3 -groups "${groups}" 2>&1)"
    if [[ "${output}" =~ Negotiated\ TLS1\.3\ group:\ ([A-Za-z0-9_-]+) ]]; then
        echo "${BASH_REMATCH[1]}"
    # A classical key exchange: "Peer Temp Key: X25519, 253 bits" or "ECDH, prime256v1, 256 bits"
    elif [[ "${output}" =~ Peer\ Temp\ Key:\ ECDH,\ ([A-Za-z0-9_-]+) ]]; then
        echo "${BASH_REMATCH[1]}"
    elif [[ "${output}" =~ Peer\ Temp\ Key:\ ([A-Za-z0-9_-]+) ]]; then
        echo "${BASH_REMATCH[1]}"
    else
        echo "failed"
        return 1
    fi
}


# ----------------------------------------------------------------
# Install the WP-CLI release WP_CLI_VER (enginescript-variables.txt), for the install and the daily
# update. The phar and its signature come from the release on GitHub. The signature must be good
# for the WP-CLI release team's key, which EngineScript keeps
# (scripts/install/wp-cli/wp-cli-release-key.asc), and the phar must report that version. Only
# then does it replace the installed WP-CLI, so a failed download or check leaves it as it was.
# ES_WP_CLI_KEY overrides the key file for tests.
# Usage: install_wp_cli_release [<path>]   (default /usr/local/bin/wp)
function install_wp_cli_release() {
    local bin="${1:-/usr/local/bin/wp}" version="${WP_CLI_VER:-}"
    local key="${ES_WP_CLI_KEY:-/usr/local/bin/enginescript/scripts/install/wp-cli/wp-cli-release-key.asc}"
    local url work reported status=0

    if [[ ! "${version}" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ ]]; then
        echo "Error: WP_CLI_VER (\"${version}\") is not a WP-CLI release version; WP-CLI was not changed." >&2
        return 1
    fi
    url="https://github.com/wp-cli/wp-cli/releases/download/v${version}/wp-cli-${version}.phar"
    work="$(mktemp -d)" || return 1

    if ! curl -fsSL --proto '=https' --retry 3 -o "${work}/wp-cli.phar" "${url}" \
        || ! curl -fsSL --proto '=https' --retry 3 -o "${work}/wp-cli.phar.asc" "${url}.asc"; then
        echo "Error: WP-CLI ${version} could not be downloaded from ${url}; WP-CLI was not changed." >&2
        status=1
    # gpgv reads only a binary keyring, made here in the temporary folder
    elif ! gpg --batch --quiet --homedir "${work}" --dearmor < "${key}" > "${work}/key.gpg" \
        || ! gpgv --homedir "${work}" --keyring "${work}/key.gpg" "${work}/wp-cli.phar.asc" "${work}/wp-cli.phar" > /dev/null 2>&1; then
        echo "Error: the signature of WP-CLI ${version} is not good for the WP-CLI release key; WP-CLI was not changed." >&2
        status=1
    elif ! reported="$(cd / && php "${work}/wp-cli.phar" cli version --allow-root 2> /dev/null)" \
        || [[ "${reported}" != "WP-CLI ${version}" ]]; then
        echo "Error: the downloaded WP-CLI reports \"${reported}\", not WP-CLI ${version}; WP-CLI was not changed." >&2
        status=1
    # Copied beside the old one first, so the switch is a rename
    elif ! install -m 755 "${work}/wp-cli.phar" "${bin}.new" || ! mv -f "${bin}.new" "${bin}"; then
        rm -f "${bin}.new"
        echo "Error: ${bin} could not be replaced." >&2
        status=1
    else
        echo "WP-CLI ${version} installed (signature checked)."
    fi
    rm -rf "${work}"
    return "${status}"
}


# ----------------------------------------------------------------
# Write the admin site's login, ADMIN_CONTROL_PANEL_USERNAME and ADMIN_CONTROL_PANEL_PASSWORD
# (install options), to the file Nginx checks for the admin site and the staging copies. The
# install and every EngineScript update run it, so a password changed with es.config takes effect,
# and the old one stops working, at the next update. A file that already holds this login is left
# as it is; otherwise it is replaced whole through a temporary file, so Nginx never reads half of
# it. The password reaches openssl on standard input, never on a command line. Returns 1, and
# leaves the file as it is, when the username or password is empty or PLACEHOLDER (the template's
# value, which anyone can look up), or holds a line break, or the username holds a colon.
# ES_ADMIN_HTPASSWD overrides the file for tests.
# Usage: write_admin_login
function write_admin_login() {
    local file="${ES_ADMIN_HTPASSWD:-/etc/nginx/restricted-access/.htpasswd}"
    local user="${ADMIN_CONTROL_PANEL_USERNAME:-}" password="${ADMIN_CONTROL_PANEL_PASSWORD:-}" # nosemgrep: codacy.bash.security.hard-coded-password -- read from the options file, not hard-coded
    local apr1_salt='^[$]apr1[$]([^$]+)[$]' current="" hash temp

    if [[ -z "${user}" || "${user}" == "PLACEHOLDER" || -z "${password}" || "${password}" == "PLACEHOLDER" ]]; then # nosemgrep: generic.secrets.gitleaks.hashicorp-tf-password.hashicorp-tf-password -- the template's placeholder, not a password
        echo "Error: Set ADMIN_CONTROL_PANEL_USERNAME and ADMIN_CONTROL_PANEL_PASSWORD in the options file (es.config); they are empty or PLACEHOLDER. The admin login was not changed." >&2
        [[ "$(head -n 1 "${file}" 2> /dev/null)" == PLACEHOLDER:* ]] \
            && echo "WARNING: The admin site now accepts the template's login (PLACEHOLDER), which anyone can look up. Set a username and password with es.config, then run es.update." >&2
        return 1
    fi
    if [[ "${user}" == *[:$'\n']* || "${password}" == *$'\n'* ]]; then
        echo "Error: ADMIN_CONTROL_PANEL_USERNAME cannot hold a colon, and neither it nor ADMIN_CONTROL_PANEL_PASSWORD a line break. The admin login was not changed." >&2
        return 1
    fi

    # Already this login: the file stays as it is
    [[ -f "${file}" ]] && current="$(cat "${file}")"
    if [[ "${current%%:*}" == "${user}" && "${current#*:}" =~ ${apr1_salt} ]] \
        && hash="$(printf '%s' "${password}" | openssl passwd -apr1 -salt "${BASH_REMATCH[1]}" -stdin)" \
        && [[ "${current}" == "${user}:${hash}" ]]; then
        return 0
    fi

    hash="$(printf '%s' "${password}" | openssl passwd -apr1 -stdin)" \
        || { echo "Error: openssl could not hash the admin password. The admin login was not changed." >&2; return 1; }
    mkdir -p "$(dirname "${file}")" && temp="$(mktemp "$(dirname "${file}")/.htpasswd.XXXXXX")" || return 1
    if printf '%s:%s\n' "${user}" "${hash}" > "${temp}" && chown root:www-data "${temp}" && chmod 640 "${temp}" \
        && mv -f "${temp}" "${file}"; then
        echo "The admin login (${user}) was written to ${file}."
        return 0
    fi
    rm -f "${temp}"
    echo "Error: Failed to write the admin login to ${file}. The admin login was not changed." >&2
    return 1
}


# ----------------------------------------------------------------
# Set up Composer, which WP-CLI uses to install and update its packages as root: its home is a
# folder only root can open, with HTTPS-only GitHub access in its config.json. The home was once a
# fixed name in /tmp, where any user, a site's PHP included, could make that folder first and write
# the config that root's Composer then reads. A home that is a link or not owned by root is
# refused. Git gets the same HTTPS rewrites. ES_COMPOSER_HOME overrides the folder for tests.
#
# WP-CLI is also pointed at the shared packages folder (wp_cli_packages_dir), which is set up
# here with the same checks: root owns it, and everyone can read it.
# Usage: configure_wp_cli_package_fetching
function configure_wp_cli_package_fetching() {
    local home="${ES_COMPOSER_HOME:-/var/lib/enginescript/composer}" packages
    packages="$(wp_cli_packages_dir)"

    if [[ -L "${home}" ]] || { [[ -e "${home}" ]] && [[ ! -d "${home}" || "$(stat -c %u "${home}")" != "$(id -u)" ]]; }; then
        echo "Error: ${home} is not a folder owned by $(id -un); Composer was not set up." >&2
        return 1
    fi
    mkdir -p "${home}" && chmod 700 "${home}" \
        || { echo "Error: Failed to create Composer home at ${home}" >&2; return 1; }
    if [[ -L "${packages}" ]] || { [[ -e "${packages}" ]] && [[ ! -d "${packages}" || "$(stat -c %u "${packages}")" != "$(id -u)" ]]; }; then
        echo "Error: ${packages} is not a folder owned by $(id -un); WP-CLI's packages were not set up." >&2
        return 1
    fi
    install -d -m 755 "$(dirname "${packages}")" "${packages}" \
        || { echo "Error: Failed to create WP-CLI's packages folder at ${packages}" >&2; return 1; }
    export COMPOSER_ALLOW_SUPERUSER=1
    export COMPOSER_HOME="${home}"
    export WP_CLI_PACKAGES_DIR="${packages}"

    # shellcheck disable=SC2016  # PHP code: its $ variables are PHP's, not the shell's
    php -r '
        $file = rtrim($argv[1], "/") . "/config.json";
        if (is_link($file)) {
            fwrite(STDERR, "Error: {$file} is a link; Composer was not set up\n");
            exit(1);
        }
        $config = [];
        if (is_file($file)) {
            $contents = file_get_contents($file);
            if ($contents !== false && trim($contents) !== "") {
                $decoded = json_decode($contents, true);
                if (!is_array($decoded)) {
                    fwrite(STDERR, "Error: Invalid Composer config JSON at {$file}\n");
                    exit(1);
                }
                $config = $decoded;
            }
        }
        if (!isset($config["config"]) || !is_array($config["config"])) {
            $config["config"] = [];
        }
        $config["config"]["github-protocols"] = ["https"];
        $config["config"]["use-github-api"] = false;
        $json = json_encode($config, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES);
        if ($json === false || file_put_contents($file, $json . PHP_EOL) === false) {
            fwrite(STDERR, "Error: Failed to write Composer config at {$file}\n");
            exit(1);
        }
    ' "${home}" || return 1

    local git_config_count=0
    if [[ "${GIT_CONFIG_COUNT:-}" =~ ^[0-9]+$ ]]; then
        git_config_count="${GIT_CONFIG_COUNT}"
    fi

    export GIT_CONFIG_COUNT=$((git_config_count + 2))
    export "GIT_CONFIG_KEY_${git_config_count}=url.https://github.com/.insteadOf"
    export "GIT_CONFIG_VALUE_${git_config_count}=git@github.com:"

    local next_git_config=$((git_config_count + 1))
    export "GIT_CONFIG_KEY_${next_git_config}=url.https://github.com/.insteadOf"
    export "GIT_CONFIG_VALUE_${next_git_config}=ssh://git@github.com/"
}


# ----------------------------------------------------------------
# WP-CLI's packages: the commands EngineScript adds to WP-CLI
#
# They are in a folder root owns and everyone can read, so the doctor scan (wp-cli-doctor.sh) can
# run them as www-data, and no site can change their code. Root installs and updates them there,
# after configure_wp_cli_package_fetching. Root's WP-CLI commands run from / (cd /): WP-CLI loads
# the wp-cli.yml it finds in the current folder or above it, and a site's folder holds one that
# the site can write. ES_WP_CLI_PACKAGES_DIR overrides the folder for tests.
WP_CLI_PACKAGES=("pantheon-systems/wp_launch_check" "wp-cli/doctor-command")

# Usage: wp_cli_packages_dir
function wp_cli_packages_dir() {
    echo "${ES_WP_CLI_PACKAGES_DIR:-/usr/local/share/wp-cli/packages}"
}

# Usage: install_wp_cli_package <package> <version constraint>
# Install one package into WP_CLI_PACKAGES_DIR, unless it is there already. WP-CLI shows Composer's
# whole dependency resolution, so that output is shown only on a failure. WP_CLI_BIN overrides
# the wp command.
function install_wp_cli_package() {
    local package="$1" constraint="$2" output
    if [[ -d "${WP_CLI_PACKAGES_DIR:?}/vendor/${package}" ]]; then
        return 0
    fi
    if ! output="$(cd / && "${WP_CLI_BIN:-/usr/local/bin/wp}" package install "${package}:${constraint}" --allow-root 2>&1)"; then
        echo "${output}" >&2
        echo "Warning: Failed to install WP-CLI package ${package}. WP-CLI works without it; the next WP-CLI update tries again." >&2
        return 1
    fi
    echo "Installed WP-CLI package ${package}"
}

# Usage: install_wp_cli_packages
# Install each of WP_CLI_PACKAGES that is missing (@stable: Composer picks the newest release
# that works with the installed WP-CLI). Returns non-zero when one failed; WP-CLI works without
# them.
function install_wp_cli_packages() {
    local package status=0
    for package in "${WP_CLI_PACKAGES[@]}"; do
        install_wp_cli_package "${package}" "@stable" || status=1
    done
    share_wp_cli_packages || status=1
    return "${status}"
}

# Usage: share_wp_cli_packages
# Let everyone read the packages folder (www-data runs the packages' code), whatever umask
# Composer wrote it with
function share_wp_cli_packages() {
    chmod -R u+rwX,go=rX "${WP_CLI_PACKAGES_DIR:?}"
}


# ----------------------------------------------------------------
# Install the acme.sh release ACME_SH_VER (enginescript-variables.txt), for the install and the
# daily update. The release's git tag is cloned from GitHub. It must be a signed tag that verifies
# against the acme.sh maintainer's SSH key, which EngineScript keeps
# (scripts/install/acme/acme-sh-allowed-signers); the files checked out must be the tag's commit,
# and the script must report that version. Only then does acme.sh's own --install copy it into
# the acme.sh folder, which keeps the account, the certificates, and their settings; an existing
# install keeps its cron job and shell alias. acme.sh's daily self-upgrade, which installs its
# unsigned master branch, is turned off: a new release reaches servers when EngineScript's
# version check raises ACME_SH_VER. ES_ACME_SH_REPO and ES_ACME_SH_SIGNERS override the
# repository and the key file for tests.
# Usage: install_acme_sh_release [<acme.sh folder>]   (default /root/.acme.sh)
function install_acme_sh_release() {
    local home="${1:-/root/.acme.sh}" version="${ACME_SH_VER:-}"
    local repo="${ES_ACME_SH_REPO:-https://github.com/acmesh-official/acme.sh.git}"
    local signers="${ES_ACME_SH_SIGNERS:-/usr/local/bin/enginescript/scripts/install/acme/acme-sh-allowed-signers}"
    local work reported status=0
    local -a install_args=(--install --home "${home}")

    if [[ ! "${version}" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ ]]; then
        echo "Error: ACME_SH_VER (\"${version}\") is not an acme.sh release version; acme.sh was not changed." >&2
        return 1
    fi
    work="$(mktemp -d)" || return 1

    if ! git -c advice.detachedHead=false clone --quiet --depth 1 --branch "${version}" "${repo}" "${work}/src" > "${work}/clone.log" 2>&1; then
        echo "Error: acme.sh ${version} could not be downloaded from ${repo}; acme.sh was not changed." >&2
        sed 's/^/  /' "${work}/clone.log" >&2
        status=1
    # A lightweight tag has no signature to check; verify-tag needs the tag object
    elif [[ "$(git -C "${work}/src" cat-file -t "refs/tags/${version}" 2> /dev/null)" != "tag" ]] \
        || ! git -C "${work}/src" -c gpg.ssh.allowedSignersFile="${signers}" verify-tag "${version}" > /dev/null 2>&1; then
        echo "Error: the git tag of acme.sh ${version} is not signed with the acme.sh release key; acme.sh was not changed." >&2
        status=1
    elif [[ "$(git -C "${work}/src" rev-parse HEAD)" != "$(git -C "${work}/src" rev-parse "${version}^{commit}")" ]]; then
        echo "Error: the files checked out are not those of the acme.sh ${version} tag; acme.sh was not changed." >&2
        status=1
    elif reported="$(sed -n 's/^VER=//p' "${work}/src/acme.sh" | head -n 1)" && [[ "${reported}" != "${version}" ]]; then
        echo "Error: the downloaded acme.sh reports version \"${reported}\", not ${version}; acme.sh was not changed." >&2
        status=1
    else
        # An existing install keeps its own cron job and the alias in root's shell profile
        [[ -x "${home}/acme.sh" ]] && install_args+=(--nocron --noprofile)
        if ! (cd "${work}/src" && ./acme.sh "${install_args[@]}") > "${work}/install.log" 2>&1; then
            echo "Error: acme.sh ${version} could not be installed into ${home}:" >&2
            sed 's/^/  /' "${work}/install.log" >&2
            status=1
        elif ! disable_acme_sh_auto_upgrade "${home}"; then
            status=1
        else
            echo "acme.sh ${version} installed (signed release tag checked)."
        fi
    fi
    rm -rf "${work}"
    return "${status}"
}


# ----------------------------------------------------------------
# Turn off acme.sh's daily self-upgrade (AUTO_UPGRADE in its account.conf), which would replace
# the pinned release with acme.sh's master branch from its cron job.
# Usage: disable_acme_sh_auto_upgrade [<acme.sh folder>]   (default /root/.acme.sh)
function disable_acme_sh_auto_upgrade() {
    local conf="${1:-/root/.acme.sh}/account.conf"
    if grep -qx "AUTO_UPGRADE='0'" "${conf}" 2> /dev/null && [[ "$(grep -c '^AUTO_UPGRADE=' "${conf}")" == "1" ]]; then
        return 0
    fi
    if [[ -f "${conf}" ]]; then
        sed -i '/^AUTO_UPGRADE=/d' "${conf}" || return 1
    fi
    printf "AUTO_UPGRADE='0'\n" >> "${conf}" || { echo "Error: could not turn off acme.sh's self-upgrade in ${conf}." >&2; return 1; }
}


# ----------------------------------------------------------------
# The acme.sh version installed in an acme.sh folder (its VER line), or nothing.
# Usage: acme_sh_installed_version [<acme.sh folder>]   (default /root/.acme.sh)
function acme_sh_installed_version() {
    sed -n 's/^VER=//p' "${1:-/root/.acme.sh}/acme.sh" 2> /dev/null | head -n 1
}


# ----------------------------------------------------------------
# Bring acme.sh to the pinned release ACME_SH_VER, for the daily update and Update Server Tools:
# a server on any other version (including acme.sh's master branch, which its self-upgrade
# installs) gets the release, and the self-upgrade stays off either way. A server without acme.sh
# is left alone (es.install installs it).
# Usage: update_acme_sh_release [<acme.sh folder>]   (default /root/.acme.sh)
function update_acme_sh_release() {
    local home="${1:-/root/.acme.sh}" installed
    if [[ ! -x "${home}/acme.sh" ]]; then
        echo "acme.sh is not installed in ${home}, so it was not updated."
        return 0
    fi
    installed="$(acme_sh_installed_version "${home}")"
    if [[ "${installed}" == "${ACME_SH_VER:-}" ]]; then
        echo "acme.sh ${installed} is up to date."
        disable_acme_sh_auto_upgrade "${home}"
        return
    fi
    echo "acme.sh ${installed:-(unknown version)} -> ${ACME_SH_VER:-}"
    install_acme_sh_release "${home}"
}


# ----------------------------------------------------------------
# The key types of the CA certificates in a chain file (the issuing CA and any cross-signs), as
# "P-256", "P-384", or "RSA", one per line in the file's order.
# Usage: certificate_chain_ca_keys <ca.pem>
function certificate_chain_ca_keys() {
    openssl crl2pkcs7 -nocrl -certfile "$1" 2> /dev/null | openssl pkcs7 -print_certs -text -noout 2> /dev/null \
        | awk '
            /^ *Certificate:$/ { if (seen) print key; seen = 1; key = "RSA" }
            /NIST CURVE: P-[0-9]+/ { key = $NF }
            /ASN1 OID: prime256v1/ && key == "RSA" { key = "P-256" }
            /ASN1 OID: secp384r1/ && key == "RSA" { key = "P-384" }
            END { if (seen) print key }
        '
}


# ----------------------------------------------------------------
# Safety net for Chrome's distrust of CA keys that use ECDSA P-256 (from 2027-03-15, also for
# certificates issued earlier). ZeroSSL issued every ECDSA certificate from a CA with a P-256 key
# until it moved to new P-384 CAs in December 2026; the normal renewal (about every 30 days)
# brings the new chain. From ES_P256_RENEW_FROM on, a site whose installed chain still has a CA
# with a P-256 key, and whose certificate is at least 7 days old, is renewed now (with its saved
# settings, so with the P-384 key). A certificate younger than that came from the CA that issues
# today, and renewing it again would bring the same chain. ES_ACME_HOME, ES_NGINX_SSL_DIR, and
# ES_TODAY (YYYY-MM-DD) override the folders and the date for tests.
# Usage: renew_p256_ca_certificates
function renew_p256_ca_certificates() {
    local home="${ES_ACME_HOME:-/root/.acme.sh}" ssl_dir="${ES_NGINX_SSL_DIR:-/etc/nginx/ssl}"
    local today="${ES_TODAY:-$(date -u +%F)}" from="${ES_P256_RENEW_FROM:-2026-12-21}"
    local conf dir domain issued age failures=0

    [[ "${today}" < "${from}" ]] && return 0
    for conf in "${home}"/*_ecc/*.conf; do
        dir="${conf%/*}"
        domain="${dir##*/}"
        domain="${domain%_ecc}"
        [[ -f "${conf}" && "${conf}" == "${dir}/${domain}.conf" ]] || continue
        [[ -f "${ssl_dir}/${domain}/ca.pem" && -f "${ssl_dir}/${domain}/cert.pem" ]] || continue
        certificate_chain_ca_keys "${ssl_dir}/${domain}/ca.pem" | grep -qx 'P-256' || continue
        issued="$(openssl x509 -noout -startdate -in "${ssl_dir}/${domain}/cert.pem" 2> /dev/null)" || continue
        age=$(( ($(date -u -d "${today}" +%s) - $(date -u -d "${issued#notBefore=}" +%s)) / 86400 ))
        [[ "${age}" -ge 7 ]] || continue
        echo "${domain}: its certificate chains to a CA with a P-256 key, which Chrome stops trusting on 2027-03-15. Renewing it now..."
        if ! "${home}/acme.sh" --renew -d "${domain}" --ecc --force; then
            echo "Error: the certificate of ${domain} could not be renewed; the current one stays in place. See ${home}/acme.sh.log" >&2
            failures=1
        fi
    done
    return "${failures}"
}


# ----------------------------------------------------------------
# A site certificate's key and its issuing CA's key, from the files acme.sh installs
# (<dir>/cert.pem and <dir>/ca.pem), as "key P-384, issuing CA key P-384". A CA with a P-256 key
# gets a note: Chrome stops trusting it on 2027-03-15, so renew_p256_ca_certificates renews the
# certificate early. Returns 1 when the folder has no certificate.
# Usage: site_certificate_keys <dir>
function site_certificate_keys() {
    local dir="$1" own ca
    [[ -f "${dir}/cert.pem" ]] || return 1
    own="$(openssl x509 -noout -text -in "${dir}/cert.pem" 2> /dev/null | sed -n 's/^ *NIST CURVE: //p' | head -n 1)"
    ca="$(certificate_chain_ca_keys "${dir}/ca.pem" | head -n 1)"
    printf 'key %s, issuing CA key %s%s\n' "${own:-RSA}" "${ca:-unknown}" \
        "$([[ "${ca}" == P-256 ]] && echo ' (renewed early: Chrome stops trusting it on 2027-03-15)')"
}


# ----------------------------------------------------------------
# The top-level server blocks of Nginx files, read without running nginx -T. One line per block,
# tab-separated: "<file>:<line>", then these fields (nginx_server_block_field reads one):
#   tls        yes when the block listens on 443 with "ssl" or "quic". A commented QUIC listener
#              counts, since INSTALL_HTTP3=1 turns it on.
#   quic       yes, commented, or no
#   plain      the ports it listens on without TLS (comma-separated), or "-"
#   default    yes when a listener is the default_server
#   sslshared  yes when it includes ssl/sslshared.conf
#   client_ca  its ssl_client_certificate file, or "-"
#   verify     its own ssl_verify_client value, or "-" (then sslshared.conf's applies, if included)
#   reject     its own ssl_reject_handshake value, or "-"
#   redirect   yes when it has "return 301 https://..." (the port 80 server)
# Directives inside location blocks are not read: none of these can be set there.
# Usage: nginx_server_blocks <file>...
function nginx_server_blocks() {
    awk '
        function flush() {
            printf "%s\ttls=%s\tquic=%s\tplain=%s\tdefault=%s\tsslshared=%s\tclient_ca=%s\tverify=%s\treject=%s\tredirect=%s\n", \
                start, tls, quic, (plain == "" ? "-" : plain), dflt, shared, ca, verify, reject, redirect
            start = ""
        }
        FNR == 1 { depth = 0; start = "" }
        {
            raw = $0
            line = raw
            sub(/(^|[[:space:]])#.*$/, "", line)
            if (depth == 0 && line ~ /^[[:space:]]*server[[:space:]]*\{/) {
                start = FILENAME ":" FNR
                tls = "no"; quic = "no"; plain = ""; dflt = "no"; shared = "no"; ca = "-"; verify = "-"; reject = "-"; redirect = "no"
            }
            if (start != "" && depth == 1) {
                commented = 0
                text = line
                if (raw ~ /^[[:space:]]*#[[:space:]]*listen[[:space:]]/) {
                    commented = 1
                    text = raw
                    sub(/^[[:space:]]*#[[:space:]]*/, "", text)
                    sub(/;.*$/, "", text)
                }
                sub(/^[[:space:]]+/, "", text)
                sub(/[[:space:]]*;[[:space:]]*$/, "", text)
                n = split(text, f, /[[:space:]]+/)
                if (f[1] == "listen") {
                    port = f[2]
                    sub(/^.*:/, "", port)
                    has_ssl = 0
                    has_quic = 0
                    for (i = 3; i <= n; i++) {
                        if (f[i] == "ssl") has_ssl = 1
                        if (f[i] == "quic") has_quic = 1
                        if (f[i] == "default_server" && !commented) dflt = "yes"
                    }
                    if (has_quic && !commented) quic = "yes"
                    if (has_quic && commented && quic == "no") quic = "commented"
                    if (port == "443" && (has_quic || (has_ssl && !commented))) tls = "yes"
                    if (!commented && !has_ssl && !has_quic && index("," plain ",", "," port ",") == 0) {
                        plain = (plain == "" ? port : plain "," port)
                    }
                } else if (f[1] == "include" && f[2] ~ /(^|\/)ssl\/sslshared\.conf$/) {
                    shared = "yes"
                } else if (f[1] == "ssl_client_certificate") {
                    ca = f[2]
                } else if (f[1] == "ssl_verify_client") {
                    verify = f[2]
                } else if (f[1] == "ssl_reject_handshake") {
                    reject = f[2]
                } else if (f[1] == "return" && f[2] == "301" && f[3] ~ /^https:\/\//) {
                    redirect = "yes"
                }
            }
            depth += gsub(/\{/, "{", line) - gsub(/\}/, "}", line)
            if (start != "" && depth == 0) flush()
        }
    ' "$@"
}

# One field of a nginx_server_blocks line.
# Usage: nginx_server_block_field <line> <field>
function nginx_server_block_field() {
    local value="${1#*$'\t'"$2"=}"
    printf '%s\n' "${value%%$'\t'*}"
}


# ----------------------------------------------------------------
# es.debug's origin checks: who can reach this server's sites, read from its files as Centmin
# Mod's web-origin-audit does (no nginx -T, no configuration printed, no network calls, no
# overall grade). What cannot be read is "unknown". Prints "<check><TAB><result>" lines.
# ES_NGINX_DIR, ES_SITES_LIST, and ES_TODAY (YYYY-MM-DD) override the Nginx folder, the site list,
# and the date for tests; a test can also replace ufw with a function.
# Usage: origin_checks
function origin_checks() {
    local nginx_dir="${ES_NGINX_DIR:-/etc/nginx}" today="${ES_TODAY:-$(date -u +%F)}"
    local SITES=() site name file result refreshed age ranges ufw_out open_ports shared_verify
    local block verify ca subject part

    # The Cloudflare ranges whose CF-Connecting-IP header Nginx takes as the visitor's address
    file="${nginx_dir}/globals/cloudflare.conf"
    if [[ -r "${file}" ]] && refreshed="$(date -u -r "${file}" +%F 2> /dev/null)"; then
        ranges="$(grep -cE '^[[:space:]]*set_real_ip_from ' "${file}" || true)"
        age=$(( ($(date -u -d "${today}" +%s) - $(date -u -d "${refreshed}" +%s)) / 86400 ))
        result="${ranges} ranges, refreshed ${refreshed}"
        if [[ "${age}" -gt 45 ]]; then
            result+=" (${age} days ago: the list is refreshed on the 1st of each month, so check root's crontab)"
        fi
    else
        result="unknown (${file} is missing)"
    fi
    printf '%s\t%s\n' "Cloudflare ranges trusted for visitor addresses" "${result}"

    # Ports 80 and 443 in the firewall
    if ! command -v ufw > /dev/null 2>&1; then
        result="unknown (ufw is not installed)"
    elif ! ufw_out="$(ufw status 2> /dev/null)"; then
        result="unknown (ufw status failed)"
    elif grep -q '^Status: inactive' <<< "${ufw_out}"; then
        result="UFW is off: every port is open to every address"
    elif ! grep -q '^Status: active' <<< "${ufw_out}"; then
        result="unknown"
    else
        open_ports="$(awk '
            {
                for (i = 2; i <= NF && $i != "ALLOW"; i++) ;
                if (i > NF) next
                from = $(i + 1)
                if (from == "IN") from = $(i + 2)
                if (from != "Anywhere") next
                to = $1
                sub(/\/(tcp|udp)$/, "", to)
                if (to == "Anywhere") { p80 = 1; p443 = 1; next }
                n = split(to, p, ",")
                for (j = 1; j <= n; j++) { if (p[j] == "80") p80 = 1; if (p[j] == "443") p443 = 1 }
            }
            END { if (p80 && p443) print "80 and 443"; else if (p80) print "80"; else if (p443) print "443" }
        ' <<< "${ufw_out}")"
        case "${open_ports}" in
            "") result="ports 80 and 443 open only to the addresses UFW lists" ;;
            80) result="port 80 open to every address (it only redirects to HTTPS); 443 only to the addresses UFW lists" ;;
            443) result="port 443 open to every address: the client certificate (below) is what keeps everyone but Cloudflare out" ;;
            *) result="ports 80 and 443 open to every address: the client certificate (below) is what keeps everyone but Cloudflare out" ;;
        esac
    fi
    printf '%s\t%s\n' "Firewall" "${result}"

    # HTTP/3: the default server holds the QUIC listeners
    file="${nginx_dir}/admin/admin.localhost.conf"
    if [[ ! -r "${file}" ]]; then
        result="unknown (${file} is missing)"
    elif grep -qE '^[[:space:]]*listen[[:space:]][^;]*[[:space:]]quic([[:space:];]|$)' "${file}"; then
        result="on (UDP port 443). Cloudflare connects to origins over TCP, so only direct connections use it"
    else
        result="off"
    fi
    printf '%s\t%s\n' "HTTP/3 (QUIC) listener" "${result}"

    # Each site and its admin subdomain: is a client certificate required, and from which CA
    shared_verify="$(sed -n 's/^[[:space:]]*ssl_verify_client[[:space:]][[:space:]]*\([^;[:space:]]*\)[[:space:]]*;.*/\1/p' "${nginx_dir}/ssl/sslshared.conf" 2> /dev/null | tail -n 1)"
    es_sites
    if [[ "${#SITES[@]}" -eq 0 ]]; then
        printf '%s\t%s\n' "Sites" "none yet"
    fi
    for site in "${SITES[@]}"; do
        for name in "${site}" "admin.${site}"; do
            if [[ "${name}" == "admin.${site}" ]]; then
                file="${nginx_dir}/admin/${name}.conf"
            else
                file="${nginx_dir}/sites-enabled/${name}.conf"
            fi
            result=""
            if [[ ! -r "${file}" ]]; then
                result="unknown (${file} is missing)"
            else
                while IFS= read -r block; do
                    [[ "$(nginx_server_block_field "${block}" tls)" == "yes" ]] || continue
                    verify="$(nginx_server_block_field "${block}" verify)"
                    if [[ "${verify}" == "-" && "$(nginx_server_block_field "${block}" sslshared)" == "yes" ]]; then
                        verify="${shared_verify:-unknown}"
                    elif [[ "${verify}" == "-" ]]; then
                        verify="off"
                    fi
                    if [[ "${verify}" == "on" ]]; then
                        part="client certificate required"
                    elif [[ "${verify}" == "unknown" ]]; then
                        part="client certificate unknown (sslshared.conf is missing or does not set ssl_verify_client)"
                    else
                        part="client certificate NOT required (ssl_verify_client ${verify}): anyone can connect directly"
                    fi
                    ca="$(nginx_server_block_field "${block}" client_ca)"
                    if [[ "${ca}" == "-" ]]; then
                        part+="; no CA file set"
                    elif ! subject="$(openssl x509 -noout -subject -in "${ca}" 2> /dev/null)"; then
                        part+="; CA unknown (${ca} is missing or not a certificate)"
                    elif [[ "${subject}" == *"origin-pull.cloudflare.net"* ]]; then
                        part+="; Cloudflare's shared origin pull CA (any Cloudflare zone pointed at this server passes)"
                    else
                        subject="$(sed -n 's/.*CN *= *\([^,\/]*\).*/\1/p' <<< "${subject}")"
                        part+="; own CA (${subject:-no common name})"
                    fi
                    result+="${result:+ / }${part}"
                done < <(nginx_server_blocks "${file}")
                result="${result:-no HTTPS server block}"
            fi
            printf '%s\t%s\n' "${name}" "${result}"
        done
        result="$(site_certificate_keys "${nginx_dir}/ssl/${site}")" || result="unknown (no certificate in ${nginx_dir}/ssl/${site})"
        printf '%s\t%s\n' "${site} certificate" "${result}"
        printf '%s\t%s\n' "${site} Cloudflare origin certificate" "$(origin_pull_status "${site}")"
    done
}


# ----------------------------------------------------------------
# Unpack a plugin zip in a site's plugins folder and swap the new copy in for the old one, as
# www-data, which owns the folder: a link the site puts in the path then leads only where the
# site could already write, where root would follow it anywhere. The copy is unpacked in a dot
# folder, which WordPress loads no plugin from; a failed unpack or swap leaves the old copy.
# Usage: install_plugin_as_www_data <zip> <plugins folder> <slug>
function install_plugin_as_www_data() {
    # shellcheck disable=SC2016  # the inner shell's variables
    (cd / && run_as_www_data sh -c '
        zip=$1 dir=$2 slug=$3
        new=$(mktemp -d "$dir/.$slug-new.XXXXXX") || exit 1
        if unzip -q "$zip" -d "$new" && [ -d "$new/$slug" ] && [ ! -L "$new/$slug" ] \
            && find "$new/$slug" -type d -exec chmod 0755 {} + \
            && find "$new/$slug" -type f -exec chmod 0644 {} +; then
            if [ -e "$dir/$slug" ] || [ -L "$dir/$slug" ]; then
                mv -T -- "$dir/$slug" "$new/.es-old" || { rm -rf -- "$new"; exit 1; }
            fi
            if mv -T -- "$new/$slug" "$dir/$slug"; then
                rm -rf -- "$new"
                exit 0
            fi
            if [ -e "$new/.es-old" ] || [ -L "$new/.es-old" ]; then
                mv -T -- "$new/.es-old" "$dir/$slug"
            fi
        fi
        rm -rf -- "$new"
        exit 1
    ' sh "$1" "$2" "$3")
}


# ----------------------------------------------------------------
# Install or update EngineScript's own plugins (Site Exporter and Site Optimizer, at the versions
# in enginescript-variables.txt) in one or more sites, when INSTALL_ENGINESCRIPT_PLUGINS=1. Each
# zip is downloaded and checked once. It is extracted beside the plugin's folder, which is then
# swapped in, so a failed download or extract leaves the site's current copy untouched. Returns
# 1 when a plugin failed for any site.
# Usage: install_enginescript_plugins <domain> [domain...]
function install_enginescript_plugins() {
    local zip_dir domain plugins_dir entry slug version zip plugin_failed=0
    local plugins=("enginescript-site-exporter ${ES_SE_PLUGIN_VER}" "enginescript-site-optimizer ${ES_SO_PLUGIN_VER}")

    if [[ "${INSTALL_ENGINESCRIPT_PLUGINS:-0}" != "1" ]]; then
        echo "Skipping the EngineScript plugins (INSTALL_ENGINESCRIPT_PLUGINS is not 1)."
        return 0
    fi
    zip_dir="$(mktemp -d /tmp/enginescript-plugins.XXXXXX)" || return 1
    # www-data unpacks the zips (below), so it may read them, but not change them
    chmod 755 "${zip_dir}"

    for entry in "${plugins[@]}"; do
        slug="${entry% *}"
        version="${entry#* }"
        zip="${zip_dir}/${slug}-${version}.zip"
        if ! curl -fsSL --proto '=https' --retry 3 -o "${zip}" \
                "https://github.com/EngineScript/${slug}/releases/download/v${version}/${slug}-${version}.zip" \
            || ! unzip -tq "${zip}" > /dev/null; then
            rm -f "${zip}"
            echo "Error: Failed to download ${slug} ${version}; the sites keep their current copy." >&2
            plugin_failed=1
            continue
        fi
        chmod 644 "${zip}"

        for domain in "$@"; do
            plugins_dir="/var/www/sites/${domain}/html/wp-content/plugins"
            if [[ ! -d "${plugins_dir}" ]]; then
                echo "Warning: ${plugins_dir} does not exist; skipping ${slug} for ${domain}." >&2
                continue
            fi
            if ! install_plugin_as_www_data "${zip}" "${plugins_dir}" "${slug}"; then
                echo "Error: ${slug} ${version} could not be installed for ${domain}; it keeps its current copy." >&2
                plugin_failed=1
                continue
            fi
            echo "${slug} ${version} installed for ${domain}."
        done
    done

    rm -rf "${zip_dir}"
    return "${plugin_failed}"
}


# ----------------------------------------------------------------
# List the PHP files in a site's uploads folder, which should hold only media: PHP there is a
# common sign of a break-in. The folders Sucuri and WP Migrate DB keep their own PHP in are skipped.
# Usage: find_php_in_uploads <uploads folder>
function find_php_in_uploads() {
    find "$1" \( -path "$1/sucuri" -o -path "$1/wp-migrate-db" \) -prune -o -type f \
        \( -iname '*.php' -o -iname '*.php[0-9]' -o -iname '*.phtml' -o -iname '*.phar' \) -print
}


# ----------------------------------------------------------------
# Run a tool from a menu, or say how to install it. Update Server Tools installs fail2ban,
# Gixy-Next, and Lynis; the others are Ubuntu packages with the same name as their command.
# (run_tool, further down, is the install's: it runs a tool's install script.)
# Usage: run_menu_tool <tool> <command> [arguments]
function run_menu_tool() {
    local tool="$1"
    shift
    if ! command -v "${tool}" > /dev/null 2>&1; then
        case "${tool}" in
            fail2ban-client|gixy|lynis)
                echo "${tool} is not installed. Install it with: es.menu > Update Software > Update Server Tools" ;;
            *)
                echo "${tool} is not installed. Install it with: apt-get install ${tool}" ;;
        esac
        return 1
    fi
    "$@"
}


# ----------------------------------------------------------------
# Print text indented by two spaces, or "none" when it is empty (for the menus' reports)
function print_or_none() {
    if [[ -n "$1" ]]; then
        printf '  %s\n' "${1//$'\n'/$'\n'  }"
    else
        echo "  none"
    fi
}


# ----------------------------------------------------------------
# The PPAs EngineScript adds (repositories-install.sh). A new Ubuntu LTS release takes a PPA's
# owner some time: a PPA with no packages for this release yet is skipped at install time, and
# add_missing_ppas (weekly-maintenance.sh) adds it once it has them.
ENGINESCRIPT_PPAS=(
    "ppa:canonical-server/server-backports"
    "ppa:maxmind/ppa"
    "ppa:git-core/ppa"
    "ppa:lepapareil/hurl"
    "ppa:deadsnakes/ppa"
)

# Print the HTTP status of a PPA's package index for this server's Ubuntu release (its
# codename's InRelease): 200 it has packages, 404 it has none yet, anything else (000 is no
# connection) the question could not be asked
function ppa_release_status() {
    local ppa="$1"
    curl -s -o /dev/null -w '%{http_code}' -L --proto '=https' --proto-redir '=https' --max-time 20 \
        "https://ppa.launchpadcontent.net/${ppa#ppa:}/ubuntu/dists/${UBUNTU_CODENAME}/InRelease"
}

# True when a PPA publishes packages for this server's Ubuntu release
function ppa_has_release() {
    local ppa="$1"
    [[ "$(ppa_release_status "${ppa}")" == "200" ]]
}

# True when a PPA is already one of apt's sources
function ppa_is_added() {
    grep -rqsF "/${1#ppa:}/ubuntu" /etc/apt/sources.list.d/
}

# Refresh apt's package lists, trying three times, and return non-zero when they could not be
# refreshed. A mirror that is down or partway through a sync makes apt-get update fail and keep
# its old lists; a later apt-get install then asks the mirror for files it no longer serves
# (404 Not Found). --error-on=any counts every failed download, a transient one too, as a failure.
function apt_update_with_retry() {
    local attempt attempts=3
    for (( attempt = 1; attempt <= attempts; attempt++ )); do
        apt-get update --allow-releaseinfo-change --error-on=any -y && return 0
        if [[ "${attempt}" -lt "${attempts}" ]]; then
            echo "apt-get update failed (attempt ${attempt} of ${attempts}); trying again in ${ES_APT_RETRY_SECONDS:-30} seconds." >&2
            sleep "${ES_APT_RETRY_SECONDS:-30}"
        fi
    done
    echo "Error: apt could not refresh its package lists after ${attempts} attempts. A package mirror is probably down or partway through an update; apt's errors above name it. Wait a few minutes, then try again." >&2
    return 1
}


# ----------------------------------------------------------------
# Redis's apt repository key
#
# packages.redis.io is signed with the key that has REDIS_APT_KEY_FINGERPRINT. Redis revoked the
# key it used before as compromised (migrate_redis_apt_key). A downloaded key is trusted only when
# it is this one key, so a changed download is never installed.
REDIS_APT_KEY_URL="https://packages.redis.io/keys/deb"
REDIS_APT_KEY_FINGERPRINT="7D18B3118601AE8E7164060C1DAFBC586C45B649" # nosemgrep: generic.secrets.gitleaks.generic-api-key.generic-api-key -- a public key's fingerprint, not a secret (gitleaks:allow)

# Usage: key_file_fingerprints <file>
# The fingerprint of each primary key in an OpenPGP key file (armored or binary), one a line.
# gpg runs with a temporary home, so root's own keyring is neither read nor changed.
function key_file_fingerprints() {
    local home status
    home="$(mktemp -d)" || return 1
    GNUPGHOME="${home}" gpg --batch --show-keys --with-colons -- "$1" 2> /dev/null \
        | awk -F: '$1 == "pub" { want = 1; next } want && $1 == "fpr" { print $10; want = 0 }'
    status="${PIPESTATUS[0]}"
    rm -rf "${home}"
    return "${status}"
}

# Usage: install_redis_apt_key
# Download Redis's apt key, check that the file holds that one key (REDIS_APT_KEY_FINGERPRINT),
# and put it in the keyring that redis.list names (signed-by). The keyring is replaced in one step
# (mv in its own folder), and only after the check. ES_REDIS_KEYRING overrides the keyring's path,
# and ES_REDIS_KEY_FILE gives a local key file instead of the download (for tests).
function install_redis_apt_key() {
    local keyring="${ES_REDIS_KEYRING:-/usr/share/keyrings/redis-archive-keyring.gpg}"
    local work staged status=0
    work="$(mktemp -d)" || return 1
    if [[ -n "${ES_REDIS_KEY_FILE:-}" ]]; then
        cp -- "${ES_REDIS_KEY_FILE}" "${work}/key" || status=1
    elif ! curl -fsSL --proto '=https' --max-time 60 -o "${work}/key" "${REDIS_APT_KEY_URL}"; then
        echo "Error: Could not download Redis's apt key from ${REDIS_APT_KEY_URL}." >&2
        status=1
    fi
    if [[ "${status}" -eq 0 && "$(key_file_fingerprints "${work}/key")" != "${REDIS_APT_KEY_FINGERPRINT}" ]]; then
        echo "Error: The key from ${REDIS_APT_KEY_URL} is not Redis's apt key (${REDIS_APT_KEY_FINGERPRINT}); it was not installed." >&2
        status=1
    fi
    if [[ "${status}" -eq 0 ]]; then
        if grep -q -- '-----BEGIN PGP PUBLIC KEY BLOCK-----' "${work}/key"; then
            GNUPGHOME="${work}" gpg --batch --yes --dearmor -o "${work}/keyring" "${work}/key" || status=1
        else
            cp -- "${work}/key" "${work}/keyring" || status=1
        fi
    fi
    if [[ "${status}" -eq 0 ]]; then
        mkdir -p "$(dirname "${keyring}")" \
            && staged="$(mktemp "$(dirname "${keyring}")/.redis-archive-keyring.XXXXXX")" \
            && cat "${work}/keyring" > "${staged}" \
            && chmod 644 "${staged}" \
            && mv -f "${staged}" "${keyring}" || status=1
        [[ "${status}" -eq 0 || -z "${staged:-}" ]] || rm -f "${staged}"
    fi
    rm -rf "${work}"
    return "${status}"
}


# ----------------------------------------------------------------
# Point MariaDB's apt repository to the installed series, so apt can update its patch releases
#
# MariaDB is installed from the repository of one release (.../mariadb-server/12.3.4/), so that a
# new server gets exactly MARIADB_VER. That repository never has another release. The one of the
# series (.../mariadb-server/12.3/) has its new patch releases, and no other series.
#
# The end of es.install, Update MariaDB, and every EngineScript update run this. It changes only
# an address that names a release of the installed series: with another series, an apt upgrade
# would move the server to it. apt must be able to read the new address, or the old one is put
# back. ES_APT_SOURCES_DIR overrides the folder for tests.
function use_mariadb_series_repository() {
    local sources_dir="${ES_APT_SOURCES_DIR:-/etc/apt/sources.list.d}"
    local version series file backup status=0

    version="$(dpkg-query -W -f='${Version}' mariadb-server 2> /dev/null)"
    if [[ ! "${version}" =~ ^([0-9]+:)?([0-9]+\.[0-9]+)\.[0-9]+ ]]; then
        return 0
    fi
    series="${BASH_REMATCH[2]}"

    for file in "${sources_dir}/mariadb.sources" "${sources_dir}/mariadb.list"; do
        if [[ ! -f "${file}" ]] || ! grep -qE '/mariadb-server/[0-9]+[.][0-9]+[.][0-9]+/' "${file}"; then
            continue
        fi
        if grep -oE '/mariadb-server/[0-9]+[.][0-9]+[.][0-9]+/' "${file}" | grep -qvF "/mariadb-server/${series}."; then
            echo "Error: ${file} is for another MariaDB series than the installed ${series}; it was not changed." >&2
            status=1
            continue
        fi

        # The copy is not kept beside the file: apt reads that folder
        backup="$(mktemp)" || return 1
        cp -p "${file}" "${backup}" || return 1
        sed -i -E 's#(/mariadb-server/[0-9]+[.][0-9]+)[.][0-9]+/#\1/#g' "${file}"
        if apt-get update -qq --error-on=any -o Dir::Etc::sourcelist="${file}" \
            -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0 > /dev/null; then
            echo "MariaDB's patch releases (${series}.x) now come through apt."
        else
            cp -p "${backup}" "${file}"
            echo "Error: apt could not read MariaDB's ${series} repository, so ${file} was not changed. The next EngineScript update tries again." >&2
            status=1
        fi
        rm -f "${backup}"
    done
    return "${status}"
}


# ----------------------------------------------------------------
# Enable the Ubuntu Edge archive when UBUNTU_PRO_EDGE is 1 or 2; run it after the Ubuntu Pro
# subscription is attached. Canonical's own tools set it up: the pro-edge package comes from the
# Ubuntu Pro (ESM) repositories, so apt reads those first, and pro-enable-edge writes the source.
# With 1, apt gives Edge a lower priority and installs nothing from it unless asked; with 2
# (--automatic-updates), apt upgrade and unattended upgrades install its updates too.
# A failure is reported and returns 1; the caller decides whether to carry on.
# https://discourse.ubuntu.com/t/how-to-enable-the-edge-archive/91771
function enable_ubuntu_edge() {
    local -a edge_args=()
    case "${UBUNTU_PRO_EDGE:-0}" in
        0 | "") return 0 ;;
        1) ;;
        2) edge_args=(--automatic-updates) ;;
        *)
            echo "Warning: UBUNTU_PRO_EDGE is set to \"${UBUNTU_PRO_EDGE}\", not 0, 1, or 2. The Ubuntu Edge archive was not enabled."
            return 1
            ;;
    esac
    echo "Enabling the Ubuntu Edge archive (UBUNTU_PRO_EDGE=${UBUNTU_PRO_EDGE})..."
    if ! apt_update_with_retry || ! apt-get install -qy pro-edge || ! pro-enable-edge "${edge_args[@]}"; then
        echo "Warning: The Ubuntu Edge archive could not be enabled. It needs Ubuntu Pro with ESM Infra or ESM Apps enabled (see: pro status)."
        return 1
    fi
    if [[ "${UBUNTU_PRO_EDGE}" == "2" ]]; then
        echo "✅ Ubuntu Edge archive enabled: its updates are installed automatically."
    else
        echo "✅ Ubuntu Edge archive enabled: nothing is installed from it unless you choose a package."
        echo "   To see its updates: apt list --upgradable '?origin(^Ubuntu.*Edge\$)'"
    fi
}


# ----------------------------------------------------------------
# Add each of EngineScript's PPAs that is not a source yet and now has packages for this
# release, then refresh apt's package lists once. Safe to run again.
function add_missing_ppas() {
    local ppa added=0 status attempt output
    for ppa in "${ENGINESCRIPT_PPAS[@]}"; do
        ppa_is_added "${ppa}" && continue
        status="$(ppa_release_status "${ppa}")"
        if [[ "${status}" == "404" ]]; then
            echo "${ppa} still has no packages for Ubuntu ${UBUNTU_VERSION} (${UBUNTU_CODENAME}); trying again next week."
            continue
        elif [[ "${status}" != "200" ]]; then
            echo "Warning: Could not ask Launchpad about ${ppa} (HTTP status ${status:-none}; 000 means no connection); trying again next week." >&2
            continue
        fi
        if add-apt-repository -yn "${ppa}"; then
            echo "Added ${ppa}: it now has packages for Ubuntu ${UBUNTU_VERSION}."
            added=1
        else
            echo "Warning: Could not add ${ppa}; trying again next week." >&2
        fi
    done
    if [[ "${added}" -eq 1 ]]; then
        # Another apt run (the daily update, unattended upgrades) may hold apt's lock: try for
        # three minutes before giving up
        for attempt in 1 2 3 4 5 6; do
            output="$(apt-get update -qq 2>&1)" && return 0
            [[ "${attempt}" -lt 6 ]] && sleep "${ES_APT_RETRY_SECONDS:-30}"
        done
        echo "Warning: apt's package lists were not refreshed after adding the PPA; the next apt update reads it. apt said: ${output}" >&2
    fi
    return 0
}


# ----------------------------------------------------------------
# Toggle a commented configuration directive on or off while preserving indentation
function set_commented_directive_state() {
    local file_path="$1"
    local directive_pattern="$2"
    local enable_state="${3:-0}"

    if [[ ! -f "${file_path}" ]]; then
        return 0
    fi

    if [[ "${enable_state}" == "1" ]]; then
        sed -Ei "s|^([[:space:]]*)#(${directive_pattern})(.*)$|\\1\\2\\3|" "${file_path}"
    else
        sed -Ei "s|^([[:space:]]*)(${directive_pattern})(.*)$|\\1#\\2\\3|" "${file_path}"
    fi
}


# ----------------------------------------------------------------
# Normalize legacy HTTP/3 listen directives to the current form.
# "reuseport" may appear only once per address and port, so only the default
# server keeps "quic reuseport"; every other vhost uses "listen 443 quic;".
# "multipath" (Multipath TCP) does not apply to QUIC (UDP) listeners.
function normalize_nginx_http3_listen_directives() {
    local file_path="$1"

    if [[ ! -f "${file_path}" ]]; then
        return 0
    fi

    sed -Ei \
        -e 's|^([[:space:]]*#?listen 443 default_server )(multipath )?quic reuseport;|\1quic reuseport;|' \
        -e 's|^([[:space:]]*#?listen \[::\]:443 default_server )(multipath )?quic reuseport;|\1quic reuseport;|' \
        -e 's|^([[:space:]]*#?listen 443 )(multipath )?quic reuseport;|\1quic;|' \
        -e 's|^([[:space:]]*#?listen \[::\]:443 )(multipath )?quic reuseport;|\1quic;|' \
        "${file_path}"
}


# ----------------------------------------------------------------
# Keep Nginx HTTP/3 directives aligned with INSTALL_HTTP3 across all managed configs
function sync_nginx_http3_config() {
    local http3_enabled="${INSTALL_HTTP3:-0}"
    local early_hints_protocol_gate="\$http2"
    local quic_gso_enabled=0
    local nullglob_was_set=0
    local file_path
    local site_config_files=()

    if [[ "${http3_enabled}" != "1" ]]; then
        http3_enabled=0
    else
        early_hints_protocol_gate="\$http2\$http3"
    fi

    # http3_max_concurrent_streams and http3_stream_buffer_size stay commented
    # (Nginx defaults) and are left for manual tuning.
    set_commented_directive_state "/etc/nginx/nginx.conf" "http3 on;" "${http3_enabled}"
    set_commented_directive_state "/etc/nginx/nginx.conf" "quic_bpf on;" "${http3_enabled}"
    set_commented_directive_state "/etc/nginx/nginx.conf" "quic_retry on;" "${http3_enabled}"

    if [[ "${http3_enabled}" == "1" ]] && command -v ethtool >/dev/null 2>&1 && ethtool -k eth0 2>/dev/null | grep -q "tx-gso-robust: on"; then
        quic_gso_enabled=1
    fi
    set_commented_directive_state "/etc/nginx/nginx.conf" "quic_gso on;" "${quic_gso_enabled}"

    set_commented_directive_state "/etc/nginx/globals/response-headers.conf" "add_header Alt-Svc" "${http3_enabled}"
    set_commented_directive_state "/etc/nginx/globals/response-headers.conf" "add_header x-quic" "${http3_enabled}"
    if [[ -f "/etc/nginx/globals/map-cache.conf" ]]; then
        sed -Ei "s|^([[:space:]]*navigate[[:space:]]+).*;|\\1${early_hints_protocol_gate};|" "/etc/nginx/globals/map-cache.conf"
    fi

    normalize_nginx_http3_listen_directives "/etc/nginx/admin/admin.localhost.conf"
    # No closing semicolon in the pattern: the listeners may carry rcvbuf and sndbuf
    set_commented_directive_state "/etc/nginx/admin/admin.localhost.conf" "listen 443 default_server quic reuseport" "${http3_enabled}"
    set_commented_directive_state "/etc/nginx/admin/admin.localhost.conf" "listen \[::\]:443 default_server quic reuseport" "${http3_enabled}"

    if shopt -q nullglob; then
        nullglob_was_set=1
    else
        shopt -s nullglob
    fi

    site_config_files=(
        /etc/nginx/sites-available/your-domain.conf
        /etc/nginx/sites-enabled/*.conf
        /etc/nginx/admin/admin.*.conf
    )

    if [[ "${nullglob_was_set}" == "0" ]]; then
        shopt -u nullglob
    fi

    for file_path in "${site_config_files[@]}"; do
        normalize_nginx_http3_listen_directives "${file_path}"
        set_commented_directive_state "${file_path}" "listen 443 quic;" "${http3_enabled}"
        set_commented_directive_state "${file_path}" "listen \[::\]:443 quic;" "${http3_enabled}"
    done
}


# ----------------------------------------------------------------
# Bring existing site and admin vhost files up to date with template changes.
#
# Vhost files are copied from the templates once, when a site is created, so later template
# changes never reach them on their own. Put new rules in the shared includes
# (/etc/nginx/globals) whenever possible; add a step here only when a vhost file itself must
# change. Every step must be safe to run again on an already-updated file.
# Runs on every Nginx install and update (nginx-misc.sh) and when a vhost is created.
function migrate_nginx_vhosts() {
    local nullglob_was_set=0
    local file_path
    local vhost_files=()

    if shopt -q nullglob; then
        nullglob_was_set=1
    else
        shopt -s nullglob
    fi
    vhost_files=(/etc/nginx/sites-enabled/*.conf /etc/nginx/admin/admin.*.conf)
    if [[ "${nullglob_was_set}" == "0" ]]; then
        shopt -u nullglob
    fi

    for file_path in "${vhost_files[@]}"; do
        # 2026-10: QUIC listeners. Only the default server keeps "reuseport"; no "multipath".
        normalize_nginx_http3_listen_directives "${file_path}"

        # 2026-10: admin subdomain vhosts keep their own security headers instead of merging in
        # the site-wide headers from nginx.conf (add_header_inherit merge), which would send
        # conflicting duplicates such as two X-Frame-Options values.
        if [[ "${file_path}" == /etc/nginx/admin/admin.*.conf && "${file_path}" != "/etc/nginx/admin/admin.localhost.conf" ]] \
            && ! grep -q "add_header_inherit" "${file_path}"; then
            sed -i '/^[[:space:]]*server_name admin\./a\  add_header_inherit on;' "${file_path}"
        fi

        # 2026-10: admin vhosts drop the "/services" rewrite. Nothing calls it: the control
        # panel reaches the same endpoint as /api/services/status.
        if [[ "${file_path}" == /etc/nginx/admin/admin.*.conf ]] && grep -q '^  location /services {$' "${file_path}"; then
            # Delete the comment, the block, and the blank line after the block.
            sed -i -e '/^  # Direct service endpoints (legacy support)$/d' \
                -e '/^  location \/services {$/,/^  }$/{/^  }$/!d;N;s/^  }\n//;/^$/d}' "${file_path}"
        fi

        # 2026-10: admin vhosts run only the control panel's api.php. Its other PHP files
        # (classes and controllers) answer 404 instead of running.
        if [[ "${file_path}" == /etc/nginx/admin/admin.*.conf ]] && grep -q '^  # PHP processing for control panel root$' "${file_path}"; then
            # Replace the comment and the block after it, up to the block's closing brace.
            sed -i '/^  # PHP processing for control panel root$/,/^  }$/c\
  # Control panel API: the only PHP file in the control panel that runs\
  location = /api.php {\
    include /etc/nginx/globals/php-fpm-admin.conf;\
  }\
\
  # Other PHP files in the control panel (classes and controllers that api.php\
  # loads) are not entry points: answer 404 rather than run or serve them.\
  location ~ \\.php$ {\
    return 404;\
  }' "${file_path}"
        fi

        # 2026-10: admin vhosts pass PHP through php-fpm-admin.conf (no FastCGI cache, no
        # WordPress cookie handling, no fallback to /index.php) instead of the sites' php-fpm.conf.
        # That file comes with an Nginx install or update: until then, keep (or put back)
        # php-fpm.conf, or a site created in between would make nginx -t fail.
        if [[ "${file_path}" == /etc/nginx/admin/admin.*.conf ]]; then
            if [[ -f /etc/nginx/globals/php-fpm-admin.conf ]]; then
                if grep -q 'include /etc/nginx/globals/php-fpm\.conf;' "${file_path}"; then
                    sed -i 's|include /etc/nginx/globals/php-fpm\.conf;|include /etc/nginx/globals/php-fpm-admin.conf;|' "${file_path}"
                fi
            elif grep -q 'include /etc/nginx/globals/php-fpm-admin\.conf;' "${file_path}"; then
                sed -i 's|include /etc/nginx/globals/php-fpm-admin\.conf;|include /etc/nginx/globals/php-fpm.conf;|' "${file_path}"
            fi
        fi

        # 2026-10: admin vhosts answer unknown paths with 404 instead of the dashboard page.
        # shellcheck disable=SC2016 # $uri is an Nginx variable, matched literally
        if [[ "${file_path}" == /etc/nginx/admin/admin.*.conf ]] && grep -qx '    try_files $uri $uri/ /index.html;' "${file_path}"; then
            sed -i -e '/^  # EngineScript Control Panel - Default Location (Landing Page)$/a\
  # The dashboard has no client-side routes, so an unknown path answers 404.' \
                -e 's|^    try_files \$uri \$uri/ /index\.html;$|    try_files $uri $uri/ =404;|' "${file_path}"
        fi

        # 2026-10: site vhosts log failed requests (status 400 and up) to their own log instead of
        # no access log at all. The $es_failed_request map is in nginx.conf, which only an Nginx
        # install or update replaces: until then, keep (or put back) "access_log off;", or a site
        # created in between would make nginx -t fail.
        if [[ "${file_path}" == /etc/nginx/sites-enabled/*.conf ]]; then
            local domain
            domain="$(basename "${file_path}" .conf)"
            # $es_failed_request is an Nginx variable, matched literally
            # shellcheck disable=SC2016
            if grep -q 'es_failed_request' /etc/nginx/nginx.conf 2> /dev/null; then
                if grep -qx '  access_log off;' "${file_path}"; then
                    mkdir -p "/var/log/domains/${domain}"
                    sed -i "s|^  access_log off;\$|  # Failed requests only (status 400 and up), written in batches\n  access_log /var/log/domains/${domain}/${domain}-nginx-failed.log main buffer=32k flush=5s if=\$es_failed_request;|" "${file_path}"
                fi
            elif grep -q 'if=\$es_failed_request' "${file_path}"; then
                sed -i -e '/^  # Failed requests only (status 400 and up), written in batches$/d' \
                    -e 's|^  access_log .*if=\$es_failed_request;$|  access_log off;|' "${file_path}"
            fi
        fi

        # 2026-11: OCSP stapling is off, so vhosts no longer load the certificate chain for it
        if grep -q '^  ssl_trusted_certificate ' "${file_path}"; then
            sed -i 's|^  ssl_trusted_certificate |  # Only used for OCSP stapling (disabled, see sslshared.conf)\n  #ssl_trusted_certificate |' "${file_path}"
        fi

        # 2026-11: the admin tools' PHP locations check that the script exists (try_files $uri
        # =404), so no PATH_INFO reaches PHP and fastcgi_split_path_info does nothing
        if [[ "${file_path}" == /etc/nginx/admin/admin.*.conf ]] && grep -q '^[[:space:]]*fastcgi_split_path_info ' "${file_path}"; then
            sed -i '/^[[:space:]]*fastcgi_split_path_info /d' "${file_path}"
        fi

        # 2026-12: admin vhosts log the visitor's address, and check it in "allow" and "deny"
        # rules, instead of Cloudflare's
        if [[ "${file_path}" == /etc/nginx/admin/admin.*.conf && "${file_path}" != "/etc/nginx/admin/admin.localhost.conf" ]]; then
            add_admin_vhost_real_ip "${file_path}"
        fi
    done
}

# Usage: add_admin_vhost_real_ip <admin vhost file>
# Include cloudflare.conf and real-ip.conf below server_name, as in admin.your-domain.conf. A file
# that already includes either one is left alone.
function add_admin_vhost_real_ip() {
    local file_path="$1" globals="${ES_NGINX_GLOBALS:-/etc/nginx/globals}"
    [[ -f "${globals}/cloudflare.conf" && -f "${globals}/real-ip.conf" ]] || return 0
    grep -qE '^[[:space:]]*include /etc/nginx/globals/(cloudflare|real-ip)\.conf;' "${file_path}" && return 0
    sed -i '/^[[:space:]]*server_name admin\./a\
\
  # The visitor'"'"'s address instead of Cloudflare'"'"'s, for the logs and the IP access control below\
  include /etc/nginx/globals/cloudflare.conf;\
  include /etc/nginx/globals/real-ip.conf;' "${file_path}"
}


# ----------------------------------------------------------------
# Redis database numbers and key prefixes of the sites
#
# Each site uses its own Redis database (WP_REDIS_DATABASE in its wp-config.php), so the Redis
# Object Cache plugin's "flush cache" (FLUSHDB) empties only that site's cache. "databases" in
# redis.conf sets how many exist (128; each costs about 6 KB). A new site gets the lowest number
# no other site uses, so removing a site frees its number.
#
# Each site also has its own key prefix (WP_REDIS_PREFIX), so two sites that do end up on one
# database still never mix up their caches: with the same database, prefix, and table prefix,
# one site gets the other's options, and visitors are redirected to the other domain. Staging
# copies are sites here too. ES_REDIS_CONF and ES_SITES_ROOT override the paths (for tests).
# shellcheck disable=SC2034  # also read by migrate_redis_databases (enginescript-upgrades.sh)
REDIS_MIN_DATABASES=128

# Print the number of databases redis.conf sets
function get_redis_database_count() {
    awk '$1 == "databases" {print $2; exit}' "${ES_REDIS_CONF:-/etc/redis/redis.conf}"
}

# True when a wp-config.php defines the constant (a commented-out line does not count)
# Usage: wp_config_defines <wp-config.php> <constant>
function wp_config_defines() {
    grep -q "^[[:space:]]*define([[:space:]]*['\"]$2['\"]" "$1"
}

# Print the Redis database number a site uses: the one its wp-config.php sets, or 0, the Redis
# Object Cache plugin's default, when it sets none. Prints nothing for a value that is not a
# plain number.
function get_site_redis_database() {
    if ! wp_config_defines "$1" WP_REDIS_DATABASE; then
        echo 0
        return 0
    fi
    sed -n "s/^[[:space:]]*define([[:space:]]*['\"]WP_REDIS_DATABASE['\"][[:space:]]*,[[:space:]]*['\"]\{0,1\}\([0-9]\{1,\}\)['\"]\{0,1\}[[:space:]]*).*/\1/p" "$1" | head -n 1
}

# Print the Redis key prefix a wp-config.php sets (nothing when it sets none)
function get_site_redis_prefix() {
    sed -n "s/^[[:space:]]*define([[:space:]]*['\"]WP_REDIS_PREFIX['\"][[:space:]]*,[[:space:]]*['\"]\([^'\"]*\)['\"].*/\1/p" "$1" | head -n 1
}

# Set a constant to a plain value in a site's wp-config.php: the value is replaced, or the line is
# added above the one that loads WordPress when the file does not define the constant. A site's
# own wp-config.php is edited as www-data (sed_in_place), a draft as root. The caller reads the
# value back to check it.
# Usage: set_site_redis_constant <wp-config.php> <constant> <number, or 'string' with its quotes>
function set_site_redis_constant() {
    if wp_config_defines "$1" "$2"; then
        sed_in_place "$1" "s/^\([[:space:]]*define([[:space:]]*['\"]$2['\"][[:space:]]*,[[:space:]]*\)\([0-9]\{1,\}\|'[^']*'\|\"[^\"]*\"\)/\1$3/"
    else
        sed_in_place "$1" "0,/^[[:space:]]*require.*wp-settings\.php/s/^[[:space:]]*require.*wp-settings\.php/define( '$2', $3 );\n&/"
    fi
}

# Print "<number> <wp-config.php>" for every site
function list_site_redis_databases() {
    local wp_config number
    for wp_config in "${ES_SITES_ROOT:-/var/www/sites}"/*/html/wp-config.php; do
        [[ -f "${wp_config}" ]] || continue
        number="$(get_site_redis_database "${wp_config}")"
        if [[ -n "${number}" ]]; then
            echo "${number} ${wp_config}"
        fi
    done
}

# Set "databases" in redis.conf and restart Redis (which empties every site's object cache:
# the setting cannot change while Redis runs)
function set_redis_database_count() {
    sed -i "s/^databases[[:space:]]\{1,\}[0-9]\{1,\}[[:space:]]*$/databases $1/" "${ES_REDIS_CONF:-/etc/redis/redis.conf}"
    restart_service "redis-server"
}

# Give a site (its wp-config.php) the lowest Redis database number that no other site uses. When
# every number is taken, the number of databases is doubled.
function assign_site_redis_database() {
    local wp_config="$1" count number site_config
    local -A taken=()

    count="$(get_redis_database_count)"
    if [[ ! "${count}" =~ ^[0-9]+$ ]]; then
        echo "Error: No 'databases' setting in ${ES_REDIS_CONF:-/etc/redis/redis.conf}; the site keeps its Redis database number." >&2
        return 1
    fi

    while read -r number site_config; do
        if [[ "${site_config}" != "${wp_config}" ]]; then
            taken["${number}"]=1
        fi
    done < <(list_site_redis_databases)

    for ((number = 0; number < count; number++)); do
        [[ -z "${taken[${number}]:-}" ]] && break
    done
    if (( number >= count )); then
        echo "All ${count} Redis databases are in use. Raising the number of databases to $((count * 2)); Redis restarts, which empties every site's object cache."
        set_redis_database_count $((count * 2))
    fi

    set_site_redis_constant "${wp_config}" WP_REDIS_DATABASE "${number}"
    if [[ "$(get_site_redis_database "${wp_config}")" != "${number}" ]]; then
        echo "Error: Could not set WP_REDIS_DATABASE in ${wp_config}." >&2
        return 1
    fi
    echo "Redis database ${number}: ${wp_config}"
}

# True when another site uses the Redis key prefix
# Usage: redis_prefix_in_use <prefix> <wp-config.php of the site that wants it>
function redis_prefix_in_use() {
    local wp_config
    for wp_config in "${ES_SITES_ROOT:-/var/www/sites}"/*/html/wp-config.php; do
        [[ -f "${wp_config}" && "${wp_config}" != "$2" ]] || continue
        if [[ "$(get_site_redis_prefix "${wp_config}")" == "$1" ]]; then
            return 0
        fi
    done
    return 1
}

# Print a Redis key prefix for a site that no other site uses: made from its domain, or a random
# one when another site has that already
# Usage: new_site_redis_prefix <domain> <wp-config.php>
function new_site_redis_prefix() {
    local prefix random
    prefix="es_$(printf '%s' "$1" | sha256sum | cut -c1-12)"
    while redis_prefix_in_use "${prefix}" "$2"; do
        random="$(es_random 12)" || return 1
        prefix="es_${random}"
    done
    echo "${prefix}"
}

# Print "<database number> <start of the site's key names>" for a site: Redis Object Cache names
# keys "<WP_REDIS_PREFIX><table prefix without _-:$ at its ends>:<group>:<key>". Prints nothing
# when wp-config.php has no usable values.
# Usage: get_site_redis_keys <wp-config.php>
function get_site_redis_keys() {
    local wp_config="$1" number salt table_prefix

    number="$(get_site_redis_database "${wp_config}")"
    salt="$(get_site_redis_prefix "${wp_config}")"
    table_prefix="$(sed -n "s/^[[:space:]]*\$table_prefix[[:space:]]*=[[:space:]]*['\"]\([^'\"]*\)['\"].*/\1/p" "${wp_config}" | head -n 1)"
    table_prefix="$(sed -e 's/^[-_:$]*//' -e 's/[-_:$]*$//' <<< "${table_prefix}")"
    if [[ ! "${number}" =~ ^[0-9]+$ || ! "${salt}" =~ ^[A-Za-z0-9_.-]+$ || ! "${table_prefix}" =~ ^[A-Za-z0-9_]*$ ]]; then
        return 0
    fi
    echo "${number} ${salt}${table_prefix}:"
}

# Delete the keys whose names start with the given text from one Redis database
# Usage: delete_redis_keys <database number> <start of the key names>
function delete_redis_keys() {
    local -a cli=(redis-cli -s /run/redis/redis-server.sock -n "$1")
    "${cli[@]}" --scan --pattern "$2*" | xargs -r -n 500 "${cli[@]}" UNLINK > /dev/null
}

# Delete one site's keys from Redis, for a site being removed, without restarting Redis or
# touching other sites' caches. The key names start with the site's own prefix, so the match is
# exact even where two sites still share a database number.
function flush_site_redis_cache() {
    local wp_config="$1" number key_start

    [[ -f "${wp_config}" ]] || return 0
    read -r number key_start < <(get_site_redis_keys "${wp_config}") || true
    if [[ -z "${key_start}" ]]; then
        echo "No usable Redis database or key prefix in ${wp_config}; nothing deleted from Redis."
        return 0
    fi
    delete_redis_keys "${number}" "${key_start}"
    echo "Deleted the site's Redis keys (${key_start}*) from database ${number}."
}


# ----------------------------------------------------------------
# Resolve the backup settings
#
# The install options set BACKUP_DATABASE_FREQUENCY (off | hourly | daily),
# BACKUP_FILES_FREQUENCY (off | daily | weekly), BACKUP_CONFIG_FREQUENCY (off | daily), their
# retention, and the Amazon S3 settings. Options files written before these settings existed
# keep working: their per-type switches (HOURLY_LOCAL_DATABASE_BACKUP,
# DAILY_LOCAL_DATABASE_BACKUP, WEEKLY_LOCAL_WPCONTENT_BACKUP, INSTALL_S3_BACKUP and the S3
# switches) are translated here. Invalid values fall back to the defaults with a warning.
function resolve_backup_settings() {
    if [[ -z "${BACKUP_DATABASE_FREQUENCY:-}" ]]; then
        if [[ "${HOURLY_LOCAL_DATABASE_BACKUP:-0}" == "1" ]]; then
            BACKUP_DATABASE_FREQUENCY="hourly"
        elif [[ "${DAILY_LOCAL_DATABASE_BACKUP:-0}" == "1" ]]; then
            BACKUP_DATABASE_FREQUENCY="daily"
        else
            BACKUP_DATABASE_FREQUENCY="off"
        fi
    fi
    if [[ -z "${BACKUP_FILES_FREQUENCY:-}" ]]; then
        if [[ "${WEEKLY_LOCAL_WPCONTENT_BACKUP:-0}" == "1" ]]; then
            BACKUP_FILES_FREQUENCY="weekly"
        else
            BACKUP_FILES_FREQUENCY="off"
        fi
    fi
    BACKUP_CONFIG_FREQUENCY="${BACKUP_CONFIG_FREQUENCY:-daily}"
    if [[ -z "${BACKUP_S3:-}" ]]; then
        BACKUP_S3=0
        if [[ "${INSTALL_S3_BACKUP:-0}" == "1" ]] && [[ "${DAILY_S3_DATABASE_BACKUP:-0}" == "1" \
            || "${HOURLY_S3_DATABASE_BACKUP:-0}" == "1" || "${WEEKLY_S3_WPCONTENT_BACKUP:-0}" == "1" ]]; then
            BACKUP_S3=1
        fi
    fi
    BACKUP_S3_INCLUDE_CONFIG="${BACKUP_S3_INCLUDE_CONFIG:-0}"
    # Empty: EngineScript never deletes anything from S3
    BACKUP_S3_KEEP_DAYS="${BACKUP_S3_KEEP_DAYS:-}"

    case "${BACKUP_DATABASE_FREQUENCY}" in off|hourly|daily) ;; *)
        echo "Warning: BACKUP_DATABASE_FREQUENCY='${BACKUP_DATABASE_FREQUENCY}' is not off, hourly, or daily; using daily." >&2
        BACKUP_DATABASE_FREQUENCY="daily" ;; esac
    case "${BACKUP_FILES_FREQUENCY}" in off|daily|weekly) ;; *)
        echo "Warning: BACKUP_FILES_FREQUENCY='${BACKUP_FILES_FREQUENCY}' is not off, daily, or weekly; using weekly." >&2
        BACKUP_FILES_FREQUENCY="weekly" ;; esac
    case "${BACKUP_CONFIG_FREQUENCY}" in off|daily) ;; *)
        echo "Warning: BACKUP_CONFIG_FREQUENCY='${BACKUP_CONFIG_FREQUENCY}' is not off or daily; using daily." >&2
        BACKUP_CONFIG_FREQUENCY="daily" ;; esac
    [[ "${BACKUP_S3}" == "1" ]] || BACKUP_S3=0
    [[ "${BACKUP_S3_INCLUDE_CONFIG}" == "1" ]] || BACKUP_S3_INCLUDE_CONFIG=0

    local setting default
    for setting in BACKUP_DATABASE_KEEP_DAYS:30 BACKUP_FILES_KEEP_COPIES:4 BACKUP_CONFIG_KEEP_DAYS:30; do
        default="${setting#*:}"
        setting="${setting%%:*}"
        if [[ -z "${!setting:-}" ]]; then
            printf -v "${setting}" '%s' "${default}"
        elif [[ ! "${!setting}" =~ ^[1-9][0-9]*$ ]]; then
            echo "Warning: ${setting}='${!setting}' is not a whole number above 0; using ${default}." >&2
            printf -v "${setting}" '%s' "${default}"
        fi
    done
    if [[ -n "${BACKUP_S3_KEEP_DAYS}" && ! "${BACKUP_S3_KEEP_DAYS}" =~ ^[1-9][0-9]*$ ]]; then
        echo "Warning: BACKUP_S3_KEEP_DAYS='${BACKUP_S3_KEEP_DAYS}' is not a whole number above 0; S3 backups are not deleted." >&2
        BACKUP_S3_KEEP_DAYS=""
    fi
}


# ----------------------------------------------------------------
# Print the cron jobs EngineScript schedules, one per line, for the current install options
#
# Jobs run through run-job.sh, which logs them to /var/log/EngineScript. Two do not: the backup
# scheduler logs for itself, and the API cache sweep runs every minute with nothing to report.
function enginescript_cron_jobs() {
    local scripts="/usr/local/bin/enginescript/scripts"
    local run="bash ${scripts}/functions/cron/run-job.sh"

    # Tool updates, permissions, security scans, and the EngineScript update, in that order
    echo "52 5 * * * ${run} functions/cron/daily-maintenance.sh"

    # Weekly checks, such as PPAs that had no packages for this Ubuntu release at install time
    echo "22 4 * * 1 ${run} functions/cron/weekly-maintenance.sh"

    # WordPress Maintenance
    echo "*/15 * * * * ${run} functions/cron/wp-cron.sh"

    # Backup Tasks: one job every hour; enginescript-backup.sh reads the BACKUP_* frequencies
    echo "5 * * * * cd ${scripts}/functions/backup; bash enginescript-backup.sh scheduled >/dev/null 2>&1"

    # System Maintenance
    echo "7 * * * * ${run} functions/cron/cleanup-cron.sh"

    if [[ "${AUTOMATIC_LOSSLESS_IMAGE_OPTIMIZATION}" == "1" ]]; then
        echo "37 5 * * 0 ${run} functions/cron/optimize-images.sh"
    fi

    # Configuration Backups
    echo "47 6 * * * ${run} functions/backup/nginx-backup.sh"
    echo "48 6 * * * ${run} functions/backup/php-backup.sh"

    # Cloudflare Updates
    echo "49 5 1 * * ${run} install/nginx/nginx-cloudflare-origin-cert.sh"
    echo "50 5 1 * * ${run} install/nginx/nginx-cloudflare-ip-updater.sh"
    echo "51 5 1 * * ${run} functions/cron/ufw-cloudflare-cron.sh"
}


# ----------------------------------------------------------------
# Make root's crontab match enginescript_cron_jobs
#
# Every active line that runs something under /usr/local/bin/enginescript is EngineScript's and
# is replaced, so a job that was removed, renamed, or turned off in the install options leaves
# existing servers too. Other lines, such as acme.sh's, are kept. Safe to run again.
function install_enginescript_cron() {
    local current kept new

    current="$(crontab -l 2> /dev/null)" || current=""
    kept="$(grep -vE '^[^#]*/usr/local/bin/enginescript/' <<< "${current}" | sed '/^$/d')"
    new="$(enginescript_cron_jobs)"
    if [[ -n "${kept}" ]]; then
        new="${kept}"$'\n'"${new}"
    fi
    if [[ "${new}" == "${current}" ]]; then
        return 0
    fi
    echo "Updating EngineScript's cron jobs..."
    printf '%s\n' "${new}" | crontab -
}


# ----------------------------------------------------------------
# Install the logrotate rule for scheduled jobs' logs
function install_enginescript_logrotate() {
    cp -f /usr/local/bin/enginescript/config/etc/logrotate.d/enginescript /etc/logrotate.d/enginescript || return 1
    chmod 644 /etc/logrotate.d/enginescript || return 1
    # Older versions rotated an OPcache log that PHP no longer writes
    rm -f /etc/logrotate.d/opcache
}


# ----------------------------------------------------------------
# Turn off systemd's terminal context codes at the shell prompt (OSC 3008, Ubuntu 26.04). Its
# profile.d script marks every prompt and command for terminals that show such context; SSH
# clients that do not know the codes print them as text before every prompt. Nothing on the
# server reads them. This is the opt-out systemd's script documents: its link in /etc/profile.d
# goes, and a /dev/null override in /etc/tmpfiles.d stops systemd-tmpfiles from creating the link
# again at boot. Only systemd's link is removed (a symlink); without one (Ubuntu 24.04, or turned
# off already), nothing changes. To turn the codes back on:
#   rm /etc/tmpfiles.d/20-systemd-osc-context.conf && systemd-tmpfiles --create
# ES_ETC_DIR overrides /etc for tests.
function disable_systemd_osc_context() {
    local etc="${ES_ETC_DIR:-/etc}"
    local link="${etc}/profile.d/80-systemd-osc-context.sh"
    local override="${etc}/tmpfiles.d/20-systemd-osc-context.conf"
    [[ -h "${link}" ]] || return 0
    rm -f "${link}" || return 1
    if [[ ! -e "${override}" && ! -h "${override}" ]]; then
        mkdir -p "${etc}/tmpfiles.d" && ln -s /dev/null "${override}" || return 1
    fi
    echo "Shell prompt: systemd's terminal context codes turned off (new logins)."
}


# ----------------------------------------------------------------
# Cap the systemd journal (config/etc/systemd/journald.conf.d/enginescript.conf); journald shrinks
# it to the cap when it restarts. journald restarts only when the server's copy of the file
# differs, so a settings sync that changes nothing leaves it running.
function install_enginescript_journald() {
    local source="/usr/local/bin/enginescript/config/etc/systemd/journald.conf.d/enginescript.conf"
    local target="/etc/systemd/journald.conf.d/enginescript.conf"

    install -d -m 755 /etc/systemd/journald.conf.d
    if cmp -s "${source}" "${target}"; then
        return 0
    fi
    cp -f "${source}" "${target}" && chmod 644 "${target}" && systemctl restart systemd-journald
}


# ----------------------------------------------------------------
# fail2ban's settings (SSH jail, and how long it remembers past bans), when fail2ban is installed.
# fail2ban restarts only when one of its two files on the server differs.
function install_enginescript_fail2ban_config() {
    local source_dir="/usr/local/bin/enginescript/config/etc/fail2ban"
    local config changed=0

    [[ -d /etc/fail2ban ]] || return 0
    install -d -m 755 /etc/fail2ban/jail.d /etc/fail2ban/fail2ban.d
    for config in jail.d/enginescript.conf fail2ban.d/enginescript.conf; do
        if cmp -s "${source_dir}/${config}" "/etc/fail2ban/${config}"; then
            continue
        fi
        cp -f "${source_dir}/${config}" "/etc/fail2ban/${config}" && chmod 644 "/etc/fail2ban/${config}" || return 1
        changed=1
    done
    if [[ "${changed}" -eq 1 ]] && systemctl is-active --quiet fail2ban; then
        systemctl restart fail2ban
    fi
}


# ----------------------------------------------------------------
# The login message (config/etc/update-motd.d/99-enginescript)
function install_enginescript_motd() {
    cp -f /usr/local/bin/enginescript/config/etc/update-motd.d/99-enginescript /etc/update-motd.d/99-enginescript || return 1
    chown root:root /etc/update-motd.d/99-enginescript
    chmod 755 /etc/update-motd.d/99-enginescript
}


# ----------------------------------------------------------------
# Install EngineScript's kernel settings and apply them
#
# Installs config/etc/sysctl.d/60-enginescript.conf (root-only writable) and the kernel TLS
# module (Nginx uses kTLS), then applies all sysctl files. Settings removed from the file in
# October 2026 keep their old value until the next reboot, so the ones with fixed defaults that
# mattered are reset now: the local port range (1024 - 65535 let outgoing connections take
# MariaDB's and Redis's ports), the Unix datagram queue (50 cut systemd's 512), the IP fragment
# limits (a 2018 workaround), ECN, and the default socket buffers. The others (file-max,
# nr_open, inotify, the network budget) return to their defaults at the next reboot.
function install_enginescript_sysctl() {
    local conf=/etc/sysctl.d/60-enginescript.conf
    cp -f /usr/local/bin/enginescript/config/etc/sysctl.d/60-enginescript.conf "${conf}" || return 1
    chown root:root "${conf}"
    chmod 644 "${conf}"

    # The kernel TLS module is all Nginx's kTLS needs: OpenSSL does the handshake in Nginx and
    # passes the keys to it. (ktls-utils' tlshd does handshakes for in-kernel users, not Nginx.)
    echo tls > /etc/modules-load.d/tls.conf
    modprobe tls 2> /dev/null || true

    keep_ufw_log_martians

    sysctl -w net.ipv4.ip_local_port_range="32768 60999" > /dev/null 2>&1
    sysctl -w net.unix.max_dgram_qlen=512 > /dev/null 2>&1
    sysctl -w net.ipv4.ipfrag_high_thresh=4194304 net.ipv4.ipfrag_low_thresh=3145728 > /dev/null 2>&1
    sysctl -w net.ipv6.ip6frag_high_thresh=4194304 net.ipv6.ip6frag_low_thresh=3145728 > /dev/null 2>&1
    sysctl -w net.ipv4.tcp_ecn=2 > /dev/null 2>&1
    sysctl -w net.core.rmem_default=212992 net.core.wmem_default=212992 > /dev/null 2>&1

    sysctl --system > /dev/null 2>> "${ES_STEP_ERROR_LOG}" || true
}

# Install and start network-queue.service, which gives the kernel's default queue (fq, set in
# 60-enginescript.conf) to network cards that started before the setting was applied. Call it after
# install_enginescript_sysctl. A card that refuses the queue keeps working with the one it has, so
# that is only a warning.
function install_enginescript_network_queue() {
    local unit=/etc/systemd/system/network-queue.service
    cp -f /usr/local/bin/enginescript/config/etc/systemd/system/network-queue.service "${unit}" || return 1
    chown root:root "${unit}"
    chmod 644 "${unit}"
    systemctl daemon-reload || return 1
    systemctl enable --quiet network-queue || return 1
    systemctl restart network-queue || echo "Warning: the network queue could not be set. See: journalctl -u network-queue" >&2
}

# UFW applies its own sysctl file whenever it starts or reloads, and that file turns log_martians
# off. Turn it on there too, as in 60-enginescript.conf. ES_UFW_SYSCTL overrides the file (for tests).
function keep_ufw_log_martians() {
    local ufw_conf="${ES_UFW_SYSCTL:-/etc/ufw/sysctl.conf}"
    [[ -f "${ufw_conf}" ]] || return 0
    sed -i -E 's#^(net/ipv4/conf/(all|default)/log_martians)=0$#\1=1#' "${ufw_conf}"
}


# ----------------------------------------------------------------
# Check if all required EngineScript installation steps are completed
# Returns 0 if all installation steps are marked complete, returns 1 if incomplete
function check_installation_completion() {
    local install_log="${ENGINESCRIPT_INSTALL_STATE_FILE:-/etc/enginescript/install-state.conf}"
    local install_options="${ENGINESCRIPT_INSTALL_OPTIONS_FILE:-/home/EngineScript/enginescript-install-options.txt}"
    local missing_steps=()
    local install_log_found="false"
    local quiet_mode="${1:-false}"  # Optional parameter to suppress success output
    local wp_cli_bin="${ENGINESCRIPT_WP_CLI_BIN:-/usr/local/bin/wp}"
    local admin_control_panel_path="${ENGINESCRIPT_ADMIN_CONTROL_PANEL_PATH:-/var/www/admin/control-panel/index.html}"
    local phpmyadmin_path="${ENGINESCRIPT_PHPMYADMIN_PATH:-/var/www/admin/tools/phpmyadmin/config.inc.php}"

    if [[ -f "$install_options" ]]; then
        # shellcheck disable=SC1090
        source "$install_options" 2>/dev/null || true
    fi

    initialize_install_state_file

    # Keep this in the same order as the run_install_step calls in enginescript-install.sh.
    local installation_steps=(
        "REPOS|Install Repositories"
        "REMOVES|Remove Preinstalled Software"
        "BLOCK|Block Unwanted Packages"
        "UBUNTU_PRO|Ubuntu Pro Setup"
        "DEPENDS|Install Dependencies"
        "CRON|Cron"
        "ACME|ACME.sh"
        "GCC|GCC"
        "SWAP|Swap"
        "KERNEL_TWEAKS|Kernel Tweaks"
        "THP|Transparent Huge Pages"
        "SFL|Raising System File Limits"
        "NTP|NTP"
    )

    if [[ "${INSTALL_DIGITALOCEAN_REMOTE_CONSOLE:-0}" = "1" ]]; then
        installation_steps+=("DO_CONSOLE|DigitalOcean Agents")
    fi

    installation_steps+=(
        "UFW|UFW"
        "MARIADB|MariaDB"
        "PHP|PHP"
        "REDIS|Redis"
        "NGINX|Nginx"
    )

    if [[ "${INSTALL_PHPMYADMIN:-0}" = "1" ]]; then
        installation_steps+=("PHPMYADMIN|phpMyAdmin")
    fi

    installation_steps+=(
        "ADMIN_CONTROL_PANEL|Admin Control Panel"
        "WP_CLI|WP-CLI"
        "TOOLS|Tools"
    )

    # The flags are read as data (load_install_state), never sourced. Without a file, every
    # step is incomplete.
    if load_install_state; then
        install_log_found="true"
    fi

    # Backfill older installs where WP-CLI was completed as part of TOOLS.
    if [[ "${WP_CLI:-0}" != "1" ]] && [[ "${TOOLS:-0}" = "1" ]] && [[ -x "${wp_cli_bin}" ]]; then
        set_install_state "WP_CLI" "1"
        WP_CLI=1
    fi

    # Backfill older installs where frontend/admin tools were completed as part of TOOLS.
    if [[ "${ADMIN_CONTROL_PANEL:-0}" != "1" ]] && [[ "${TOOLS:-0}" = "1" ]] && [[ -f "${admin_control_panel_path}" ]]; then
        set_install_state "ADMIN_CONTROL_PANEL" "1"
        ADMIN_CONTROL_PANEL=1
    fi

    if [[ "${PHPMYADMIN:-0}" != "1" ]] && [[ "${TOOLS:-0}" = "1" ]] && [[ "${INSTALL_PHPMYADMIN:-0}" = "1" ]] && [[ -f "${phpmyadmin_path}" ]]; then
        set_install_state "PHPMYADMIN" "1"
        PHPMYADMIN=1
    fi

    # Check each installation step for its completion marker.
    local step_definition
    for step_definition in "${installation_steps[@]}"; do
        local var_name="${step_definition%%|*}"
        local step_name="${step_definition#*|}"
        local var_value="${!var_name:-0}"

        if [[ "$install_log_found" != "true" || "$var_value" != "1" ]]; then
            missing_steps+=("${var_name}|${step_name}")
        fi
    done

    # Return results based on mode
    if [[ ${#missing_steps[@]} -eq 0 ]]; then
        if [[ "$quiet_mode" != "true" ]]; then
            echo "✅ SUCCESS: All EngineScript installation steps are marked complete."
        fi
        return 0
    else
        if [[ "$install_log_found" != "true" ]]; then
            echo "ERROR: Installation log not found at $install_log"
            echo "This indicates EngineScript installation was never started or completed."
        else
            echo "❌ ERROR: EngineScript installation is incomplete."
        fi

        echo "❌ The following installation steps are not marked complete:"
        echo ""
        for step_definition in "${missing_steps[@]}"; do
            local var_name="${step_definition%%|*}"
            local step_name="${step_definition#*|}"
            echo "   - ${var_name}: ${step_name}"
        done
        echo ""

        if [[ "$quiet_mode" != "true" ]]; then
            echo "RESOLUTION:"
            echo "1. Run the full EngineScript installation script to complete setup"
            echo "2. Check /var/log/EngineScript/install-error-log.log for specific errors"
            echo "3. Use 'es.debug' command to generate a complete diagnostic report"
            echo ""
        fi
        return 1
    fi
}


# ----------------------------------------------------------------
# Verify installation completion with error handling for scripts that require it
function verify_installation_completion() {
    local script_name="${1:-Unknown script}"
    
    echo "============================================================="
    echo "Verifying EngineScript Installation Completion..."
    echo "============================================================="
    
    if check_installation_completion; then
        echo "✅ Installation verification passed. Proceeding with $script_name..."
        echo ""
        # The steps this script starts (one-time upgrades, settings sync) skip their own check
        export ES_INSTALL_VERIFIED=1
        return 0
    else
        echo ""
        echo "$script_name cannot proceed until all components are properly installed."
        exit 1
    fi
}


# ----------------------------------------------------------------
# Stop unless EngineScript is fully installed, for the steps es.update runs after its own
# verification (verify_installation_completion sets ES_INSTALL_VERIFIED). Run on their own, they
# check quietly: only the missing steps are printed.
# Usage: require_installation_complete "<script name>"
function require_installation_complete() {
    if [[ "${ES_INSTALL_VERIFIED:-0}" == "1" ]]; then
        return 0
    fi
    if ! check_installation_completion "true"; then
        echo "${1:-This script} cannot proceed until all components are properly installed (run es.install)." >&2
        exit 1
    fi
}


# ----------------------------------------------------------------
# Detect server location and hosting provider via ipinfo.io
# Logs results to /var/log/EngineScript/server-location.log
# Sets SERVER_ASN_ORG global variable for provider detection
# Always uses IPv4 with 5-second timeouts
function detect_server_location() {
    local log_file="/var/log/EngineScript/server-location.log"
    # -f: an error answer (a rate limit, for one) counts as no answer, not as location data
    local -a curl_opts=(
        -4sf
        --max-time
        5
        --connect-timeout
        5
    )

    echo -e "${BOLD}Server Location Info:${NORMAL}"

    # Fetch geo data (city, region, country, timezone)
    local geo_data geo_fields="" shown_fields=""
    geo_data=$(curl "${curl_opts[@]}" https://ipinfo.io/geo 2>/dev/null)

    # ipinfo.io sends the JSON either on one line or one field per line, so the "key": "value"
    # pairs are picked out of it rather than read line by line (a one-line answer used to be
    # dropped whole, as its line contained "ip:"). Each pair becomes "key: value".
    if [[ -n "${geo_data}" ]]; then
        geo_fields="$(grep -oE '"[a-z_]+"[[:space:]]*:[[:space:]]*"[^"]*"' <<< "${geo_data}" \
            | sed -E 's/^"([a-z_]+)"[[:space:]]*:[[:space:]]*"(.*)"$/\1: \2/' \
            | grep -v '^readme: ' || true)"
        shown_fields="$(grep -E '^(city|region|country|timezone): ' <<< "${geo_fields}" || true)"
    fi

    if [[ -n "${shown_fields}" ]]; then
        local -a shown_lines=()
        mapfile -t shown_lines <<< "${shown_fields}"
        printf '  %s\n' "${shown_lines[@]}"
    else
        echo "  Unable to retrieve server location (no answer from ipinfo.io)"
    fi

    # Fetch ASN/organization info
    SERVER_ASN_ORG=$(curl "${curl_opts[@]}" https://ipinfo.io/org 2>/dev/null)

    if [[ -n "${SERVER_ASN_ORG}" ]]; then
        echo "  ASN: ${SERVER_ASN_ORG}"
    else
        SERVER_ASN_ORG=""
        echo "  ASN: Unable to retrieve"
    fi

    # Log results
    {
        echo "# EngineScript Server Location - Detected at install time"
        echo "# Date: $(date '+%Y-%m-%d %H:%M:%S')"
        echo ""
        if [[ -n "${geo_fields}" ]]; then
            echo "${geo_fields}"
        fi
        echo "ASN: ${SERVER_ASN_ORG:-Unknown}"
    } > "${log_file}" 2>/dev/null || true

    echo ""
}


# ----------------------------------------------------------------
# Auto-detect DigitalOcean hosting and enable DO features
# Must be called after detect_server_location() sets SERVER_ASN_ORG
# Updates install options file and in-memory variables when DO is detected
function auto_detect_digitalocean() {
    local options_file="/home/EngineScript/enginescript-install-options.txt"

    # Check if ASN contains DIGITALOCEAN (case-insensitive)
    if [[ "${SERVER_ASN_ORG,,}" == *"digitalocean"* ]]; then
        echo -e "${BOLD}✅ DigitalOcean hosting detected${NORMAL} (${SERVER_ASN_ORG})"
        echo "   Enabling DigitalOcean agents automatically..."
        echo ""

        # Enable Remote Console if currently disabled
        if [[ "${INSTALL_DIGITALOCEAN_REMOTE_CONSOLE}" != "1" ]]; then
            sed -i 's/^INSTALL_DIGITALOCEAN_REMOTE_CONSOLE=0/INSTALL_DIGITALOCEAN_REMOTE_CONSOLE=1/' "${options_file}"
            INSTALL_DIGITALOCEAN_REMOTE_CONSOLE=1
            echo "   → INSTALL_DIGITALOCEAN_REMOTE_CONSOLE = 1 (auto-enabled)"
        else
            echo "   → INSTALL_DIGITALOCEAN_REMOTE_CONSOLE = 1 (already enabled)"
        fi

        # Enable Metrics Agent if currently disabled
        if [[ "${INSTALL_DIGITALOCEAN_METRICS_AGENT}" != "1" ]]; then
            sed -i 's/^INSTALL_DIGITALOCEAN_METRICS_AGENT=0/INSTALL_DIGITALOCEAN_METRICS_AGENT=1/' "${options_file}"
            INSTALL_DIGITALOCEAN_METRICS_AGENT=1
            echo "   → INSTALL_DIGITALOCEAN_METRICS_AGENT = 1 (auto-enabled)"
        else
            echo "   → INSTALL_DIGITALOCEAN_METRICS_AGENT = 1 (already enabled)"
        fi

        echo ""
    fi
}


# ----------------------------------------------------------------
# Read total memory (MB) from /proc/meminfo
function read_total_memory_mb() {
    awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo ""
}


# ----------------------------------------------------------------
# Read CPU thread count
function read_cpu_count() {
    nproc --all 2>/dev/null || echo ""
}


# ----------------------------------------------------------------
# Validate total memory is readable and numeric; assign to output variable
# Usage: require_total_memory_readable "OUTPUT_VAR"
function require_total_memory_readable() {
    local output_var="${1:-MEMORY_TOTAL_MB}"
    local memory_total_mb

    memory_total_mb="$(read_total_memory_mb)"
    if ! [[ "${memory_total_mb}" =~ ^[0-9]+$ ]] || [[ "${memory_total_mb}" -le 0 ]]; then
        echo "Error: Unable to determine total memory from /proc/meminfo; cannot continue." >&2
        exit 1
    fi

    printf -v "${output_var}" '%s' "${memory_total_mb}"
}


# ----------------------------------------------------------------
# Validate CPU count is readable and numeric; assign to output variable
# Usage: require_cpu_count_readable "OUTPUT_VAR"
function require_cpu_count_readable() {
    local output_var="${1:-CPU_COUNT}"
    local cpu_count

    cpu_count="$(read_cpu_count)"
    if ! [[ "${cpu_count}" =~ ^[0-9]+$ ]] || [[ "${cpu_count}" -le 0 ]]; then
        echo "Error: Unable to determine CPU count via nproc; cannot continue." >&2
        exit 1
    fi

    printf -v "${output_var}" '%s' "${cpu_count}"
}


# ----------------------------------------------------------------
# Validate both total memory and CPU count and assign to caller variables
# Usage: require_basic_system_resources "MEM_OUTPUT_VAR" "CPU_OUTPUT_VAR"
function require_basic_system_resources() {
    local memory_output_var="${1:-MEMORY_TOTAL_MB}"
    local cpu_output_var="${2:-CPU_COUNT}"

    require_total_memory_readable "${memory_output_var}"
    require_cpu_count_readable "${cpu_output_var}"
}


# ----------------------------------------------------------------
# Validate that a configuration variable is not still set to PLACEHOLDER
# Exits with warning if the variable value is "PLACEHOLDER"
# Usage: validate_not_placeholder "VARIABLE_NAME" "$VARIABLE_VALUE" ["custom message"]
function validate_not_placeholder() {
    local var_name="$1"
    local var_value="$2"
    local custom_msg="${3:-""}"

    if [[ "$var_value" = "PLACEHOLDER" ]]; then
        if [[ -n "$custom_msg" ]]; then
            echo -e "\nWARNING:\n\n${custom_msg}\n"
        else
            echo -e "\nWARNING:\n\n${var_name} is set to PLACEHOLDER. EngineScript requires this to be set to a unique value.\nPlease return to the config file with the ${BOLD}es.config${NORMAL} command and change ${var_name} to the correct value.\n"
        fi
        exit 1
    fi
}


# ----------------------------------------------------------------
# Run one install step once. A step whose flag is 1 in install-state.conf is skipped; otherwise
# its script runs, and its flag is set when the script exits 0. The scripts themselves neither
# check nor set their flag: they exit non-zero when they fail.
# A step that fails stops the install: later steps depend on earlier ones (PHP on MariaDB's
# repository, Nginx on GCC), and the step's flag is not set, so es.install runs it again next time.
# Usage: run_install_step "FLAG_NAME" "/path/to/script.sh" "Step Description"
function run_install_step() {
    local flag_name="$1"
    local script_path="$2"
    local step_desc="$3"
    local flag_value="${!flag_name:-0}"

    if [[ "${flag_value}" = 1 ]]; then
        echo "${flag_name} script has already run."
        return 0
    fi
    if ! run_step "${step_desc}" "${script_path}"; then
        stop_install_at_step "${step_desc}"
    fi
    set_install_state "${flag_name}" "1" || exit 1
    printf -v "${flag_name}" '%s' "1"
}


# ----------------------------------------------------------------
# Run an install step that has no flag, so it runs on every es.install, and stop the install
# when it fails, as run_install_step does.
# Usage: run_required_step "Step Description" /path/to/script.sh [arguments...]
function run_required_step() {
    local step_desc="$1"
    shift
    if ! run_step "${step_desc}" "$@"; then
        stop_install_at_step "${step_desc}"
    fi
}


# ----------------------------------------------------------------
# The install's Tools step: a tool that fails does not stop the install. run_tool runs a tool's
# script and remembers a failure in TOOLS_NOT_INSTALLED (the caller sets it to an empty array);
# report_tools_not_installed then lists the failed tools on screen, in
# ES_TOOLS_NOT_INSTALLED_FILE (one "<name>: <script>" line each), and to the admin.
# Usage: run_tool "Name" /path/to/script.sh
function run_tool() {
    run_step "$1" "$2" && return 0
    TOOLS_NOT_INSTALLED+=("$1: $2")
    return 0
}

function report_tools_not_installed() {
    local entry names=""
    if [[ "${#TOOLS_NOT_INSTALLED[@]}" -eq 0 ]]; then
        rm -f "${ES_TOOLS_NOT_INSTALLED_FILE}"
        return 0
    fi
    for entry in "${TOOLS_NOT_INSTALLED[@]}"; do
        names+="${names:+, }${entry%%: *}"
    done
    mkdir -p "$(dirname "${ES_TOOLS_NOT_INSTALLED_FILE}")"
    printf '%s\n' "${TOOLS_NOT_INSTALLED[@]}" > "${ES_TOOLS_NOT_INSTALLED_FILE}"
    echo ""
    echo "Warning: These tools were not installed: ${names}."
    echo "The install carries on without them. Their errors are in /var/log/EngineScript/install-error-log.log."
    echo "To install one later, run its script:"
    printf '  %s\n' "${TOOLS_NOT_INSTALLED[@]}"
    notify_admin "Server: ${IP_ADDRESS:-}" "EngineScript could not install these tools: ${names}. The errors are in /var/log/EngineScript/install-error-log.log." || true
}

# The tools the Tools step installed but that are not configured, in TOOLS_NOT_CONFIGURED (the
# caller sets it to an empty array), one "<name>: <how to configure it>" entry each: listed on
# screen and in ES_TOOLS_NOT_CONFIGURED_FILE, which the end of the install shows again.
function report_tools_not_configured() {
    local entry names=""
    if [[ "${#TOOLS_NOT_CONFIGURED[@]}" -eq 0 ]]; then
        rm -f "${ES_TOOLS_NOT_CONFIGURED_FILE}"
        return 0
    fi
    for entry in "${TOOLS_NOT_CONFIGURED[@]}"; do
        names+="${names:+, }${entry%%: *}"
    done
    mkdir -p "$(dirname "${ES_TOOLS_NOT_CONFIGURED_FILE}")"
    printf '%s\n' "${TOOLS_NOT_CONFIGURED[@]}" > "${ES_TOOLS_NOT_CONFIGURED_FILE}"
    echo ""
    echo "Note: These tools are installed, not configured: ${names}."
    echo "To configure one:"
    printf '  %s\n' "${TOOLS_NOT_CONFIGURED[@]}"
}

# True when the AWS CLI is installed but has no access key configured
function aws_cli_not_configured() {
    command -v aws > /dev/null 2>&1 || return 1
    ! aws configure get aws_access_key_id > /dev/null 2>&1
}


# ----------------------------------------------------------------
# Stop the install after a failed step, saying where the errors are
function stop_install_at_step() {
    echo "" >&2
    echo "${BOLD:-}Install step failed: $1${NORMAL:-}" >&2
    echo "The install stopped here. The errors are in /var/log/EngineScript/install-error-log.log." >&2
    echo "Fix the problem, then run es.install again: it carries on from this step." >&2
    exit 1
}


# ----------------------------------------------------------------
# Verify a systemd service is running after installation
# Exits on failure
# Usage: verify_service_running "service_name" "Display Name"
function verify_service_running() {
    local service_name="$1"
    local display_name="${2:-${service_name}}"
    local status

    status="$(systemctl is-active "${service_name}")"
    if [[ "${status}" == "active" ]]; then
        echo "PASSED: ${display_name} is running."
    else
        echo "FAILED: ${display_name} not running. Please diagnose this issue before proceeding."
        exit 1
    fi
}


# ----------------------------------------------------------------
# Remove a directory if it exists (clean before fresh install)
# Usage: clean_directory "/path/to/directory"
function clean_directory() {
    local dir_path="$1"

    if [[ -d "${dir_path}" ]]; then
        rm -rf "${dir_path}"
    fi
}


# ----------------------------------------------------------------
# A new, empty folder that only root can open, on the same filesystem as <folder>, so that what
# root builds in it can be renamed into <folder>. The admin tools and the sites are in folders
# that www-data owns: a staging folder there could be swapped for a site's own folder or a link,
# and root's copies and edits would follow it. ES_PRIVATE_STAGING overrides
# /var/lib/enginescript/staging (for tests). Prints the folder; returns 1, printing nothing,
# when the staging area cannot be made, is not root's own folder, or is on another filesystem.
# Usage: private_staging_dir <folder the result is renamed into> <name>
function private_staging_dir() {
    local parent="$1" name="$2" root="${ES_PRIVATE_STAGING:-/var/lib/enginescript/staging}"
    if [[ -L "${root}" ]] || ! install -d -m 700 "${root}" 2> /dev/null \
        || [[ "$(stat -c %u "${root}")" != "$(id -u)" ]] \
        || [[ "$(stat -c %d "${root}")" != "$(stat -c %d "${parent}" 2> /dev/null)" ]]; then
        return 1
    fi
    mktemp -d "${root}/${name}.XXXXXX"
}


# ----------------------------------------------------------------
# Install beside, then swap. The build function fills a new, empty staging folder that only root
# can open, on the target's filesystem (private_staging_dir), so the swap is a rename; only when
# it returns 0 does the staging folder replace the target (replace_directory). When it fails, the
# staging folder is removed and the installed copy is left as it was. The build function prints
# its own error. Returns 1 when the target was not replaced.
# Usage: install_beside <target folder> "<name for messages>" <build function> [arguments]
#        (called as: <build function> <staging folder> [arguments])
function install_beside() {
    local target="$1" label="$2" build="$3" parent new_dir
    shift 3
    parent="$(dirname "${target}")"
    mkdir -p "${parent}" || { echo "Error: Failed to create ${parent}" >&2; return 1; }
    # Built where only root can reach it (private_staging_dir), then renamed into place
    if ! new_dir="$(private_staging_dir "${parent}" "$(basename "${target}")")"; then
        echo "Warning: ${parent} is not on the same filesystem as ${ES_PRIVATE_STAGING:-/var/lib/enginescript/staging}, so ${label} is built beside it, where www-data can reach the build." >&2
        new_dir="$(mktemp -d "${parent}/.$(basename "${target}")-new.XXXXXX")" \
            || { echo "Error: Failed to create a staging folder in ${parent}" >&2; return 1; }
    fi
    if ! "${build}" "${new_dir}" "$@"; then
        rm -rf "${new_dir:?}"
        echo "${label} was not changed." >&2
        return 1
    fi
    chmod 755 "${new_dir}"
    if ! replace_directory "${new_dir}" "${target}"; then
        rm -rf "${new_dir:?}"
        echo "Error: Failed to move the new copy into ${target}. ${label} was not changed." >&2
        return 1
    fi
}


# ----------------------------------------------------------------
# Build phpMyAdmin (PHPMYADMIN_VER) in a staging folder, for install_beside: download the release,
# unpack it, and keep the installed copy's config.inc.php when there is one (the update).
# Usage: install_beside /var/www/admin/tools/phpmyadmin "phpMyAdmin" build_phpmyadmin
function build_phpmyadmin() {
    local dir="$1" top="phpMyAdmin-${PHPMYADMIN_VER}-all-languages"
    local zip="/usr/src/phpMyAdmin-${PHPMYADMIN_VER}-all-languages.zip"
    local installed_config="/var/www/admin/tools/phpmyadmin/config.inc.php"

    download_file "https://files.phpmyadmin.net/phpMyAdmin/${PHPMYADMIN_VER}/${top}.zip" "${zip}" >&2 || return 1
    unzip -q -o "${zip}" -d "${dir}" || { echo "Error: Failed to unpack ${zip}" >&2; return 1; }
    if [[ ! -f "${dir}/${top}/index.php" ]]; then
        echo "Error: The phpMyAdmin ${PHPMYADMIN_VER} download has no ${top}/index.php" >&2
        return 1
    fi
    # The release's files go straight into the folder
    if ! { (shopt -s dotglob && mv "${dir}/${top}"/* "${dir}/") && rmdir "${dir}/${top}"; }; then
        echo "Error: Failed to unpack phpMyAdmin into ${dir}" >&2
        return 1
    fi
    mkdir -p "${dir}/tmp"
    # Read as www-data, which owns the installed copy: read as root, a link put in its place would
    # copy a root-only file into a folder that is then given to www-data
    if [[ -L "${installed_config}" ]]; then
        echo "Error: ${installed_config} is a link, not phpMyAdmin's settings" >&2
        return 1
    elif [[ -f "${installed_config}" ]]; then
        read_as_www_data "${installed_config}" > "${dir}/config.inc.php" \
            || { echo "Error: Failed to keep ${installed_config}" >&2; return 1; }
    fi
    rm -f "${zip}"
}


# ----------------------------------------------------------------
# Replace a directory with a complete new copy: the old one is moved aside, the new one renamed
# into its place, and the old one removed. If the rename fails, the old one is put back. Both
# must be on the same filesystem, so the renames are instant. Returns 1 on failure.
# Usage: replace_directory "/var/www/admin/.control-panel-new.abc123" "/var/www/admin/control-panel"
function replace_directory() {
    local new_dir="$1"
    local target_dir="$2"
    local old_dir="${new_dir}.old"

    if [[ -e "${target_dir}" ]]; then
        mv -T "${target_dir}" "${old_dir}" || return 1
    fi
    if ! mv -T "${new_dir}" "${target_dir}"; then
        if [[ -e "${old_dir}" ]]; then
            mv -T "${old_dir}" "${target_dir}"
        fi
        return 1
    fi
    rm -rf "${old_dir}"
}


# ----------------------------------------------------------------
# Download a file and extract a tarball
# Usage: download_and_extract "URL" "/path/to/output.tar.gz" [extract_dir]
function download_and_extract() {
    local url="$1"
    local output_file="$2"
    local extract_dir="${3:-$(dirname "${output_file}")}"

    download_file "${url}" "${output_file}" || return 1
    tar -xzf "${output_file}" -C "${extract_dir}" || {
        echo "Error: Failed to extract ${output_file}"
        return 1
    }
}


# ----------------------------------------------------------------
# Purge the installed packages whose names match the given patterns (dpkg globs, as for
# dpkg-query -W). Only installed packages are passed to apt: given a pattern, apt prints a line for
# every package in the archive that matches it, installed or not.
# Usage: purge_installed_packages 'apache2*' 'php7.*'
function purge_installed_packages() {
    local -a installed=()
    # Second letter of the status: n = not installed. "rc" (removed, configuration files left) is
    # kept, so those files are purged too.
    mapfile -t installed < <(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' "$@" 2> /dev/null \
        | awk 'substr($1, 2, 1) != "n" { print $2 }')
    if [[ ${#installed[@]} -eq 0 ]]; then
        return 0
    fi
    apt-get remove --purge -y "${installed[@]}"
}


# ----------------------------------------------------------------
# Remove Apache and the PHP versions EngineScript no longer supports (7.0 to 8.0), old source
# downloads in /usr/src, and apt's cached and no longer needed packages. The package names are
# apt regular expressions, so apt lists every package it checks; that list is not shown.
function run_enginescript_cleanup() {
    apt-get remove -y -qq 'apache2.*' 'php7\.0.*' 'php7\.1.*' 'php7\.2.*' 'php7\.3.*' 'php7\.4.*' 'php8\.0.*' > /dev/null
    rm -rf /usr/src/*.tar.gz*
    apt-get clean
    apt-get autoremove --purge -y
    apt-get autoclean -y
}


# ----------------------------------------------------------------
# The options in enginescript-install-options.txt, in the file's order. Each option belongs to
# one of these two lists or to the backup lines of print_install_settings;
# scripts/ci/test-config-review.sh checks this against the template.
ENGINESCRIPT_SETTING_NAMES=(
    "DEBUG_INSTALL"
    "ADMIN_SUBDOMAIN"
    "INSTALL_PHPMYADMIN"
    "INSTALL_ADMINER"
    "INSTALL_HTTP3"
    "PHP_VERSION_OVERRIDE"
    "AUTOMATIC_LOSSLESS_IMAGE_OPTIMIZATION"
    "INSTALL_ENGINESCRIPT_PLUGINS"
    "INSTALL_EXTRA_WP_PLUGINS"
    "SHOW_ENGINESCRIPT_HEADER"
    "NGINX_BLOCK_UNSAFE_FILES"
    "ZLIB_IMPLEMENTATION"
    "INSTALL_DIGITALOCEAN_REMOTE_CONSOLE"
    "INSTALL_DIGITALOCEAN_METRICS_AGENT"
    "UBUNTU_PRO_EDGE"
    "ENGINESCRIPT_AUTO_UPDATE"
    "AUTO_UPDATE_NGINX"
    "TEST_MODE"
)
ENGINESCRIPT_CREDENTIAL_NAMES=(
    "S3_BUCKET_NAME"
    "CF_GLOBAL_API_KEY"
    "CF_ACCOUNT_EMAIL"
    "PUSHBULLET_TOKEN"
    "UBUNTU_PRO_TOKEN"
    "UPTIMEROBOT_API_KEY"
    "WPSCANAPI"
    "WP_ADMIN_EMAIL"
    "WP_ADMIN_USERNAME"
    "WP_ADMIN_PASSWORD"
    "WP_RECOVERY_EMAIL"
    "ADMIN_CONTROL_PANEL_USERNAME"
    "ADMIN_CONTROL_PANEL_PASSWORD"
    "MARIADB_ADMIN_PASSWORD"
    "PHPMYADMIN_USERNAME"
    "PHPMYADMIN_PASSWORD"
    "FILEMANAGER_USERNAME"
    "FILEMANAGER_PASSWORD"
)


# ----------------------------------------------------------------
# Print the install options that are settings, not credentials, as "NAME = value" lines
function print_install_settings() {
    local name

    for name in "${ENGINESCRIPT_SETTING_NAMES[@]}"; do
        echo "${name} = ${!name}"
    done
    resolve_backup_settings
    echo "BACKUP_DATABASE_FREQUENCY = ${BACKUP_DATABASE_FREQUENCY} (keep ${BACKUP_DATABASE_KEEP_DAYS} days)"
    echo "BACKUP_FILES_FREQUENCY = ${BACKUP_FILES_FREQUENCY} (keep ${BACKUP_FILES_KEEP_COPIES} copies)"
    echo "BACKUP_CONFIG_FREQUENCY = ${BACKUP_CONFIG_FREQUENCY} (keep ${BACKUP_CONFIG_KEEP_DAYS} days)"
    echo "BACKUP_S3 = ${BACKUP_S3} (include configuration: ${BACKUP_S3_INCLUDE_CONFIG}, keep: ${BACKUP_S3_KEEP_DAYS:-not deleted})"
}


# ----------------------------------------------------------------
# Print the credential options as "NAME = value" lines
function print_install_credentials() {
    local name

    for name in "${ENGINESCRIPT_CREDENTIAL_NAMES[@]}"; do
        echo "${name} = ${!name}"
    done
}


# ----------------------------------------------------------------
# Print a formatted installation completion banner
# Usage: print_install_banner "Tool Name" [sleep_seconds]
function print_install_banner() {
    local tool_name="$1"
    local sleep_seconds="${2:-5}"

    echo ""
    echo ""
    echo "============================================================="
    echo ""
    echo "${BOLD}${tool_name} installed.${NORMAL}"
    echo ""
    echo "============================================================="
    echo ""
    echo ""

    if [[ "${sleep_seconds}" -gt 0 ]]; then
        sleep "${sleep_seconds}"
    fi
}


# ----------------------------------------------------------------
# Clone a git repository, removing any existing directory first. The clone is quiet: git writes
# its progress to stderr, which the install shows as errors. A failed clone still prints why.
# Usage: git_clone_fresh "https://repo.url" "/destination/path" [extra_args...]
function git_clone_fresh() {
    local repo_url="$1"
    local dest_path="$2"
    shift 2

    clean_directory "${dest_path}"
    git clone --quiet "$@" "${repo_url}" "${dest_path}"
}


# ----------------------------------------------------------------
# True when a Pushbullet token is set, so notify_admin sends its notes
function notify_admin_is_on() {
    [[ -n "${PUSHBULLET_TOKEN:-}" && "${PUSHBULLET_TOKEN}" != "PLACEHOLDER" ]]
}


# ----------------------------------------------------------------
# Send a note to the admin through Pushbullet, when a token is set
# The token goes in on standard input: command-line arguments are visible to every user.
# Usage: notify_admin "Title" "Message"
function notify_admin() {
    local title="$1" message="$2"

    notify_admin_is_on || return 0
    printf 'user = "%s:"\n' "${PUSHBULLET_TOKEN}" | curl -fsS --proto '=https' --max-time 30 -K - -o /dev/null \
        https://api.pushbullet.com/v2/pushes -d type=note --data-urlencode "title=${title}" --data-urlencode "body=${message}"
}


# ----------------------------------------------------------------
# Download a file over HTTPS with curl (redirects to plain HTTP are refused)
# Usage: download_file "URL" "/destination/path"
function download_file() {
    local url="$1"
    local dest="$2"

    curl -fsSL --proto '=https' -o "${dest}" "${url}" || {
        echo "Error: Failed to download ${url}"
        return 1
    }
}


# ----------------------------------------------------------------
# Safely return to /usr/src
function return_to_src() {
    cd /usr/src || { echo "Error: Failed to change to /usr/src" >&2; exit 1; }
}


# ----------------------------------------------------------------
# CPU target for compiled software (Nginx, Brotli, zlib-rs).
# Prints x86-64-v3 (AVX2, BMI1/BMI2, FMA, MOVBE) when this CPU supports it, otherwise x86-64-v2.
# A fixed level is used instead of -march=native: a native build uses every instruction of the
# build machine's CPU, so moving the server to other hardware (live migration, snapshot restore,
# resize) can stop the program with "illegal instruction".
function get_x86_64_level() {
    if /lib64/ld-linux-x86-64.so.2 --help 2>/dev/null | grep -q "x86-64-v3 (supported"; then
        echo "x86-64-v3"
    else
        echo "x86-64-v2"
    fi
}


# ----------------------------------------------------------------
# Get the array of base PHP packages to install for a given PHP version
# Usage:
# mapfile -t php_packages < <(get_php_packages_array "8.4")
function get_php_packages_array() {
    local target_ver="$1"
    local packages=(
        "php${target_ver}"
        "php${target_ver}-bcmath"
        "php${target_ver}-common"
        "php${target_ver}-curl"
        "php${target_ver}-fpm"
        "php${target_ver}-gd"
        # igbinary: Redis Object Cache's serializer (WP_REDIS_IGBINARY). php-redis currently pulls
        # it in as a dependency; listed so it does not depend on that.
        "php${target_ver}-igbinary"
        "php${target_ver}-imagick"
        "php${target_ver}-intl"
        "php${target_ver}-mbstring"
        "php${target_ver}-mysql"
        "php${target_ver}-redis"
        # SOAP: shipping and payment connectors call SOAP APIs (WooCommerce's FedEx rates, for
        # example), and WordPress's Site Health asks for it
        "php${target_ver}-soap"
        "php${target_ver}-ssh2"
        "php${target_ver}-xml"
        "php${target_ver}-zip"
    )

    # PHP 8.5+ has opcache built-in; older versions need the separate package
    local php_major="${target_ver%%.*}"
    local php_minor="${target_ver#*.}"
    local php_ver_int=$((php_major * 10 + php_minor))
    if (( php_ver_int < 85 )); then
        packages+=(
            "php${target_ver}-opcache"
        )
    fi

    printf '%s\n' "${packages[@]}"
}


# ----------------------------------------------------------------
# Shared tuning plan (memory budget for Nginx, PHP-FPM, MariaDB, and Redis)
# shellcheck source=enginescript-tuning.sh
source "$(dirname "${BASH_SOURCE[0]}")/enginescript-tuning.sh"
