#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript - A High-Performance WordPress Server Built on Ubuntu and Cloudflare
#----------------------------------------------------------------------------------
# Website:      https://EngineScript.com
# GitHub:       https://github.com/Enginescript/EngineScript
# License:      GPL v3.0
#----------------------------------------------------------------------------------
# Automatic Software Updates
# The decisions software-auto-update.sh makes for Nginx: whether a part is
# switched on, whether the server is behind, and whether a new release has waited long enough.
# Loaded after enginescript-common.sh. scripts/ci/test-auto-update.sh tests these functions.
#----------------------------------------------------------------------------------

# ----------------------------------------------------------------
# State, in /var/lib/enginescript/auto-update (only root can write to it; ES_AUTO_UPDATE_DIR
# overrides the folder for tests). For each part (nginx):
#   <part>.pending   the release waiting to be installed, and the day the server first saw it
#   <part>.failed    the release whose automatic update failed (not tried again)
#   <part>.last      the last automatic update: day, result, and release
#   nginx.installed  what the installed Nginx was built from (nginx_build_fingerprint)
function auto_update_dir() {
    echo "${ES_AUTO_UPDATE_DIR:-/var/lib/enginescript/auto-update}"
}


# ----------------------------------------------------------------
# Resolve the automatic update settings
#
# The install options set AUTO_UPDATE_NGINX (0 | 1). PHP's and MariaDB's patch releases come
# through apt; Nginx is compiled on the server, so apt cannot update it.
# Options files written before these settings existed have none of them: a missing setting is
# on, and so is any value other than 0. AUTO_UPDATE_DELAY_DAYS (enginescript-variables.txt) is
# the number of days a new release waits on a server before it is installed.
function resolve_auto_update_settings() {
    if [[ "${AUTO_UPDATE_NGINX:-1}" == "0" ]]; then
        AUTO_UPDATE_NGINX=0
    else
        AUTO_UPDATE_NGINX=1
    fi
    if [[ ! "${AUTO_UPDATE_DELAY_DAYS:-}" =~ ^[0-9]+$ ]]; then
        AUTO_UPDATE_DELAY_DAYS=1
    fi
}


# ----------------------------------------------------------------
# True when the maintainer paused a part's automatic updates (AUTO_UPDATE_PAUSED in
# enginescript-variables.txt names the parts, or "all")
# Usage: auto_update_paused <nginx>
function auto_update_paused() {
    local part="$1" name

    for name in ${AUTO_UPDATE_PAUSED//,/ }; do
        if [[ "${name}" == "${part}" || "${name}" == "all" ]]; then
            return 0
        fi
    done
    return 1
}


# ----------------------------------------------------------------
# True when a part's automatic updates are switched on in the install options
# (after resolve_auto_update_settings)
# Usage: auto_update_enabled <nginx>
function auto_update_enabled() {
    local setting="AUTO_UPDATE_${1^^}"

    [[ "${!setting:-1}" == "1" ]]
}


# ----------------------------------------------------------------
# Decide whether a release is installed now
#
# A release the server sees for the first time is recorded and waits AUTO_UPDATE_DELAY_DAYS
# days, so a release that turns out to be bad can be paused or withdrawn before most servers
# install it. A release whose automatic update failed is not tried again: the server would
# otherwise compile and restart every day. It is tried again when the release changes, or after
# a successful update by hand. Returns 0 when the release is due; otherwise prints the reason
# and returns 1. ES_AUTO_UPDATE_TODAY overrides the day (YYYY-MM-DD, for tests).
# Usage: auto_update_due <part> "<release>"
function auto_update_due() {
    local part="$1" release="$2" dir today seen_release="" seen_day="" waited
    dir="$(auto_update_dir)"
    today="${ES_AUTO_UPDATE_TODAY:-$(date -u +%F)}"

    if [[ -f "${dir}/${part}.failed" && "$(< "${dir}/${part}.failed")" == "${release}" ]]; then
        echo "its automatic update failed before, so it is not tried again. Run the update by hand (es.menu > Update Software)."
        return 1
    fi

    if [[ -f "${dir}/${part}.pending" ]]; then
        { IFS= read -r seen_release; IFS= read -r seen_day; } < "${dir}/${part}.pending"
    fi
    if [[ "${seen_release}" != "${release}" || ! "${seen_day}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        mkdir -p "${dir}" || return 1
        printf '%s\n%s\n' "${release}" "${today}" > "${dir}/${part}.pending" || return 1
        seen_day="${today}"
    fi

    waited=$(( ($(date -u -d "${today}" +%s) - $(date -u -d "${seen_day}" +%s)) / 86400 ))
    if (( waited < AUTO_UPDATE_DELAY_DAYS )); then
        echo "first seen on ${seen_day}; it is installed ${AUTO_UPDATE_DELAY_DAYS} day(s) after that."
        return 1
    fi
    return 0
}


# ----------------------------------------------------------------
# Record a release whose automatic update failed (see auto_update_due)
# Usage: auto_update_record_failed <part> "<release>"
function auto_update_record_failed() {
    local part="$1" release="$2" dir
    dir="$(auto_update_dir)"

    mkdir -p "${dir}" || return 1
    printf '%s\n' "${release}" > "${dir}/${part}.failed"
}


# ----------------------------------------------------------------
# Forget a part's waiting and failed releases, after a successful update (automatic or by hand)
# Usage: auto_update_clear <part>
function auto_update_clear() {
    local part="$1" dir
    dir="$(auto_update_dir)"

    rm -f "${dir}/${part}.pending" "${dir}/${part}.failed"
}


# ----------------------------------------------------------------
# Record a part's last automatic update, for es.debug
# Usage: auto_update_record_last <part> <updated|failed> "<description>"
function auto_update_record_last() {
    local part="$1" result="$2" description="$3" dir
    dir="$(auto_update_dir)"

    mkdir -p "${dir}" || return 1
    printf '%s %s: %s\n' "$(date -u +%F)" "${result}" "${description}" > "${dir}/${part}.last"
}


# ----------------------------------------------------------------
# Print what an Nginx built now would be built from: the versions in enginescript-variables.txt
# that nginx-build.sh compiles in, the install options that change the build, and
# NGINX_BUILD_REV, which the maintainer raises when a change to the build itself should reach
# every server. A server whose installed Nginx has another fingerprint is behind.
function nginx_build_fingerprint() {
    local zlib

    case "${ZLIB_IMPLEMENTATION:-}" in
        zlib-ng) zlib="zlib-ng-${ZLIB_NG_VER}" ;;
        zlib-rs) zlib="zlib-rs-${ZLIB_RS_VER}" ;;
        *) zlib="zlib-${ZLIB_VER}" ;;
    esac
    echo "nginx=${NGINX_VER} openssl=${OPENSSL_VER} pcre2=${PCRE2_VER} zlib=${zlib} headers-more=${NGINX_HEADER_VER} cache-purge=${NGINX_PURGE_VER} http3=${INSTALL_HTTP3:-0} rev=${NGINX_BUILD_REV:-1}"
}


# ----------------------------------------------------------------
# Record the fingerprint of the Nginx that was just built and is running (the install and
# nginx-update.sh, after their checks pass)
function record_nginx_build_fingerprint() {
    local dir
    dir="$(auto_update_dir)"

    mkdir -p "${dir}" || return 1
    nginx_build_fingerprint > "${dir}/nginx.installed"
}


# ----------------------------------------------------------------
# Print the version of one part of the installed Nginx (nginx, openssl, pcre2, zlib, ...), or
# nothing when it is not known. The record of the build has every part; without a record, the
# binary reports its own version and OpenSSL's. ES_NGINX_BIN overrides the binary (for tests).
# Usage: nginx_installed_part <part>
function nginx_installed_part() {
    local record build_info field
    record="$(auto_update_dir)/nginx.installed"

    if [[ -f "${record}" ]]; then
        for field in $(< "${record}"); do
            if [[ "${field}" == "$1="* ]]; then
                echo "${field#*=}"
            fi
        done
        return 0
    fi
    build_info="$("${ES_NGINX_BIN:-/usr/sbin/nginx}" -V 2>&1)" || return 0
    if [[ "$1" == "nginx" && "${build_info}" =~ nginx/([0-9.]+) ]] \
        || [[ "$1" == "openssl" && "${build_info}" =~ built\ with\ OpenSSL\ ([^[:space:]]+) ]]; then
        echo "${BASH_REMATCH[1]}"
    fi
}


# ----------------------------------------------------------------
# Print the fingerprint Nginx should be rebuilt to, or nothing when the installed Nginx is
# current
#
# Servers installed before the fingerprint existed have none. Theirs is recorded without a
# rebuild when the running Nginx already has the current Nginx and OpenSSL versions (the two
# the binary reports), so the first automatic run does not rebuild every server.
# ES_NGINX_BIN overrides the binary (for tests).
function nginx_auto_update_target() {
    local dir current installed="" nginx_bin="${ES_NGINX_BIN:-/usr/sbin/nginx}" build_info
    dir="$(auto_update_dir)"
    current="$(nginx_build_fingerprint)"

    if [[ -f "${dir}/nginx.installed" ]]; then
        installed="$(< "${dir}/nginx.installed")"
    else
        build_info="$("${nginx_bin}" -V 2>&1)"
        if [[ "${build_info}" =~ nginx/([0-9.]+) && "${BASH_REMATCH[1]}" == "${NGINX_VER}" ]] \
            && [[ "${build_info}" =~ built\ with\ OpenSSL\ ([^[:space:]]+) && "${BASH_REMATCH[1]}" == "${OPENSSL_VER}" ]]; then
            record_nginx_build_fingerprint || return 1
            installed="${current}"
        fi
    fi

    if [[ "${installed}" != "${current}" ]]; then
        echo "${current}"
    fi
}


# ----------------------------------------------------------------
# Send the admin a note once: a note already sent with the same value is not sent again.
# The values are the newest supported PHP version and the MariaDB series EngineScript installs.
# Without a Pushbullet token nothing is sent, so nothing is recorded either: a server that gets a
# token later still gets the note.
# Usage: auto_update_notice_once <name> "<value>" "<message>"
function auto_update_notice_once() {
    local name="$1" value="$2" message="$3" dir
    dir="$(auto_update_dir)"

    if [[ -f "${dir}/${name}.notified" && "$(< "${dir}/${name}.notified")" == "${value}" ]]; then
        return 0
    fi
    notify_admin_is_on || return 0
    echo "Notice: ${message}"
    notify_admin "Server: ${IP_ADDRESS:-}" "${message}" || return 1
    mkdir -p "${dir}" || return 1
    printf '%s\n' "${value}" > "${dir}/${name}.notified"
}


# ----------------------------------------------------------------
# Print the installed MariaDB server version (12.3.4 from 1:12.3.4+maria~ubu2604), or nothing
function mariadb_installed_version() {
    local version
    version="$(dpkg-query -W -f='${Version}' mariadb-server 2> /dev/null)"
    if [[ "${version}" =~ ^([0-9]+:)?([0-9]+\.[0-9]+\.[0-9]+) ]]; then
        echo "${BASH_REMATCH[2]}"
    fi
}


# ----------------------------------------------------------------
# Print MARIADB_VER when it is a newer series than the installed one (for a one-time note). A
# server on the previous series gets the note too: apt updates its patch releases, but moving to
# the new series is the admin's step.
function mariadb_newer_series() {
    local installed
    installed="$(mariadb_installed_version)"

    if [[ -z "${installed}" || -z "${MARIADB_VER:-}" || "${installed%.*}" == "${MARIADB_VER%.*}" ]]; then
        return 0
    fi
    if [[ "$(printf '%s\n' "${installed%.*}" "${MARIADB_VER%.*}" | sort -V | tail -n 1)" == "${MARIADB_VER%.*}" ]]; then
        echo "${MARIADB_VER}"
    fi
}


# ----------------------------------------------------------------
# Print the newest PHP version EngineScript supports when it is newer than the installed one
# (for a one-time note), or nothing
# Usage: php_newer_version <installed version>
function php_newer_version() {
    local installed="$1" newest
    newest="$(printf '%s\n' "${SUPPORTED_PHP_VERSIONS[@]}" | sort -V | tail -n 1)"

    if [[ -n "${installed}" && -n "${newest}" && "${newest}" != "${installed}" \
        && "$(printf '%s\n' "${installed}" "${newest}" | sort -V | tail -n 1)" == "${newest}" ]]; then
        echo "${newest}"
    fi
}
