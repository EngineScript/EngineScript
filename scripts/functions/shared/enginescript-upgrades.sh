#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript - A High-Performance WordPress Server Built on Ubuntu and Cloudflare
#----------------------------------------------------------------------------------
# Website:      https://EngineScript.com
# GitHub:       https://github.com/Enginescript/EngineScript
# License:      GPL v3.0
#----------------------------------------------------------------------------------
# One-Time Upgrades
# The changes servers installed by earlier versions get once (run_once), listed with their
# descriptions in ONE_TIME_UPGRADES in normal-auto-upgrade.sh, which loads this file after
# enginescript-common.sh.
#----------------------------------------------------------------------------------


# ----------------------------------------------------------------
# One-time upgrades (normal-auto-upgrade.sh)
#
# Each one-time upgrade is a function that brings an existing server up to the current setup.
# Its name is recorded in upgrades-done.conf when it succeeds, and it never runs again on that
# server; one that fails is tried again on the next update. New installs record every one-time
# upgrade as done, since they start with the current setup. The record is in /var/lib/enginescript,
# which only root can write to.
#
# The record holds the function's name. To change what an upgrade that servers have already run
# does, add a new function with a new name: editing the old one reaches only the servers that
# have not run it yet.

# True when the one-time upgrade has already run on this server
function upgrade_is_done() {
    grep -qxF "$1" "${ENGINESCRIPT_UPGRADES_DONE_FILE:-/var/lib/enginescript/upgrades-done.conf}" 2> /dev/null
}

# Record a one-time upgrade as done
function record_upgrade_done() {
    local done_file="${ENGINESCRIPT_UPGRADES_DONE_FILE:-/var/lib/enginescript/upgrades-done.conf}"
    upgrade_is_done "$1" && return 0
    mkdir -p "$(dirname "${done_file}")" || return 1
    echo "$1" >> "${done_file}" || return 1
    chmod 644 "${done_file}"
}

# Remove a one-time upgrade's record, so the next update runs it again. The install uses it when
# a step that an upgrade repeats did not finish (install_fail2ban after fail2ban failed).
function forget_upgrade_done() {
    local done_file="${ENGINESCRIPT_UPGRADES_DONE_FILE:-/var/lib/enginescript/upgrades-done.conf}"
    upgrade_is_done "$1" || return 0
    sed -i "/^${1}\$/d" "${done_file}"
}

# Usage: run_once <function>
# Run a one-time upgrade unless it has already run, and record it when it succeeds
function run_once() {
    upgrade_is_done "$1" && return 0
    if "$1"; then
        record_upgrade_done "$1"
    else
        echo "Error: $1 did not finish; it runs again on the next EngineScript update." >&2
        return 1
    fi
}

# Usage: run_upgrades "<function>|<description>"...
# Run each one-time upgrade that has not run yet (run_once), in order. Sets UPGRADES_APPLIED and
# UPGRADES_FAILED to the entries that finished and that failed in this run; both are empty when
# every upgrade had run before.
function run_upgrades() {
    local upgrade_entry
    UPGRADES_APPLIED=()
    UPGRADES_FAILED=()
    for upgrade_entry in "$@"; do
        upgrade_is_done "${upgrade_entry%%|*}" && continue
        if run_once "${upgrade_entry%%|*}" 2>> "${ES_STEP_ERROR_LOG}"; then
            UPGRADES_APPLIED+=("${upgrade_entry}")
        else
            UPGRADES_FAILED+=("${upgrade_entry}")
        fi
        print_last_errors
    done
}

# Usage: print_upgrade_summary
# What run_upgrades did, in the descriptions, for the end of the update. Prints nothing when no
# upgrade ran. A failed upgrade also shows its function's name, which its error in
# install-error-log.log names.
function print_upgrade_summary() {
    local upgrade_entry
    if [[ "${#UPGRADES_APPLIED[@]}" -gt 0 ]]; then
        echo "One-time upgrades applied in this update:"
        for upgrade_entry in "${UPGRADES_APPLIED[@]}"; do
            echo "  - ${upgrade_entry#*|}"
        done
    fi
    if [[ "${#UPGRADES_FAILED[@]}" -gt 0 ]]; then
        if [[ "${#UPGRADES_APPLIED[@]}" -gt 0 ]]; then
            echo ""
        fi
        echo "WARNING: These one-time upgrades did not finish. Each runs again on the next EngineScript update."
        for upgrade_entry in "${UPGRADES_FAILED[@]}"; do
            echo "  - ${upgrade_entry#*|} (${upgrade_entry%%|*})"
        done
        echo "Their errors are in /var/log/EngineScript/install-error-log.log."
    fi
}

# Usage: notify_upgrade_results <scheduled: 1 for the daily maintenance's update>
# Send the admin a note (notify_admin) about what run_upgrades did:
# - on a scheduled update, which nobody watches, the upgrades that were applied;
# - on any update, the upgrades that failed, once: the failed file holds the names already
#   reported, so a failure that repeats on every update does not send a note every day.
# ENGINESCRIPT_UPGRADES_FAILED_FILE overrides /var/lib/enginescript/upgrades-failed.conf.
function notify_upgrade_results() {
    local scheduled="$1" upgrade_entry message
    local failed_file="${ENGINESCRIPT_UPGRADES_FAILED_FILE:-/var/lib/enginescript/upgrades-failed.conf}"
    local failed_names=()

    if [[ "${scheduled}" == "1" && "${#UPGRADES_APPLIED[@]}" -gt 0 ]]; then
        message="EngineScript's daily update applied these one-time upgrades:"
        for upgrade_entry in "${UPGRADES_APPLIED[@]}"; do
            message+=$'\n'"- ${upgrade_entry#*|}"
        done
        notify_admin "Server: ${IP_ADDRESS:-}" "${message}" || true
    fi

    if [[ "${#UPGRADES_FAILED[@]}" -eq 0 ]]; then
        rm -f "${failed_file}"
        return 0
    fi
    for upgrade_entry in "${UPGRADES_FAILED[@]}"; do
        failed_names+=("${upgrade_entry%%|*}")
    done
    if [[ "$(cat "${failed_file}" 2> /dev/null)" != "${failed_names[*]}" ]]; then
        notify_admin "Server: ${IP_ADDRESS:-}" "EngineScript could not finish these one-time upgrades: ${failed_names[*]}. The errors are in /var/log/EngineScript/install-error-log.log. Each runs again on the next EngineScript update." || true
        mkdir -p "$(dirname "${failed_file}")"
        echo "${failed_names[*]}" > "${failed_file}"
    fi
}

# Usage: package_is_installed <package>
# Succeeds when dpkg has the package installed (also when it is held)
function package_is_installed() {
    local package="$1"
    dpkg-query -W -f='${Status}' "${package}" 2> /dev/null | grep -q 'ok installed'
}


# ----------------------------------------------------------------
# Give existing sites' certificates a reload command.
#
# Sites created before acme.sh was given --reloadcmd renew their certificates without
# reloading Nginx, which keeps serving the old certificate until something else reloads it.
# Re-running --install-cert with the same paths saves the reload command for future renewals
# (and reloads Nginx once). Sites that already have a reload command are left alone.
function migrate_acme_reload_commands() {
    local acme="/root/.acme.sh/acme.sh"
    local SITES=() domain domain_conf failures=0

    if [[ ! -x "${acme}" ]]; then
        return 0
    fi
    es_sites

    for domain in "${SITES[@]}"; do
        domain_conf="/root/.acme.sh/${domain}_ecc/${domain}.conf"
        if [[ ! -f "${domain_conf}" || ! -d "/etc/nginx/ssl/${domain}" ]]; then
            continue
        fi
        if grep -q "^Le_ReloadCmd='..*'" "${domain_conf}"; then
            continue
        fi
        echo "Adding a certificate reload command for ${domain}..."
        "${acme}" --install-cert -d "${domain}" --ecc \
            --cert-file "/etc/nginx/ssl/${domain}/cert.pem" \
            --key-file "/etc/nginx/ssl/${domain}/key.pem" \
            --fullchain-file "/etc/nginx/ssl/${domain}/fullchain.pem" \
            --ca-file "/etc/nginx/ssl/${domain}/ca.pem" \
            --reloadcmd "systemctl reload nginx" \
            || { echo "Warning: Could not add a certificate reload command for ${domain}." >&2; failures=1; }
        secure_nginx_ssl_directory "/etc/nginx/ssl/${domain}"
    done
    return "${failures}"
}


# ----------------------------------------------------------------
# Move the PHP-FPM log back to the package default
#
# EngineScript used to set error_log = /var/log/php/phpX.Y-fpm.log, which no logrotate file
# covers, so the log grew without limit. The PHP package logs to /var/log/phpX.Y-fpm.log and
# rotates it with its own logrotate file. This changes only the error_log line of existing
# installs, tests the configuration, and reloads PHP-FPM.
function migrate_php_fpm_log_path() {
    local conf ver old_log failures=0
    for conf in /etc/php/*/fpm/php-fpm.conf; do
        [[ -f "${conf}" ]] || continue
        ver="$(basename "$(dirname "$(dirname "${conf}")")")"
        old_log="/var/log/php/php${ver}-fpm.log"
        grep -q "^error_log = ${old_log}$" "${conf}" || continue

        echo "Moving the PHP ${ver} FPM log to /var/log/php${ver}-fpm.log..."
        cp -p "${conf}" "${conf}.pre-log-migration"
        sed -i "s|^error_log = ${old_log}$|error_log = /var/log/php${ver}-fpm.log|" "${conf}"
        if ! "php-fpm${ver}" -t > /dev/null 2>&1; then
            echo "Error: php-fpm${ver} -t failed; kept the previous PHP-FPM log setting." >&2
            mv -f "${conf}.pre-log-migration" "${conf}"
            failures=1
            continue
        fi
        rm -f "${conf}.pre-log-migration"

        # A reload (graceful restart) rereads php-fpm.conf and opens the new log
        if systemctl is-active --quiet "php${ver}-fpm"; then
            systemctl reload "php${ver}-fpm"
        fi
        if [[ -f "${old_log}" ]]; then
            mv -f "${old_log}" "${old_log}.old"
        fi
    done
    return "${failures}"
}


# ----------------------------------------------------------------
# Turn off Kernel Samepage Merging on servers that installed it
#
# EngineScript installed ksmtuned for Netdata, which marks its memory mergeable. Netdata is no
# longer installed, and Nginx, PHP-FPM, MariaDB, and Redis never mark memory mergeable (tested:
# no "mg" regions), so KSM had nothing to merge and only cost CPU when ksmtuned started it.
function disable_ksm() {
    local unit
    for unit in ksmtuned.service ksm.service; do
        if systemctl list-unit-files "${unit}" 2> /dev/null | grep -q "^${unit}"; then
            systemctl disable --now "${unit}" > /dev/null 2>&1
        fi
    done
    if [[ -w /sys/kernel/mm/ksm/run ]] && [[ "$(cat /sys/kernel/mm/ksm/run)" != "0" ]]; then
        echo 0 > /sys/kernel/mm/ksm/run
    fi
}


# ----------------------------------------------------------------
# Remove the import folders older versions created
#
# Import Domain reads one site archive placed directly in /home/EngineScript/temp/site-import.
# The database-file and root-directory folders inside it belonged to an import format that is
# gone. They are removed only when empty, so nothing left in them is lost.
function remove_old_import_folders() {
    local folder
    for folder in database-file root-directory; do
        rmdir "/home/EngineScript/temp/site-import/${folder}" 2> /dev/null
    done
    return 0
}


# ----------------------------------------------------------------
# Remove the variables and install options lines from the site list
#
# The site list template of older versions loaded enginescript-variables.txt and the install
# options itself, so every script that read the list loaded them again partway through and drew
# new random values. The list now holds only SITES; its domains stay as they are.
function remove_site_list_variable_sources() {
    local sites_file="${ES_SITES_LIST:-/home/EngineScript/sites-list/sites.sh}"

    if [[ ! -f "${sites_file}" ]]; then
        return 0
    fi
    sed -i \
        -e '/^# EngineScript Variables$/d' \
        -e '\|^source /usr/local/bin/enginescript/enginescript-variables.txt|d' \
        -e '\|^source /home/EngineScript/enginescript-install-options.txt|d' \
        "${sites_file}"
}


# ----------------------------------------------------------------
# Install igbinary explicitly for every installed PHP version
#
# Redis Object Cache serializes with it (WP_REDIS_IGBINARY). Existing servers only have it as a
# dependency of php-redis, marked automatically installed, so apt autoremove would remove it if
# php-redis ever stopped requiring it. Installing it by name marks it manually installed, and
# adds it where it is missing (then PHP-FPM reloads to load the extension). apt can update the
# rest of PHP with it, so dpkg is told to keep EngineScript's configuration files: a scheduled
# update has nobody to answer its question.
#
# As for SOAP (ensure_php_soap), apt's package lists are refreshed first, once and only when a
# package is missing: an install from lists older than the PHP repository's latest release asks
# for a file it no longer serves (404 Not Found). When the lists cannot be refreshed, nothing is
# installed and the upgrade runs again on the next update.
function ensure_php_igbinary() {
    local ver failures=0 lists_refreshed=0
    while IFS= read -r ver; do
        [[ -n "${ver}" ]] || continue
        if package_is_installed "php${ver}-igbinary"; then
            apt-mark manual "php${ver}-igbinary" > /dev/null
            continue
        fi
        if [[ "${lists_refreshed}" -eq 0 ]]; then
            apt_update_with_retry > /dev/null || return 1
            lists_refreshed=1
        fi
        echo "Installing php${ver}-igbinary..."
        if DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
            -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "php${ver}-igbinary" > /dev/null; then
            if systemctl is-active --quiet "php${ver}-fpm"; then
                systemctl reload "php${ver}-fpm"
            fi
        else
            echo "Error: Installing php${ver}-igbinary failed." >&2
            failures=1
        fi
    done < <(get_installed_php_versions)
    return "${failures}"
}


# ----------------------------------------------------------------
# True when the feed location of a fcgi-cached.conf has a rewrite with "break" before its
# php-fpm.conf, so the "if" there that removes cookies from cached responses never runs
# Usage: nginx_feed_skips_cookie_rule <fcgi-cached.conf>
function nginx_feed_skips_cookie_rule() {
    awk '
        /^[[:space:]]*location[[:space:]]+@es_feed[[:space:]]*[{]/ { feed = 1; next }
        feed && /^[[:space:]]*[}]/ { exit }
        feed && /^[[:space:]]*rewrite[[:space:]].*[[:space:]]break;/ { rewrite = 1 }
        feed && /^[[:space:]]*include[[:space:]].*php-fpm[.]conf;/ { found = rewrite; exit }
        END { exit !found }
    ' "$1"
}


# ----------------------------------------------------------------
# Nginx: cached feeds and sitemaps never hand one visitor's cookie to another
#
# The feed location (since 2026-11-08) ran "rewrite ... break" before it included php-fpm.conf.
# "break" skips every later "if" in a location, and so the one that removes cookies from cached
# responses. This moves the rewrite below the include, tests the configuration, and reloads
# Nginx; feeds that are cached already are then served without their cookie too. Anything else
# in the file stays as it is. When Nginx's test fails, the file is put back.
function migrate_nginx_feed_cookies() {
    local conf="${ES_NGINX_GLOBALS:-/etc/nginx/globals}/fcgi-cached.conf"
    local backup="${conf}.pre-feed-cookies"

    [[ -f "${conf}" ]] || return 0
    nginx_feed_skips_cookie_rule "${conf}" || return 0

    echo "Nginx: keeping cookies out of cached feeds and sitemaps..."
    cp -p "${conf}" "${backup}" || return 1
    # Written into the file itself, which keeps its owner and mode
    awk '
        /^[[:space:]]*location[[:space:]]+@es_feed[[:space:]]*[{]/ { feed = 1 }
        feed && /^[[:space:]]*[}]/ { feed = 0 }
        feed && !moved && /^[[:space:]]*rewrite[[:space:]].*[[:space:]]break;/ { held = held $0 "\n"; next }
        { print }
        feed && held != "" && /^[[:space:]]*include[[:space:]].*php-fpm[.]conf;/ { printf "%s", held; held = ""; moved = 1 }
    ' "${backup}" > "${conf}"

    if nginx_feed_skips_cookie_rule "${conf}" || ! nginx -t > /dev/null 2>&1; then
        mv -f "${backup}" "${conf}"
        echo "Error: ${conf} could not be changed, so it was put back: cached feeds and sitemaps can still send one visitor's cookie to others. In location @es_feed, move the rewrite line below the php-fpm.conf line, run nginx -t, and reload Nginx." >&2
        return 1
    fi
    rm -f "${backup}"
    systemctl reload nginx
}


# ----------------------------------------------------------------
# Nginx: responses to requests with an Authorization header are never cached
#
# API tools and custom code can use the header to choose what a response shows, and a cached
# copy could then reach another visitor. This adds the $es_http_authorization map to
# map-cache.conf, below the $es_no_cache_setcookie map, and the variable to fastcgi_cache_bypass
# and fastcgi_no_cache in nginx.conf. Then it tests the configuration and reloads Nginx. Copies
# already in the cache stay until they expire; es.cache clears them.
#
# When either nginx.conf line is not EngineScript's own, or Nginx's test fails, both files stay
# as they were and the upgrade fails, so it runs again on the next update. The next Nginx update
# writes EngineScript's files over both (nginx-misc.sh), and the upgrade then finds the change
# in place.
function migrate_nginx_authorization_cache() {
    local root="${ES_NGINX_ROOT:-/etc/nginx}"
    local conf="${root}/nginx.conf" maps="${root}/globals/map-cache.conf" line
    # shellcheck disable=SC2016  # Nginx variables, matched as text
    local bypass='  fastcgi_cache_bypass $skip_cache;' store='  fastcgi_no_cache $skip_cache $es_no_cache_setcookie;'

    [[ -f "${conf}" && -f "${maps}" ]] || return 0
    # shellcheck disable=SC2016  # Nginx variables, matched as text
    if grep -q '^ *fastcgi_cache_bypass .*\$es_http_authorization' "${conf}" \
        && grep -q '^ *fastcgi_no_cache .*\$es_http_authorization' "${conf}" \
        && grep -q '^map \$http_authorization \$es_http_authorization ' "${maps}"; then
        return 0
    fi
    if [[ "$(grep -cxF -e "${bypass}" "${conf}")" != "1" || "$(grep -cxF -e "${store}" "${conf}")" != "1" ]]; then
        echo "Error: the fastcgi_cache_bypass or fastcgi_no_cache line in ${conf} is not EngineScript's own, so nginx.conf and map-cache.conf were left unchanged. Add \$es_http_authorization to both lines and the map from EngineScript's map-cache.conf, or run Update Nginx, which writes EngineScript's files." >&2
        return 1
    fi

    echo "Nginx: requests with an Authorization header skip the FastCGI cache..."
    cp -p "${conf}" "${conf}.pre-authorization" || return 1
    cp -p "${maps}" "${maps}.pre-authorization" || return 1

    # shellcheck disable=SC2016  # Nginx variables, matched as text
    if ! grep -q '^map \$http_authorization \$es_http_authorization ' "${maps}"; then
        # Below the $es_no_cache_setcookie map, as in the current map-cache.conf; at the end when
        # the file does not have that map
        # shellcheck disable=SC2016  # Nginx variables, matched as text
        line="$(awk '/^map \$upstream_http_set_cookie \$es_no_cache_setcookie / { inside = 1 } inside && /^}/ { print NR; exit }' "${maps}")"
        {
            if [[ -n "${line}" ]]; then
                head -n "${line}" "${maps}.pre-authorization"
            else
                cat "${maps}.pre-authorization"
            fi
            cat << 'MAP'

# Requests with an Authorization header skip the FastCGI cache and are never stored
# Used by fastcgi_cache_bypass and fastcgi_no_cache (nginx.conf). API tools and custom code can
# use the header to choose what a response shows, so a cached copy could reach someone else.
# Any value counts, also "0"; an empty header does not.
map $http_authorization $es_http_authorization {
  default                                 1;
  ""                                      0;
}
MAP
            if [[ -n "${line}" ]]; then
                tail -n "+$((line + 1))" "${maps}.pre-authorization"
            fi
        } > "${maps}"
    fi

    # Written into the file itself, which keeps its owner and mode
    awk -v bypass="${bypass}" -v store="${store}" '
        $0 == bypass { sub(/;$/, " $es_http_authorization;") }
        $0 == store { sub(/;$/, " $es_http_authorization;") }
        { print }
    ' "${conf}.pre-authorization" > "${conf}"

    if ! nginx -t > /dev/null 2>&1; then
        mv -f "${conf}.pre-authorization" "${conf}"
        mv -f "${maps}.pre-authorization" "${maps}"
        echo "Error: nginx -t failed, so nginx.conf and map-cache.conf were put back: responses to requests with an Authorization header can still be cached. The next EngineScript update tries again." >&2
        return 1
    fi
    rm -f "${conf}.pre-authorization" "${maps}.pre-authorization"
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
}


# ----------------------------------------------------------------
# Nginx: post-quantum key exchange is preferred even when a client sends a classical key share
#
# "X25519MLKEM768:X25519:P-256:P-384" lets OpenSSL keep a client that sends an X25519 or P-256
# key share first on that group, although it also offers X25519MLKEM768. The "/" in
# "X25519MLKEM768/X25519:P-256:P-384" puts the post-quantum group in a preference group of its
# own, so OpenSSL asks for its key share instead. The same groups are offered either way. The
# line is in sslshared.conf and in the default server, admin.localhost.conf: Nginx takes this list
# from the default server. nginx.conf's "main" log format also gets $ssl_curve (the key exchange
# of each logged request; es.debug counts Cloudflare's), unless that line is not EngineScript's.
#
# When a key exchange line is not EngineScript's own, or Nginx's test fails, every file stays as
# it was and the upgrade fails, so it runs again on the next update; the next Nginx update writes
# EngineScript's files (nginx-misc.sh), and the upgrade then finds the change in place. A line
# that already has the later list of migrate_nginx_key_exchange_p384, which the current files ship,
# is in place too: the "/" preference is part of it.
function migrate_nginx_pq_preference() {
    local root="${ES_NGINX_ROOT:-/etc/nginx}" file
    local shared="${root}/ssl/sslshared.conf" default_server="${root}/admin/admin.localhost.conf" conf="${root}/nginx.conf"
    local old='X25519MLKEM768:X25519:P-256:P-384' new='X25519MLKEM768/X25519:P-256:P-384'
    local later='X25519MLKEM768/P-384/X25519'
    # shellcheck disable=SC2016  # Nginx variables, matched as text
    local old_log="  '\$ssl_protocol \$ssl_cipher';" new_log="  '\$ssl_protocol \$ssl_cipher \$ssl_curve';"
    local -a changed=()

    [[ -f "${shared}" && -f "${default_server}" ]] || return 0
    for file in "${shared}" "${default_server}"; do
        if grep -qE "^[[:space:]]*ssl_ecdh_curve (${new}|${later});$" "${file}"; then
            continue
        fi
        if [[ "$(grep -cE "^[[:space:]]*ssl_ecdh_curve ${old};$" "${file}")" != "1" ]]; then
            echo "Error: the ssl_ecdh_curve line in ${file} is not EngineScript's own, so no file was changed. Set \"ssl_ecdh_curve ${new};\" in sslshared.conf and admin.localhost.conf, or run Update Nginx, which writes EngineScript's files." >&2
            return 1
        fi
        changed+=("${file}")
    done
    if [[ -f "${conf}" ]] && [[ "$(grep -cxF -e "${old_log}" "${conf}")" == "1" ]]; then
        changed+=("${conf}")
    fi
    [[ "${#changed[@]}" -gt 0 ]] || return 0

    echo "Nginx: preferring post-quantum key exchange (X25519MLKEM768)..."
    for file in "${changed[@]}"; do
        cp -p "${file}" "${file}.pre-pq" || return 1
    done
    for file in "${changed[@]}"; do
        # Written into each file itself, which keeps its owner and mode
        awk -v old="${old}" -v new="${new}" -v old_log="${old_log}" -v new_log="${new_log}" '
            $0 == "# X25519MLKEM768 is a hybrid post-quantum key exchange (OpenSSL 3.5 or newer)" {
                print "# X25519MLKEM768 is a hybrid post-quantum key exchange (OpenSSL 3.5 or newer). The \"/\" makes it"
                print "# a group of its own that OpenSSL prefers over the classical ones, so a client that sends an X25519"
                print "# or P-256 key share first but also offers X25519MLKEM768 is asked for that instead (one extra"
                print "# round trip). Cloudflare and current browsers send it first. Admin.localhost.conf, the default"
                print "# server, has the same line: Nginx takes this list from the default server."
                next
            }
            $0 ~ "^[[:space:]]*ssl_ecdh_curve " && index($0, old ";") { sub(old, new) }
            $0 == old_log { $0 = new_log }
            { print }
        ' "${file}.pre-pq" > "${file}"
    done

    if ! nginx -t > /dev/null 2>&1; then
        for file in "${changed[@]}"; do
            mv -f "${file}.pre-pq" "${file}"
        done
        echo "Error: nginx -t failed, so the Nginx files were put back. The next EngineScript update tries again." >&2
        return 1
    fi
    for file in "${changed[@]}"; do
        rm -f "${file}.pre-pq"
    done
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
}


# ----------------------------------------------------------------
# Nginx: P-384 is preferred over X25519, and P-256 is no longer accepted (security)
#
# The NSA's advisory of 2026-12-02 flags elliptic curves other than P-384 and P-521, Chrome asks
# servers to move off P-256, and Firefox now prefers P-384 when it cannot use the hybrid
# post-quantum exchange. "X25519MLKEM768/X25519:P-256:P-384" becomes "X25519MLKEM768/P-384/X25519"
# in sslshared.conf and the default server (admin.localhost.conf): each "/" starts a lower
# preference, so a client gets the hybrid exchange, then P-384, and X25519 only when it supports
# nothing better. X25519 stays as the fallback: Cloudflare offers an origin only the group it found
# there, so a domain last served by an older server can be offered only X25519 for a while. The
# comment above sslshared.conf's line is rewritten when it is EngineScript's.
#
# When a key exchange line is not EngineScript's own, or Nginx's test fails, every file stays as
# it was and the upgrade fails, so it runs again on the next update; the next Nginx update writes
# EngineScript's files (nginx-misc.sh), and the upgrade then finds the change in place.
function migrate_nginx_key_exchange_p384() {
    local root="${ES_NGINX_ROOT:-/etc/nginx}" file
    local shared="${root}/ssl/sslshared.conf" default_server="${root}/admin/admin.localhost.conf"
    local old='X25519MLKEM768/X25519:P-256:P-384' new='X25519MLKEM768/P-384/X25519'
    local -a changed=()

    [[ -f "${shared}" && -f "${default_server}" ]] || return 0
    for file in "${shared}" "${default_server}"; do
        if grep -qE "^[[:space:]]*ssl_ecdh_curve ${new};$" "${file}"; then
            continue
        fi
        if [[ "$(grep -cE "^[[:space:]]*ssl_ecdh_curve ${old};$" "${file}")" != "1" ]]; then
            echo "Error: the ssl_ecdh_curve line in ${file} is not EngineScript's own, so no file was changed. Set \"ssl_ecdh_curve ${new};\" in sslshared.conf and admin.localhost.conf, or run Update Nginx, which writes EngineScript's files." >&2
            return 1
        fi
        changed+=("${file}")
    done
    [[ "${#changed[@]}" -gt 0 ]] || return 0

    echo "Nginx: preferring P-384 over X25519, without P-256, after post-quantum X25519MLKEM768..."
    for file in "${changed[@]}"; do
        cp -p "${file}" "${file}.pre-p384" || return 1
    done
    for file in "${changed[@]}"; do
        # Written into each file itself, which keeps its owner and mode
        awk -v old="${old}" -v new="${new}" '
            $0 == "# X25519MLKEM768 is a hybrid post-quantum key exchange (OpenSSL 3.5 or newer). The \"/\" makes it" {
                print "# X25519MLKEM768 is a hybrid post-quantum key exchange (OpenSSL 3.5 or newer). Each \"/\" starts a"
                print "# lower preference: in TLS 1.3, OpenSSL takes the first group the client supports, and asks for"
                print "# its key share when the client sent another one (one extra round trip). A client gets"
                print "# X25519MLKEM768 if it can, then P-384, the classical curve the NSA'"'"'s advisory of 2026-12-02 keeps,"
                print "# and X25519 only when it supports nothing better. X25519 stays as the fallback: Cloudflare offers"
                print "# an origin only the group it found there, so a domain last served by an older server can be"
                print "# offered only X25519 until Cloudflare checks again. P-256 is not accepted. Admin.localhost.conf,"
                print "# the default server, has the same line: Nginx takes this list from the default server."
                next
            }
            $0 == "# a group of its own that OpenSSL prefers over the classical ones, so a client that sends an X25519" { next }
            $0 == "# or P-256 key share first but also offers X25519MLKEM768 is asked for that instead (one extra" { next }
            $0 == "# round trip). Cloudflare and current browsers send it first. Admin.localhost.conf, the default" { next }
            $0 == "# server, has the same line: Nginx takes this list from the default server." { next }
            $0 ~ "^[[:space:]]*ssl_ecdh_curve " && index($0, old ";") { sub(old, new) }
            { print }
        ' "${file}.pre-p384" > "${file}"
    done

    if ! nginx -t > /dev/null 2>&1; then
        for file in "${changed[@]}"; do
            mv -f "${file}.pre-p384" "${file}"
        done
        echo "Error: nginx -t failed, so the Nginx files were put back. The next EngineScript update tries again." >&2
        return 1
    fi
    for file in "${changed[@]}"; do
        rm -f "${file}.pre-p384"
    done
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
}


# ----------------------------------------------------------------
# Nginx: hidden files (.env, .git/) are refused
#
# Until 2026-12-03 Nginx served hidden files from a site's folder to anyone who asked. This adds
# the hidden-file rule to the $es_uploads_php map in map-cache.conf, below the rule for PHP in
# uploads; nginx-block.conf already answers that map's 2 with a 403. /.well-known/ stays
# reachable. A map without EngineScript's uploads rule is left as it is, with an error. When
# Nginx's test fails, the file is put back. ES_NGINX_GLOBALS overrides /etc/nginx/globals.
function migrate_nginx_block_hidden_files() {
    local maps="${ES_NGINX_GLOBALS:-/etc/nginx/globals}/map-cache.conf"
    local backup="${maps}.pre-hidden-files"
    # The lines as in the current map-cache.conf (awk reads them from the environment, which keeps
    # their backslashes)
    local uploads='  "~*/wp-content/uploads/.*\.(?:php\d*|phtml|phar)$" 2;'
    local hidden='  "~/\.(?!well-known(?:/|$))"             2;'

    [[ -f "${maps}" ]] || return 0
    grep -qxF -e "${hidden}" "${maps}" && return 0
    if [[ "$(grep -cxF -e "${uploads}" "${maps}")" != "1" ]]; then
        echo "Error: ${maps} does not have EngineScript's rule for PHP files in uploads, so it was left unchanged and hidden files such as .env are still served. Add the hidden-file line from EngineScript's map-cache.conf to the \$es_uploads_php map, or run Update Nginx, which writes EngineScript's files." >&2
        return 1
    fi

    echo "Nginx: refusing hidden files such as .env and .git/..."
    cp -p "${maps}" "${backup}" || return 1
    # Written into the file itself, which keeps its owner and mode
    ES_UPLOADS="${uploads}" ES_HIDDEN="${hidden}" awk '
        { print }
        $0 == ENVIRON["ES_UPLOADS"] { print ENVIRON["ES_HIDDEN"] }
    ' "${backup}" > "${maps}"

    if ! grep -qxF -e "${hidden}" "${maps}" || ! nginx -t > /dev/null 2>&1; then
        mv -f "${backup}" "${maps}"
        echo "Error: ${maps} could not be changed, so it was put back: hidden files such as .env are still served. Add the hidden-file line from EngineScript's map-cache.conf to the \$es_uploads_php map, run nginx -t, and reload Nginx." >&2
        return 1
    fi
    rm -f "${backup}"
    systemctl reload nginx
}


# ----------------------------------------------------------------
# Nginx: backup copies, database dumps, logs, and wp-config.php are refused
#
# Until 2026-12-04 Nginx served files such as wp-config.php.bak, backup.sql, and
# wp-content/debug.log to anyone who asked. This adds their rules to the $es_uploads_php map in
# map-cache.conf, below the hidden-file rule; nginx-block.conf already answers that map's 2 with a
# 403. With NGINX_BLOCK_UNSAFE_FILES=1 it also adds that option's six rules to the same map, which
# reads the decoded path: in their old place, the $request_uri map, URL-encoded names and query
# strings got past them. The next Nginx update writes EngineScript's files, which have the rules
# in their new place. A map without EngineScript's hidden-file rule is left as it is, with an
# error. When Nginx's test fails, the file is put back. ES_NGINX_GLOBALS overrides
# /etc/nginx/globals.
function migrate_nginx_block_sensitive_files() {
    local maps="${ES_NGINX_GLOBALS:-/etc/nginx/globals}/map-cache.conf"
    local backup="${maps}.pre-sensitive-files"
    local add_always="" add_unsafe=""
    # The lines as in the current map-cache.conf (awk reads them from the environment, which keeps
    # their backslashes)
    local hidden='  "~/\.(?!well-known(?:/|$))"             2;'
    local wp_config='  "~*/wp-config\.php"                     2;'
    local -a always=(
        '  # Always on: backup and editor copies, database dumps, logs (wp-content/debug.log, the WooCommerce'
        '  # wc-logs folder, PHP error_log files), and wp-config.php or any copy of it.'
        '  "~*(?:~|\.(?:bak|old|orig|save|swp|swo))$" 2;'
        '  "~*\.sql(?:\.(?:gz|bz2|xz|zst|zip))?$"  2;'
        '  "~*(?:\.log|/error_log)$"               2;'
        "${wp_config}"
    )
    # The option's six rules, switched on (nginx-misc.sh removes their # in the same way)
    local -a unsafe=(
        '  # Unsafe files: on because NGINX_BLOCK_UNSAFE_FILES=1 in the install options'
        '  "~*\.(?:asc|aspx?|bak|bash|bat|blade(\.php)?|cfg|cgi|cmd|conf|csh|dll|dump|engine|env|exe|git(ignore)?|hg|inc|info|ini|install|jsp|log|lua|make|md|mdb|module|old|orig(inal)?|out|pem|pl|po|profile|py|rdf|save|sh|svn|swo|swp|test|theme|tpl|twig|woa|xtmpl)$" 2;'
        '  "~*(Gemfile|Gruntfile|auth|composer|composer/installed|package|package-lock|yarn)\.(?:json|lock)$" 2;'
        '  "~*(changelog|example|installation|legalnotice|license|readme|wp-config)\.(?:html?|md|php|rst|txt)$" 2;'
        '  "~*gems\.(?:rb|locked)?$"               2;'
        '  "~*/wp-content/updraft/"                2;  # Updraft'
        '  "~*/wp-content/uploads/.*\.(?:js|[ps]?html?|swf|tpl)$" 2;'
    )

    [[ -f "${maps}" ]] || return 0
    grep -qxF -e "${wp_config}" "${maps}" || add_always="$(printf '%s\n' "${always[@]}")"
    # The option's first rule, switched on, inside the map on $uri
    if [[ "${NGINX_BLOCK_UNSAFE_FILES:-0}" == "1" ]] \
        && ! sed -n '/^map \$uri \$es_uploads_php {$/,/^}$/p' "${maps}" | grep -qxF -e "${unsafe[1]}"; then
        add_unsafe="$(printf '%s\n' "${unsafe[@]}")"
    fi
    [[ -z "${add_always}" && -z "${add_unsafe}" ]] && return 0
    if [[ "$(grep -cxF -e "${hidden}" "${maps}")" != "1" ]]; then
        echo "Error: ${maps} does not have EngineScript's rule for hidden files, so it was left unchanged and backup copies, database dumps, and logs are still served. Run Update Nginx, which writes EngineScript's files." >&2
        return 1
    fi

    echo "Nginx: refusing backup copies, database dumps, logs, and wp-config.php..."
    cp -p "${maps}" "${backup}" || return 1
    # Written into the file itself, which keeps its owner and mode. The new rules follow the
    # hidden-file rule; the option's rules follow the last always-on rule.
    ES_HIDDEN="${hidden}" ES_WP_CONFIG="${wp_config}" ES_ALWAYS="${add_always}" ES_UNSAFE="${add_unsafe}" awk '
        BEGIN {
            n_always = split(ENVIRON["ES_ALWAYS"], always, "\n")
            n_unsafe = split(ENVIRON["ES_UNSAFE"], unsafe, "\n")
        }
        { print }
        $0 == ENVIRON["ES_HIDDEN"] && n_always {
            for (i = 1; i <= n_always; i++) print always[i]
            for (i = 1; i <= n_unsafe; i++) print unsafe[i]
        }
        $0 == ENVIRON["ES_WP_CONFIG"] && !n_always {
            for (i = 1; i <= n_unsafe; i++) print unsafe[i]
        }
    ' "${backup}" > "${maps}"

    if ! grep -qxF -e "${wp_config}" "${maps}" \
        || { [[ -n "${add_unsafe}" ]] && ! grep -qxF -e "${unsafe[1]}" "${maps}"; } \
        || ! nginx -t > /dev/null 2>&1; then
        mv -f "${backup}" "${maps}"
        echo "Error: ${maps} could not be changed, so it was put back: backup copies, database dumps, and logs are still served. Run Update Nginx, which writes EngineScript's files, or add the rules from EngineScript's map-cache.conf to the \$es_uploads_php map, run nginx -t, and reload Nginx." >&2
        return 1
    fi
    rm -f "${backup}"
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
}


# ----------------------------------------------------------------
# Nginx: TLS 1.3 early data (0-RTT) is refused, and Cloudflare's Early-Data header reaches PHP
#
# Until 2026-12-04 nginx.conf had "ssl_early_data on", although only Cloudflare connects and
# Cloudflare's 0-RTT ends at Cloudflare; Nginx would have accepted a replayed copy of early data.
# fastcgi-modified.conf set HTTP_EARLY_DATA itself (from a map in map-cache.conf, earlier from
# $ssl_early_data), which replaces the header Cloudflare sends. This turns early data off and
# removes that line, so Nginx passes Cloudflare's own "Early-Data: 1" to PHP. The map it used is
# left in map-cache.conf, unused, until the next Nginx update writes EngineScript's files. A line
# that is not EngineScript's own is left as it is, with an error. When Nginx's test fails, the
# files are put back. ES_NGINX_ROOT overrides /etc/nginx.
function migrate_nginx_early_data_off() {
    local root="${ES_NGINX_ROOT:-/etc/nginx}"
    local conf="${root}/nginx.conf" fcgi="${root}/globals/fastcgi-modified.conf"
    local file changed=()
    local -a conf_comment=(
        '  # TLS 1.3 early data (0-RTT) is refused. Only Cloudflare connects, and Cloudflare'"'"'s 0-RTT ends at'
        '  # Cloudflare, so nothing sends early data here; Nginx would accept a replayed copy of it, and'
        '  # WordPress does not check for replays. A visitor'"'"'s 0-RTT request that Cloudflare accepts arrives'
        '  # as a normal request with "Early-Data: 1", which reaches PHP as HTTP_EARLY_DATA.'
        '  ssl_early_data off;'
    )
    local -a fcgi_comment=(
        '# TLS 1.3 early data (0-RTT): no fastcgi_param here. Nginx passes the request'"'"'s own headers to'
        '# PHP, so Cloudflare'"'"'s "Early-Data: 1" on a visitor'"'"'s 0-RTT request reaches PHP as'
        '# HTTP_EARLY_DATA, as RFC 8470 asks (the header must not be dropped on the way). An application'
        '# can answer such a request with 425 Too Early. A fastcgi_param HTTP_EARLY_DATA line would'
        '# replace Cloudflare'"'"'s header.'
    )
    local fcgi_param_re='^fastcgi_param[[:space:]]+HTTP_EARLY_DATA[[:space:]]'

    [[ -f "${conf}" ]] || return 0
    if ! grep -qx '  ssl_early_data off;' "${conf}"; then
        if [[ "$(grep -cx '  ssl_early_data on;' "${conf}")" != "1" ]]; then
            echo "Error: the ssl_early_data line in ${conf} is not EngineScript's own, so it was left unchanged. Set it to \"ssl_early_data off;\", or run Update Nginx, which writes EngineScript's files." >&2
            return 1
        fi
        changed+=("${conf}")
    fi
    if [[ -f "${fcgi}" ]] && grep -qE "${fcgi_param_re}" "${fcgi}"; then
        changed+=("${fcgi}")
    fi
    [[ "${#changed[@]}" -eq 0 ]] && return 0

    echo "Nginx: refusing TLS 1.3 early data, and passing Cloudflare's Early-Data header to PHP..."
    for file in "${changed[@]}"; do
        cp -p "${file}" "${file}.pre-early-data" || return 1
    done
    # Written into the files themselves, which keeps their owner and mode. awk reads the new lines
    # from the environment, which keeps them as they are.
    if [[ " ${changed[*]} " == *" ${conf} "* ]]; then
        ES_LINES="$(printf '%s\n' "${conf_comment[@]}")" awk '
            BEGIN { n = split(ENVIRON["ES_LINES"], lines, "\n") }
            # The comment above the old line goes with it
            $0 == "  # SSL Early Data" { held = $0; next }
            $0 == "  ssl_early_data on;" { held = ""; for (i = 1; i <= n; i++) print lines[i]; next }
            held != "" { print held; held = "" }
            { print }
        ' "${conf}.pre-early-data" > "${conf}"
    fi
    if [[ " ${changed[*]} " == *" ${fcgi} "* ]]; then
        ES_LINES="$(printf '%s\n' "${fcgi_comment[@]}")" ES_PARAM_RE="${fcgi_param_re}" awk '
            BEGIN { n = split(ENVIRON["ES_LINES"], lines, "\n") }
            # EngineScript'"'"'s comments above the line (this one and earlier ones) go with it
            /^# TLS 1\.3 Early Data \(0-RTT\) replay protection$/ ||
            /^# Applications should return 425 Too Early for non-idempotent requests/ ||
            /^# \$es_early_data \(map-cache\.conf\) is 1 for Cloudflare/ ||
            /^# on this server'"'"'s own TLS connection; a plain \$ssl_early_data hid/ { held[++h] = $0; next }
            $0 ~ ENVIRON["ES_PARAM_RE"] { h = 0; for (i = 1; i <= n; i++) print lines[i]; next }
            { for (i = 1; i <= h; i++) print held[i]; h = 0; print }
            END { for (i = 1; i <= h; i++) print held[i] }
        ' "${fcgi}.pre-early-data" > "${fcgi}"
    fi

    if ! grep -qx '  ssl_early_data off;' "${conf}" || { [[ -f "${fcgi}" ]] && grep -qE "${fcgi_param_re}" "${fcgi}"; } \
        || ! nginx -t > /dev/null 2>&1; then
        for file in "${changed[@]}"; do
            mv -f "${file}.pre-early-data" "${file}"
        done
        echo "Error: Nginx's files could not be changed, so they were put back: TLS 1.3 early data is still accepted. Set \"ssl_early_data off;\" in ${conf}, remove the HTTP_EARLY_DATA line from ${fcgi}, run nginx -t, and reload Nginx." >&2
        return 1
    fi
    for file in "${changed[@]}"; do
        rm -f "${file}.pre-early-data"
    done
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
}


# ----------------------------------------------------------------
# acme.sh: the pinned, signed release, without its daily self-upgrade
#
# Until 2026-12-04 servers installed acme.sh from get.acme.sh and let it upgrade itself every
# day, from its unsigned master branch. This installs the release in ACME_SH_VER from its signed
# git tag and turns the self-upgrade off (update_acme_sh_release); the daily maintenance does the
# same from now on. ES_ACME_HOME overrides /root/.acme.sh.
function migrate_acme_sh_release() {
    update_acme_sh_release "${ES_ACME_HOME:-/root/.acme.sh}"
}


# ----------------------------------------------------------------
# Site certificates: an ECDSA P-384 key, new at each renewal
#
# Sites created before 2026-12-04 have ECDSA P-256 keys (P-384 with HIGH_SECURITY_SSL=1), and
# acme.sh kept each site's key for good. This sets each site's acme.sh settings to a P-384 key
# (Le_Keylength) and a new key at every renewal (Le_ForceNewDomainKey, which
# --always-force-new-domain-key saves), as vhost creation now does. acme.sh reads both from the
# site's file when it renews, so the next renewal, within about 30 days, issues the certificate
# for a new P-384 key. ES_ACME_HOME overrides /root/.acme.sh.
function migrate_acme_p384_keys() {
    local home="${ES_ACME_HOME:-/root/.acme.sh}" conf dir domain failures=0

    for conf in "${home}"/*_ecc/*.conf; do
        dir="${conf%/*}"
        domain="${dir##*/}"
        domain="${domain%_ecc}"
        [[ -f "${conf}" && "${conf}" == "${dir}/${domain}.conf" ]] || continue
        if grep -qx "Le_Keylength='ec-384'" "${conf}" && grep -qx "Le_ForceNewDomainKey='1'" "${conf}"; then
            continue
        fi
        echo "${domain}: the next certificate renewal uses a new ECDSA P-384 key..."
        # Written into the file itself, which keeps its owner and mode (root only)
        if ! sed -i -e '/^Le_Keylength=/d' -e '/^Le_ForceNewDomainKey=/d' "${conf}" \
            || ! printf "Le_Keylength='ec-384'\nLe_ForceNewDomainKey='1'\n" >> "${conf}"; then
            echo "Error: could not change ${conf}; ${domain} keeps its current key at the next renewal." >&2
            failures=1
        fi
    done
    return "${failures}"
}


# ----------------------------------------------------------------
# Install options: HIGH_SECURITY_SSL is gone
#
# The option only chose the key of new sites' certificates (P-384 instead of P-256). Every site now
# gets a P-384 key, so the option and its description are removed from the options file. Other
# lines are kept. ENGINESCRIPT_INSTALL_OPTIONS_FILE overrides the file.
function remove_high_security_ssl_option() {
    local options_file="${ENGINESCRIPT_INSTALL_OPTIONS_FILE:-/home/EngineScript/enginescript-install-options.txt}"
    local backup

    [[ -f "${options_file}" ]] && grep -q '^HIGH_SECURITY_SSL=' "${options_file}" || return 0
    echo "Removing HIGH_SECURITY_SSL from ${options_file} (every site now gets a P-384 key)..."
    backup="${options_file}.pre-high-security-ssl"
    cp -p "${options_file}" "${backup}" || return 1
    # The block from its heading to the option, when the heading is there; otherwise the option alone
    awk '
        /^## High Security SSL ##$/ { held = 1; block = $0; next }
        held && /^HIGH_SECURITY_SSL=/ { held = 0; block = ""; skip_blank = 1; next }
        held && /^(#|$)/ { block = block "\n" $0; next }
        held { print block; held = 0; block = "" }
        /^HIGH_SECURITY_SSL=/ { next }
        skip_blank && /^$/ { skip_blank = 0; next }
        { skip_blank = 0; print }
        END { if (held) print block }
    ' "${backup}" > "${options_file}" || { mv -f "${backup}" "${options_file}"; return 1; }
    if grep -q '^HIGH_SECURITY_SSL=' "${options_file}"; then
        mv -f "${backup}" "${options_file}"
        echo "Error: HIGH_SECURITY_SSL could not be removed from ${options_file}; it no longer does anything." >&2
        return 1
    fi
    rm -f "${backup}"
}


# ----------------------------------------------------------------
# Shell prompt: systemd's terminal context codes off
#
# Ubuntu 26.04's systemd marks every shell prompt with terminal codes (OSC 3008) that many SSH
# clients print as text. New installs turn them off in setup.sh; this does the same once on
# servers installed before (disable_systemd_osc_context, which changes nothing on Ubuntu 24.04).
# It runs once only, so a server owner who turns the codes back on keeps them.
function migrate_systemd_osc_context_off() {
    disable_systemd_osc_context
}


# ----------------------------------------------------------------
# Nginx: no redirect is cached
#
# nginx.conf kept 301 and 302 redirects out of the FastCGI cache, but 303, 307, and 308 fell
# under "fastcgi_cache_valid any 10s", so a plugin's redirect for one visitor (by language or
# location) could reach others for 10 seconds. This adds them to the 301 302 line, tests the
# configuration, and reloads Nginx. A line that is not EngineScript's own is left as it is, with
# an error. When Nginx's test fails, the file is put back. ES_NGINX_ROOT overrides /etc/nginx.
function migrate_nginx_redirects_uncached() {
    local conf="${ES_NGINX_ROOT:-/etc/nginx}/nginx.conf"
    local backup="${conf}.pre-redirects"
    local old='  fastcgi_cache_valid 301 302 0;' new='  fastcgi_cache_valid 301 302 303 307 308 0;'

    [[ -f "${conf}" ]] || return 0
    grep -qxF -e "${new}" "${conf}" && return 0
    if [[ "$(grep -cxF -e "${old}" "${conf}")" != "1" ]]; then
        echo "Error: the fastcgi_cache_valid line for redirects in ${conf} is not EngineScript's own, so it was left unchanged. Add 303 307 308 to it, or run Update Nginx, which writes EngineScript's files." >&2
        return 1
    fi

    echo "Nginx: no redirect is cached (303, 307, and 308 too)..."
    cp -p "${conf}" "${backup}" || return 1
    # Written into the file itself, which keeps its owner and mode
    ES_OLD="${old}" ES_NEW="${new}" awk '
        $0 == ENVIRON["ES_OLD"] {
            print "  # Redirects are never cached: a plugin'"'"'s redirect can depend on the visitor (language, location)"
            print ENVIRON["ES_NEW"]
            next
        }
        { print }
    ' "${backup}" > "${conf}"

    if ! grep -qxF -e "${new}" "${conf}" || ! nginx -t > /dev/null 2>&1; then
        mv -f "${backup}" "${conf}"
        echo "Error: ${conf} could not be changed, so it was put back: 303, 307, and 308 redirects can still be cached for 10 seconds. Add them to the fastcgi_cache_valid 301 302 0 line, run nginx -t, and reload Nginx." >&2
        return 1
    fi
    rm -f "${backup}"
    systemctl reload nginx
}


# ----------------------------------------------------------------
# Nginx: a missing PHP file gets Nginx's 404, without starting PHP
#
# php-fpm.conf's "try_files" never ran for requests that may be cached: the "if" that removes
# their cookies replaces the location's settings when it matches, and try_files is not among
# them. So a request for a PHP file that does not exist reached PHP-FPM ("No input file
# specified."). This adds the $es_php_script map to map-cache.conf (below the $es_uploads_php map,
# or at the end) and the "if (!-f $es_php_script) { return 404; }" block to the top of
# php-fpm.conf, tests the configuration, and reloads Nginx when it runs. When Nginx's test fails,
# both files are put back. ES_NGINX_GLOBALS overrides /etc/nginx/globals.
function migrate_nginx_php_missing_404() {
    local globals="${ES_NGINX_GLOBALS:-/etc/nginx/globals}"
    local php="${globals}/php-fpm.conf" maps="${globals}/map-cache.conf" line

    [[ -f "${php}" && -f "${maps}" ]] || return 0
    # shellcheck disable=SC2016  # Nginx variables, matched as text
    if grep -qx 'if (!-f \$es_php_script) {' "${php}" && grep -q '^map \$uri \$es_php_script ' "${maps}"; then
        return 0
    fi

    echo "Nginx: a missing PHP file gets Nginx's 404, without starting PHP..."
    cp -p "${php}" "${php}.pre-missing-404" || return 1
    cp -p "${maps}" "${maps}.pre-missing-404" || return 1

    # shellcheck disable=SC2016  # Nginx variables, matched as text
    if ! grep -q '^map \$uri \$es_php_script ' "${maps}"; then
        # Below the $es_uploads_php map, as in the current map-cache.conf; at the end when the file
        # does not have that map
        # shellcheck disable=SC2016  # Nginx variables, matched as text
        line="$(awk '/^map \$uri \$es_uploads_php / { inside = 1 } inside && /^}/ { print NR; exit }' "${maps}")"
        {
            if [[ -n "${line}" ]]; then
                head -n "${line}" "${maps}.pre-missing-404"
            else
                cat "${maps}.pre-missing-404"
            fi
            cat << 'MAP'

# The file php-fpm.conf checks before PHP starts: the requested .php file, so a missing one gets
# Nginx's own 404. The feed location also includes php-fpm.conf, before it hands the request to
# WordPress's index.php, so any other address checks index.php.
map $uri $es_php_script {
  default                                 $document_root/index.php;
  "~\.php$"                               $request_filename;
}
MAP
            if [[ -n "${line}" ]]; then
                tail -n "+$((line + 1))" "${maps}.pre-missing-404"
            fi
        } > "${maps}"
    fi

    # shellcheck disable=SC2016  # Nginx variables, matched as text
    if ! grep -qx 'if (!-f \$es_php_script) {' "${php}"; then
        # At the top, before anything else in the file can end the rewrite rules
        {
            cat << 'PHP'
# A missing PHP file gets Nginx's own 404, without starting PHP ($es_php_script, map-cache.conf).
# The try_files below does not run while the cookie "if" further down matches, which is every
# request that may be cached. An "if" that only returns is the kind Nginx documents as safe here.
if (!-f $es_php_script) {
  return 404;
}

PHP
            cat "${php}.pre-missing-404"
        } > "${php}"
    fi

    if ! nginx -t > /dev/null 2>&1; then
        mv -f "${php}.pre-missing-404" "${php}"
        mv -f "${maps}.pre-missing-404" "${maps}"
        echo "Error: nginx -t failed, so php-fpm.conf and map-cache.conf were put back: a missing PHP file still reaches PHP. The next EngineScript update tries again." >&2
        return 1
    fi
    rm -f "${php}.pre-missing-404" "${maps}.pre-missing-404"
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
}


# ----------------------------------------------------------------
# Install PHP's SOAP extension on existing installs
#
# SOAP is in the standard PHP package list since 2026-11-27 (get_php_packages_array): shipping
# and payment connectors call SOAP APIs (WooCommerce's FedEx rates, for example), and Site Health
# asks for it. php.ini already holds its settings, and its WSDL cache folder already exists
# (php-install.sh, set_php_permissions). This installs it for each installed PHP version and
# reloads that version's PHP-FPM, so the sites can use it. PHP's packages must all be the same
# build, so apt can update the rest of PHP with it. As for igbinary, dpkg is told to keep
# EngineScript's configuration files.
#
# apt's package lists are refreshed first (apt_update_with_retry), once and only when a package
# is missing: the PHP repository keeps only its latest builds, so an install from lists older
# than its latest release asks for a file it no longer serves (404 Not Found). When the lists
# cannot be refreshed, nothing is installed and the upgrade runs again on the next update.
function ensure_php_soap() {
    local ver failures=0 lists_refreshed=0
    while IFS= read -r ver; do
        [[ -n "${ver}" ]] || continue
        package_is_installed "php${ver}-soap" && continue
        if [[ "${lists_refreshed}" -eq 0 ]]; then
            apt_update_with_retry > /dev/null || return 1
            lists_refreshed=1
        fi
        echo "Installing php${ver}-soap..."
        if DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
            -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "php${ver}-soap" > /dev/null; then
            if systemctl is-active --quiet "php${ver}-fpm"; then
                systemctl reload "php${ver}-fpm"
            fi
        else
            echo "Error: Installing php${ver}-soap failed." >&2
            failures=1
        fi
    done < <(get_installed_php_versions)
    return "${failures}"
}


# ----------------------------------------------------------------
# Turn off PHP's session upload progress on existing installs
#
# session.upload_progress writes data from any upload request into a PHP session file, a known
# step in attacks that include session files, and WordPress does not use it. php.ini from the
# repo only reaches a server on a PHP install or version switch, so this sets
# session.upload_progress.enabled = Off in each installed version's PHP-FPM php.ini, tests the
# configuration, and reloads PHP-FPM. ES_PHP_ETC overrides /etc/php (for tests).
function migrate_php_upload_progress() {
    local ini ver failures=0
    for ini in "${ES_PHP_ETC:-/etc/php}"/*/fpm/php.ini; do
        [[ -f "${ini}" ]] || continue
        grep -qiE '^[[:space:]]*session\.upload_progress\.enabled[[:space:]]*=[[:space:]]*"?(off|0|false|no)"?[[:space:]]*$' "${ini}" && continue
        ver="$(basename "$(dirname "$(dirname "${ini}")")")"

        echo "Turning off session upload progress for PHP ${ver}..."
        cp -p "${ini}" "${ini}.pre-upload-progress"
        if grep -qE '^[[:space:]]*session\.upload_progress\.enabled[[:space:]]*=' "${ini}"; then
            sed -i -E 's/^[[:space:]]*session\.upload_progress\.enabled[[:space:]]*=.*/session.upload_progress.enabled = Off/' "${ini}"
        elif grep -qE '^;[[:space:]]*session\.upload_progress\.enabled[[:space:]]*=' "${ini}"; then
            sed -i -E '0,/^;[[:space:]]*session\.upload_progress\.enabled[[:space:]]*=.*/s//session.upload_progress.enabled = Off/' "${ini}"
        elif grep -q '^\[Session\]' "${ini}"; then
            sed -i '/^\[Session\]/a session.upload_progress.enabled = Off' "${ini}"
        else
            echo "session.upload_progress.enabled = Off" >> "${ini}"
        fi

        if ! "php-fpm${ver}" -t > /dev/null 2>&1; then
            echo "Error: php-fpm${ver} -t failed; kept the previous php.ini." >&2
            mv -f "${ini}.pre-upload-progress" "${ini}"
            failures=1
            continue
        fi
        rm -f "${ini}.pre-upload-progress"

        # A reload (graceful restart) starts new workers with the changed php.ini
        if systemctl is-active --quiet "php${ver}-fpm"; then
            systemctl reload "php${ver}-fpm"
        fi
    done
    return "${failures}"
}



# Existing servers: at least REDIS_MIN_DATABASES databases, and every site on its own number.
# Earlier versions numbered sites by the site count, so a site added after a removal could share
# a number with another site. The first site (in directory order) keeps a shared number; the
# others move to free numbers, which only empties their object cache.
function migrate_redis_databases() {
    local count number wp_config failures=0
    local -a moves=() old_keys=()
    local -A taken=()

    [[ -f "${ES_REDIS_CONF:-/etc/redis/redis.conf}" ]] || return 0
    count="$(get_redis_database_count)"
    [[ "${count}" =~ ^[0-9]+$ ]] || return 0

    if (( count < REDIS_MIN_DATABASES )); then
        echo "Raising the number of Redis databases from ${count} to ${REDIS_MIN_DATABASES}..."
        set_redis_database_count "${REDIS_MIN_DATABASES}"
        count="${REDIS_MIN_DATABASES}"
    fi

    while read -r number wp_config; do
        if (( number < count )) && [[ -z "${taken[${number}]:-}" ]]; then
            taken["${number}"]=1
        else
            moves+=("${wp_config}")
        fi
    done < <(list_site_redis_databases)

    for wp_config in "${moves[@]}"; do
        echo "Moving a site that shared its Redis database (or used one out of range) to a free one:"
        old_keys+=("$(get_site_redis_keys "${wp_config}")")
        assign_site_redis_database "${wp_config}" || failures=1
    done
    if [[ "${#moves[@]}" -gt 0 ]]; then
        clear_moved_redis_keys "${old_keys[@]}"
    fi
    return "${failures}"
}

# Existing servers: every site on its own Redis key prefix. Earlier versions used the first five
# letters of the domain, which example.com and example.org share. A prefix that is missing,
# empty, or shared is replaced; the first site (in directory order) keeps a shared one. The
# database numbers are checked first, because sites without a number count as using database 0.
# A changed prefix only empties that site's object cache.
function migrate_redis_prefixes() {
    local wp_config domain prefix seen=$'\n' failures=0
    local -a moves=() cleared_keys=()

    [[ -f "${ES_REDIS_CONF:-/etc/redis/redis.conf}" ]] || return 0
    migrate_redis_databases || failures=1

    for wp_config in "${ES_SITES_ROOT:-/var/www/sites}"/*/html/wp-config.php; do
        [[ -f "${wp_config}" ]] || continue
        prefix="$(get_site_redis_prefix "${wp_config}")"
        if [[ -z "${prefix//[[:space:]]/}" || "${prefix}" == "SEDREDISPREFIX" || "${seen}" == *$'\n'"${prefix}"$'\n'* ]]; then
            moves+=("${wp_config}")
        else
            seen+="${prefix}"$'\n'
        fi
    done

    for wp_config in "${moves[@]}"; do
        domain="${wp_config%/html/wp-config.php}"
        domain="${domain##*/}"
        if ! prefix="$(new_site_redis_prefix "${domain}" "${wp_config}")"; then
            failures=1
            continue
        fi
        cleared_keys+=("$(get_site_redis_keys "${wp_config}")")
        set_site_redis_constant "${wp_config}" WP_REDIS_PREFIX "'${prefix}'"
        if [[ "$(get_site_redis_prefix "${wp_config}")" != "${prefix}" ]]; then
            echo "Error: Could not set WP_REDIS_PREFIX in ${wp_config}. Give the site a prefix no other site uses." >&2
            failures=1
            continue
        fi
        cleared_keys+=("$(get_site_redis_keys "${wp_config}")")
        echo "Redis key prefix ${prefix}: ${domain} (it had none, or shared one with another site)"
    done
    if [[ "${#moves[@]}" -gt 0 ]]; then
        clear_moved_redis_keys "${cleared_keys[@]}"
    fi
    return "${failures}"
}

# After sites moved to another Redis database or key prefix: PHP-FPM reloads, so no process goes
# on with the old wp-config.php from OPcache, and the keys given are deleted. Sites that shared
# them may have put each other's values there.
# Usage: clear_moved_redis_keys "<number> <start of the key names>"... (get_site_redis_keys)
function clear_moved_redis_keys() {
    local entry
    if systemctl is-active --quiet "php${PHP_VER}-fpm"; then
        systemctl reload "php${PHP_VER}-fpm"
    fi
    for entry in "$@"; do
        [[ -n "${entry}" ]] && delete_redis_keys "${entry%% *}" "${entry#* }"
    done
    return 0
}

# Existing servers: FLUSHDB and FLUSHALL (the Redis Object Cache plugin's and the control panel's
# cache buttons) free memory in the background instead of blocking Redis for every site
# (lazyfree-lazy-user-flush). Added after lazyfree-lazy-user-del unless the file already sets
# it, and applied to the running Redis, which can change it without a restart.
function migrate_redis_lazy_user_flush() {
    local redis_conf="${ES_REDIS_CONF:-/etc/redis/redis.conf}"

    [[ -f "${redis_conf}" ]] || return 0
    grep -q '^lazyfree-lazy-user-flush[[:space:]]' "${redis_conf}" && return 0

    echo "Redis: freeing memory in the background on cache flushes (lazyfree-lazy-user-flush)..."
    if grep -q '^lazyfree-lazy-user-del[[:space:]]' "${redis_conf}"; then
        sed -i '/^lazyfree-lazy-user-del[[:space:]]/a lazyfree-lazy-user-flush yes' "${redis_conf}"
    else
        echo "lazyfree-lazy-user-flush yes" >> "${redis_conf}"
    fi
    if [[ "$(redis-cli -s /run/redis/redis-server.sock CONFIG SET lazyfree-lazy-user-flush yes 2> /dev/null)" != "OK" ]]; then
        echo "Redis is not running; the setting applies when it starts."
    fi
}

# Existing servers: Redis stops listening on TCP (port 0 in redis.conf). WordPress, the control
# panel, and EngineScript's scripts reach it through its socket; over TCP, any local process
# could read or empty every site's cache without a password. The one-time upgrades run before
# the new control panel is copied, so this changes the file only: the panel's installer applies
# it to the running Redis afterwards (apply_redis_port_setting), and Redis reads it when it
# next starts.
function migrate_redis_tcp_off() {
    local redis_conf="${ES_REDIS_CONF:-/etc/redis/redis.conf}"

    [[ -f "${redis_conf}" ]] || return 0
    grep -qE '^port[[:space:]]+0[[:space:]]*$' "${redis_conf}" && return 0

    echo "Redis: turning off its TCP port (port 0); everything reaches it through its socket."
    if grep -qE '^port[[:space:]]' "${redis_conf}"; then
        sed -i -E 's/^port[[:space:]].*/port 0/' "${redis_conf}"
    else
        echo "port 0" >> "${redis_conf}"
    fi
    grep -qE '^port[[:space:]]+0[[:space:]]*$' "${redis_conf}"
}

# ----------------------------------------------------------------
# Keep WordPress's Cache-Control on PHP responses
#
# The site-wide "expires" replaced the Cache-Control that WordPress sends for logged-in pages,
# wp-admin, wp-login.php, and REST responses ("no-cache, must-revalidate, max-age=0, no-store,
# private") with just "no-cache", so a shared cache could store a logged-in page. The next Nginx
# update brings the fix with the rest of the configuration; this adds it now: the
# $es_php_expires map in map-expires.conf and "expires $es_php_expires" in php-fpm.conf. Nginx
# reloads only when its configuration test passes; otherwise both files are put back.
function migrate_nginx_php_cache_control() {
    local globals="${ES_NGINX_GLOBALS:-/etc/nginx/globals}"
    local maps="${globals}/map-expires.conf" php="${globals}/php-fpm.conf" line

    [[ -f "${maps}" && -f "${php}" ]] || return 0
    # shellcheck disable=SC2016  # Nginx variables, matched as text
    grep -q 'expires \$es_php_expires;' "${php}" && return 0

    echo "Nginx: logged-in pages keep WordPress's Cache-Control (private, no-store)..."
    cp -p "${maps}" "${maps}.pre-cache-control"
    cp -p "${php}" "${php}.pre-cache-control"

    # shellcheck disable=SC2016  # Nginx variables, matched as text
    if ! grep -q 'map \$upstream_http_cache_control \$es_php_expires' "${maps}"; then
        cat >> "${maps}" << 'MAP'

# For PHP responses (php-fpm.conf): the content-type lifetime above only when PHP sent no
# Cache-Control of its own. WordPress sends "no-cache, must-revalidate, max-age=0, no-store,
# private" for logged-in pages, wp-admin, wp-login.php, and REST responses, and "expires" would
# otherwise replace it with just "no-cache".
map $upstream_http_cache_control $es_php_expires {
  ""                                      $expires;
  default                                 off;
}
MAP
    fi

    # Before the FastCGI cache key, as in the current php-fpm.conf
    line="$(grep -n -m 1 -e '^# FastCGI cache key$' -e '^fastcgi_cache_key ' "${php}" | cut -d: -f1)"
    if [[ -z "${line}" ]]; then
        echo "Error: ${php} has no fastcgi_cache_key line; left unchanged." >&2
        mv -f "${maps}.pre-cache-control" "${maps}"
        mv -f "${php}.pre-cache-control" "${php}"
        return 1
    fi
    {
        head -n "$((line - 1))" "${php}.pre-cache-control"
        echo "# Keep the Cache-Control that WordPress sends (private, no-store for logged-in pages); the"
        echo "# content-type lifetimes apply only to responses without one (map-expires.conf)"
        echo "expires \$es_php_expires;"
        echo ""
        tail -n "+${line}" "${php}.pre-cache-control"
    } > "${php}"

    if ! nginx -t > /dev/null 2>&1; then
        echo "Error: nginx -t failed; kept the previous map-expires.conf and php-fpm.conf." >&2
        mv -f "${maps}.pre-cache-control" "${maps}"
        mv -f "${php}.pre-cache-control" "${php}"
        return 1
    fi
    rm -f "${maps}.pre-cache-control" "${php}.pre-cache-control"
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
}

# ----------------------------------------------------------------
# Install fail2ban on servers set up before it was part of the install
#
# fail2ban bans an address for an hour after 5 failed SSH logins within 10 minutes. New installs
# get it in the tools step; existing servers only got it from Update Server Tools. Servers that
# already have it are left alone.
function install_fail2ban() {
    package_is_installed fail2ban && return 0
    echo "Installing fail2ban (bans addresses after repeated failed SSH logins)..."
    "${ES_FAIL2BAN_SCRIPT:-/usr/local/bin/enginescript/scripts/install/tools/security/fail2ban.sh}"
}


# ----------------------------------------------------------------
# Add the automatic software update options to the install options file
#
# Options files written before AUTO_UPDATE_NGINX existed do not have it, and a missing option is on (resolve_auto_update_settings). Writing
# them into the file, below ENGINESCRIPT_AUTO_UPDATE, shows the admin that they exist and where
# to switch them off. A new release waits a day before it is installed, so the note sent here
# reaches the admin before the first automatic update. Options already in the file are kept.
function add_auto_update_options() {
    local options_file="${ENGINESCRIPT_INSTALL_OPTIONS_FILE:-/home/EngineScript/enginescript-install-options.txt}"
    local block

    if [[ ! -f "${options_file}" ]] || grep -q '^AUTO_UPDATE_NGINX=' "${options_file}"; then
        return 0
    fi
    block="$(mktemp)" || return 1

    echo "Adding the automatic software update options to ${options_file}..."
    {
        echo ""
        echo "## Automatic Software Updates (Recommended) ##"
        echo "# Installs new releases of Nginx about a day after EngineScript has tested"
        echo "# and released them. Each update backs up first and checks that your sites still work."
        echo "# These need ENGINESCRIPT_AUTO_UPDATE=1. 0 = disabled, 1 = enabled"
        echo "# Nginx: rebuilt when Nginx, OpenSSL, PCRE2, or zlib has a new release (sites keep serving throughout)"
        echo "AUTO_UPDATE_NGINX=1"
    } > "${block}" || { rm -f "${block}"; return 1; }

    if grep -q '^ENGINESCRIPT_AUTO_UPDATE=' "${options_file}"; then
        sed -i "/^ENGINESCRIPT_AUTO_UPDATE=/r ${block}" "${options_file}" || { rm -f "${block}"; return 1; }
    else
        cat "${block}" >> "${options_file}" || { rm -f "${block}"; return 1; }
    fi
    rm -f "${block}"

    notify_admin "Server: ${IP_ADDRESS:-}" "EngineScript now installs new Nginx releases automatically, about a day after each is released, with a backup and checks first. To switch this off, run es.config and set AUTO_UPDATE_NGINX to 0." || true
}


# ----------------------------------------------------------------
# Remove AUTO_UPDATE_PHP and AUTO_UPDATE_MARIADB from the install options file
#
# PHP's and MariaDB's patch releases come through apt. This removes the options with their
# comments, and the records of their updates. Servers that had one of them on get a note,
# because that software no longer updates by itself there.
function remove_apt_auto_update_options() {
    local options_file="${ENGINESCRIPT_INSTALL_OPTIONS_FILE:-/home/EngineScript/enginescript-install-options.txt}"
    local state_dir="${ES_AUTO_UPDATE_DIR:-/var/lib/enginescript/auto-update}" name part was_on=()

    for part in php mariadb; do
        rm -f "${state_dir}/${part}.pending" "${state_dir}/${part}.failed" "${state_dir}/${part}.last"
    done
    if [[ ! -f "${options_file}" ]] || ! grep -qE '^AUTO_UPDATE_(PHP|MARIADB)=' "${options_file}"; then
        return 0
    fi
    if [[ "${ENGINESCRIPT_AUTO_UPDATE:-0}" == "1" ]]; then
        for name in PHP MariaDB; do
            if grep -q "^AUTO_UPDATE_${name^^}=" "${options_file}" \
                && ! grep -qE "^AUTO_UPDATE_${name^^}=[\"']?0" "${options_file}"; then
                was_on+=("${name}")
            fi
        done
    fi

    echo "Removing AUTO_UPDATE_PHP and AUTO_UPDATE_MARIADB from ${options_file}..."
    sed -i \
        -e '/^# PHP: patch releases of the installed version only/d' \
        -e '/^# Switching to a new version (8\.5 to 8\.6) is never automatic\.$/d' \
        -e '/^# MariaDB: patch releases of the installed series only/d' \
        -e '/^# to 11\.8\.10 on a server that keeps the previous series)\. A new series is never automatic\.$/d' \
        -e '/^# Every database is backed up first\. MariaDB restarts (a few seconds without a database)\.$/d' \
        -e '/^AUTO_UPDATE_PHP=/d' \
        -e '/^AUTO_UPDATE_MARIADB=/d' \
        -e 's/^# Installs new releases of Nginx, PHP, and MariaDB about/# Installs new releases of Nginx about/' \
        "${options_file}" || return 1

    if [[ ${#was_on[@]} -gt 0 ]]; then
        notify_admin "Server: ${IP_ADDRESS:-}" "EngineScript no longer installs patch releases of ${was_on[*]} automatically. Install them, with their security fixes, with es.menu > Update Software > Update Ubuntu Software, or with apt." || true
    fi
}


# ----------------------------------------------------------------
# Install options: say that PHP and MariaDB are not updated automatically
#
# The options file's section on automatic updates only described Nginx, so an owner could take PHP
# and MariaDB to be covered. This adds the template's sentence above Nginx's option. A file without
# AUTO_UPDATE_NGINX is left alone. ENGINESCRIPT_INSTALL_OPTIONS_FILE overrides the file.
function add_manual_updates_text() {
    local options_file="${ENGINESCRIPT_INSTALL_OPTIONS_FILE:-/home/EngineScript/enginescript-install-options.txt}"
    local first="# PHP and MariaDB are not updated automatically. Their updates include security fixes, so install"
    local second="# them regularly: es.menu > Update Software > Update Ubuntu Software"
    local line

    if [[ ! -f "${options_file}" ]] || grep -qxF "${first}" "${options_file}"; then
        return 0
    fi
    # Above the comment on Nginx, or above its option when that comment was removed
    line="$(grep -n -m 1 '^# Nginx: rebuilt when ' "${options_file}" | cut -d: -f1)"
    line="${line:-$(grep -n -m 1 '^AUTO_UPDATE_NGINX=' "${options_file}" | cut -d: -f1)}"
    if [[ -z "${line}" ]]; then
        return 0
    fi

    echo "Adding to ${options_file} that PHP and MariaDB are not updated automatically..."
    sed -i -e "${line}i\\${first}" -e "${line}i\\${second}" -e "${line}i\\#" "${options_file}"
}


# ----------------------------------------------------------------
# Compile with GCC 15 on Ubuntu 26.04
#
# Ubuntu 26.04's gcc-16 is a development snapshot of GCC 16 (16-20260322, "experimental"), not a
# release, and servers installed before November 2026 compiled Nginx and OpenSSL with it.
# gcc-install.sh now sets up GCC 15 alone on 26.04: running it again points the gcc alternative
# at GCC 15, and the snapshot is removed. Nginx is rebuilt with GCC 15 on its next update.
function migrate_gcc_15_on_ubuntu_26_04() {
    [[ "${UBUNTU_VERSION:-}" == "26.04" ]] || return 0
    package_is_installed gcc-16 || return 0
    echo "Switching the compiler from the GCC 16 development snapshot to GCC 15..."
    "${ES_GCC_INSTALL_SCRIPT:-/usr/local/bin/enginescript/scripts/install/gcc/gcc-install.sh}" || return 1
    apt-get remove --purge -y g++-16 gcc-16 \
        || echo "Warning: The GCC 16 snapshot could not be removed. GCC 15 compiles from now on." >&2
}


# ----------------------------------------------------------------
# Remove the liburing EngineScript compiled from source
#
# Older versions compiled liburing and installed it in /usr: the library in /usr/lib, headers in
# /usr/include, and man pages in /usr/man. Nothing used it. MariaDB loads Ubuntu's liburing2 from
# /usr/lib/x86_64-linux-gnu, which the loader searches first, and Nginx, PHP-FPM, and Redis do not
# use liburing. A file a package owns is left alone. While a running program has the library
# loaded, nothing is removed, and the upgrade runs again on the next update.
# ES_LIBURING_ROOT puts the paths under another folder (for tests).
function remove_source_built_liburing() {
    local root="${ES_LIBURING_ROOT:-}" file dir
    local -a files=()

    if grep -lsF "${root}/usr/lib/liburing" /proc/[0-9]*/maps > /dev/null 2>&1; then
        echo "Warning: A running program has the old liburing loaded; it is removed on the next update." >&2
        return 1
    fi

    shopt -s nullglob
    files=(
        "${root}"/usr/lib/liburing*.so* "${root}"/usr/lib/liburing*.a
        "${root}"/usr/lib/pkgconfig/liburing*.pc
        "${root}"/usr/include/liburing.h "${root}"/usr/include/liburing/*.h "${root}"/usr/include/liburing/io_uring/*.h
        "${root}"/usr/man/man[237]/*[iI][oO]_[uU][rR][iI][nN][gG]*
    )
    shopt -u nullglob
    if [[ ${#files[@]} -eq 0 ]]; then
        return 0
    fi

    echo "Removing the liburing EngineScript compiled from source (nothing on the server uses it)..."
    for file in "${files[@]}"; do
        if dpkg-query -S "${file#"${root}"}" > /dev/null 2>&1; then
            continue
        fi
        rm -f "${file}"
    done
    # The folders only liburing used, once empty (rmdir leaves a folder that still has files)
    for dir in "${root}/usr/include/liburing/io_uring" "${root}/usr/include/liburing" \
        "${root}"/usr/man/man[237] "${root}/usr/man"; do
        rmdir "${dir}" 2> /dev/null || true
    done
    rm -rf "${root}"/usr/src/liburing-liburing-*
    if [[ -z "${root}" ]]; then
        ldconfig
    fi
    return 0
}


# ----------------------------------------------------------------
# Remove the documentation tools pipx brought in
#
# The Gixy-Next step installed pipx with its recommended packages: mkdocs, a documentation site
# generator, and about 40 packages it needs (numpy, nltk, pytest, tk, and others). Gixy-Next does
# not use them; pipx gives it its own Python environment. mkdocs is removed only when apt
# installed it as a recommendation (marked automatic), not when the admin installed it, and
# autoremove then removes what only it needed.
function remove_pipx_recommended_packages() {
    package_is_installed mkdocs || return 0
    apt-mark showauto mkdocs 2> /dev/null | grep -qx 'mkdocs' || return 0
    echo "Removing mkdocs and the packages only it needs (pipx installed them; Gixy-Next does not use them)..."
    apt-get purge -y mkdocs || return 1
    apt-get autoremove --purge -y || return 1
}


# ----------------------------------------------------------------
# Remove ktls-utils
#
# Its only program, tlshd, is a background service that does TLS handshakes for TLS users inside
# the kernel (NFS over TLS, NVMe over TCP). Nginx's kTLS does not use it: OpenSSL does the
# handshake inside Nginx and passes the keys to the kernel's tls module, which EngineScript loads
# itself (/etc/modules-load.d/tls.conf). Tested: with ktls-utils purged, Nginx still sends
# through kernel TLS.
function remove_ktls_utils() {
    package_is_installed ktls-utils || return 0
    echo "Removing ktls-utils (its tlshd service is not used; Nginx's kTLS does not need it)..."
    apt-get purge -y ktls-utils
}


# ----------------------------------------------------------------
# Remove the unused development libraries
#
# The dependencies step installed development libraries (-dev) that nothing compiles against:
# Nginx compiles with its own copies of OpenSSL, PCRE2, zlib, and Brotli, and PHP comes from
# packages. libjemalloc2 is here too: nothing has used it since Nginx stopped linking it in 2024.
#
# Each one that is installed is marked as automatically installed, so apt keeps it while an
# installed package still needs it (libjemalloc2 for redis-tools on Ubuntu 26.04, for example).
# Then only the packages that this marking left unneeded are purged: the libraries and what only
# they needed. Packages that were already unneeded before are left alone.
#
# zlib1g-dev is not on the list: the system's zlib is kept whole for other software (Nginx links
# its own). Servers that ran this before it was taken off get it back (restore_zlib_dev).
UNUSED_DEV_LIBRARIES=(
    libbsd-dev libbz2-dev libcunit1-dev libcurl4-openssl-dev libelf-dev libev-dev libevent-dev
    libexpat1-dev libgd-dev libgeoip-dev libgoogle-perftools-dev libjansson-dev libjemalloc-dev
    libjemalloc2 libmaxminddb-dev libmcrypt-dev libmhash-dev libmnl-dev libopts25-dev libpam0g-dev
    libpcre2-dev libpcre3-dev libperl-dev libreadline-dev libsodium-dev libssh2-1-dev libssl-dev
    libtidy-dev libxml2-dev libxslt1-dev uuid-dev
)
function remove_unused_dev_libraries() {
    local -a installed=() before=() after=() unneeded=()
    mapfile -t installed < <(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' "${UNUSED_DEV_LIBRARIES[@]}" 2> /dev/null \
        | awk '$1 == "ii" { print $2 }')
    if [[ ${#installed[@]} -eq 0 ]]; then return 0; fi

    mapfile -t before < <(apt-get -s autoremove 2> /dev/null | awk '$1 == "Remv" { print $2 }')
    apt-mark auto "${installed[@]}" > /dev/null || return 1
    mapfile -t after < <(apt-get -s autoremove 2> /dev/null | awk '$1 == "Remv" { print $2 }')
    mapfile -t unneeded < <(comm -13 <(printf '%s\n' "${before[@]}" | sort -u) <(printf '%s\n' "${after[@]}" | sort -u) | grep -v '^$')
    if [[ ${#unneeded[@]} -eq 0 ]]; then return 0; fi

    echo "Removing ${#unneeded[@]} unused development libraries and the packages only they needed..."
    apt-get purge -y "${unneeded[@]}"
}


# ----------------------------------------------------------------
# Put the system zlib's headers back
#
# remove_unused_dev_libraries removed zlib1g-dev (zlib.h, libz.so for compiling) until
# 2026-11-27. The system's zlib stays whole for software compiled on the server; Nginx links the
# zlib ZLIB_IMPLEMENTATION selects, built in its own folder, and does not use it.
function restore_zlib_dev() {
    package_is_installed zlib1g-dev && return 0
    echo "Installing zlib1g-dev (the system zlib's headers, for software compiled on the server)..."
    apt-get install -y zlib1g-dev
}


# ----------------------------------------------------------------
# Let existing site users read mysql.table_stats
#
# Site users created from 2026-11-27 can read mysql.table_stats (grant_site_table_stats in
# enginescript-db-credentials.sh), which the MariaDB Health Checks plugin needs for its
# histograms. This gives the same one privilege to the users of existing sites: the user named in
# each site's credentials file, when it exists. Granting it again changes nothing.
function grant_site_users_table_stats() {
    local credentials_dir="${ES_MYSQL_CREDENTIALS_DIR:-/home/EngineScript/mysql-credentials}"
    local file usr failures=0
    for file in "${credentials_dir}"/*.txt; do
        [[ -f "${file}" ]] || continue
        usr="$(sed -n 's/^USR="\(.*\)"$/\1/p' "${file}" | head -n 1)"
        [[ "${usr}" =~ ^[A-Za-z0-9_]+$ ]] || continue
        [[ "$(mariadb -N -e "SELECT COUNT(*) FROM mysql.user WHERE User = '${usr}' AND Host = 'localhost';")" == "1" ]] || continue
        if ! mariadb -e "GRANT SELECT ON mysql.table_stats TO '${usr}'@'localhost';"; then
            echo "Error: Could not let '${usr}' ($(basename "${file}" .txt)) read mysql.table_stats." >&2
            failures=$((failures + 1))
        fi
    done
    [[ "${failures}" -eq 0 ]]
}


# ----------------------------------------------------------------
# PHP-FPM: keep running when a worker is killed at the memory ceiling
#
# install_php_fpm_service_override now adds OOMPolicy=continue to the override that holds the
# tuning plan's memory ceiling: with systemd's default (stop), the kernel killing one worker at
# MemoryMax stopped all of PHP-FPM. The override is rewritten only on a re-tune, so servers get
# it here, for each PHP version that has EngineScript's override. daemon-reload applies it to
# the running service; no restart.
function migrate_php_fpm_oom_policy() {
    local systemd_dir="${ES_SYSTEMD_DIR:-/etc/systemd/system}" conf ver failures=0
    for conf in "${systemd_dir}"/php*-fpm.service.d/enginescript.conf; do
        [[ -f "${conf}" ]] || continue
        grep -qx 'OOMPolicy=continue' "${conf}" && continue
        ver="${conf#"${systemd_dir}"/php}"
        ver="${ver%%-fpm.service.d/*}"
        echo "PHP ${ver}: PHP-FPM now keeps running when a worker is killed at its memory limit..."
        install_php_fpm_service_override "${ver}"
        if ! grep -qx 'OOMPolicy=continue' "${conf}"; then
            echo "Error: could not update ${conf}." >&2
            failures=1
        fi
    done
    return "${failures}"
}


# ----------------------------------------------------------------
# Redis: trust its new apt key
#
# Redis revoked the key that signed packages.redis.io as compromised, and signs the repository
# with a new key (REDIS_APT_KEY_FINGERPRINT). With the old key, apt cannot read the repository
# (NO_PUBKEY 1DAFBC586C45B649): Redis gets no updates, and apt-get update reports an error. This
# puts the new key in the keyring that redis.list names (install_redis_apt_key), on servers that
# use the repository. A copy of the old key where apt trusts it for every repository
# (/etc/apt/trusted.gpg, /etc/apt/trusted.gpg.d) is reported, not removed: EngineScript did not
# put it there. ES_APT_SOURCES_DIR and ES_APT_ETC override /etc/apt/sources.list.d and /etc/apt
# (for tests).
REDIS_APT_OLD_KEY_FINGERPRINT="54318FA4052D1E61A6B6F7BB5F4349D6BF53AA0C" # nosemgrep: generic.secrets.gitleaks.generic-api-key.generic-api-key -- a public key's fingerprint, not a secret (gitleaks:allow)
function migrate_redis_apt_key() {
    local sources_dir="${ES_APT_SOURCES_DIR:-/etc/apt/sources.list.d}" apt_etc="${ES_APT_ETC:-/etc/apt}"
    local file
    grep -rqsF 'packages.redis.io' "${sources_dir}" || return 0
    echo "Redis: installing the new key of its apt repository (Redis revoked the old one)..."
    install_redis_apt_key || return 1
    for file in "${apt_etc}/trusted.gpg" "${apt_etc}"/trusted.gpg.d/*; do
        [[ -f "${file}" ]] || continue
        if key_file_fingerprints "${file}" | grep -qxF "${REDIS_APT_OLD_KEY_FINGERPRINT}"; then
            echo "Warning: ${file} holds Redis's revoked apt key (${REDIS_APT_OLD_KEY_FINGERPRINT}), which apt trusts for every repository. EngineScript did not put it there; remove it (Redis's install guide shows how)." >&2
        fi
    done
    return 0
}


# ----------------------------------------------------------------
# WP-CLI: its packages in the shared folder
#
# WP-CLI's packages (the doctor and launchcheck commands) were in /root/.wp-cli/packages, which
# only root can read, so the doctor scan ran as root and loaded the site's WordPress, plugins, and
# wp-cli.yml as root. They are now in a folder root owns and everyone can read
# (wp_cli_packages_dir), and the scan runs as www-data. This installs EngineScript's packages
# there, and any other package the old folder's composer.json asks for, with the same version
# constraint. Once all of them are in, the old folder is removed; when one fails, it is kept, and
# the upgrade runs again on the next update. ES_OLD_WP_CLI_PACKAGES_DIR overrides the old folder
# (for tests).
function migrate_wp_cli_packages_shared() {
    local old="${ES_OLD_WP_CLI_PACKAGES_DIR:-/root/.wp-cli/packages}"
    # In a subshell, so Composer's settings (configure_wp_cli_package_fetching) stay in it
    (
        package="" constraint="" status=0
        configure_wp_cli_package_fetching || exit 1
        echo "WP-CLI: installing its packages in ${WP_CLI_PACKAGES_DIR}, so the doctor scan can run as www-data..."
        install_wp_cli_packages || status=1
        while read -r package constraint; do
            [[ " ${WP_CLI_PACKAGES[*]} " == *" ${package} "* ]] && continue
            install_wp_cli_package "${package}" "${constraint}" || status=1
        done < <(wp_cli_package_requirements "${old}/composer.json")
        share_wp_cli_packages || status=1
        exit "${status}"
    ) || return 1
    rm -rf -- "${old}"
}

# Usage: wp_cli_package_requirements <composer.json>
# The packages a WP-CLI packages folder's composer.json asks for, one "<name> <constraint>" a
# line. Names and constraints that are not Composer's plain forms are left out. Prints nothing
# when the file does not exist.
function wp_cli_package_requirements() {
    [[ -f "$1" ]] || return 0
    # shellcheck disable=SC2016  # PHP code: its $ variables are PHP's, not the shell's
    php -r '
        $config = json_decode((string) file_get_contents($argv[1]), true);
        foreach ((is_array($config) && is_array($config["require"] ?? null)) ? $config["require"] : [] as $name => $constraint) {
            if (is_string($name) && is_string($constraint) && $name !== "wp-cli/wp-cli"
                && preg_match("#^[a-z0-9_.-]+/[a-z0-9_.-]+$#", $name)
                && preg_match("#^[A-Za-z0-9@.*^~<>=|, -]+$#", $constraint)) {
                echo $name, " ", $constraint, "\n";
            }
        }
    ' "$1"
}


# ----------------------------------------------------------------
# Nginx: the cache purge location matches only paths that start with /purge/
#
# Its pattern was not anchored ("location ~ /purge(/.*)"), so it took every request whose path
# held /purge/ anywhere: a page such as /blog/purge/ got the purge location instead of WordPress,
# and a request for it removed cached pages. Nginx Helper purges through /purge/<path>, which the
# anchored pattern still matches. This anchors it, tests the configuration, and reloads Nginx when
# it runs. A purge location that is not EngineScript's own is left as it is, with an error; when
# Nginx's test fails, the file is put back. ES_NGINX_GLOBALS overrides /etc/nginx/globals.
function migrate_nginx_purge_anchor() {
    local conf="${ES_NGINX_GLOBALS:-/etc/nginx/globals}/purge-cache.conf"
    local backup="${conf}.pre-anchor"
    local old='location ~ /purge(/.*) {' new='location ~ ^/purge(/.*) {'

    [[ -f "${conf}" ]] || return 0
    grep -qxF -e "${new}" "${conf}" && return 0
    if [[ "$(grep -cxF -e "${old}" "${conf}")" != "1" ]]; then
        echo "Error: the purge location in ${conf} is not EngineScript's own, so it was left unchanged. Start its pattern with ^/purge, or run Update Nginx, which writes EngineScript's files." >&2
        return 1
    fi

    echo "Nginx: the cache purge location matches only paths that start with /purge/..."
    cp -p "${conf}" "${backup}" || return 1
    # Written into the file itself, which keeps its owner and mode
    ES_OLD="${old}" ES_NEW="${new}" awk '$0 == ENVIRON["ES_OLD"] { print ENVIRON["ES_NEW"]; next } { print }' "${backup}" > "${conf}"

    if ! grep -qxF -e "${new}" "${conf}" || ! nginx -t > /dev/null 2>&1; then
        mv -f "${backup}" "${conf}"
        echo "Error: nginx -t failed, so ${conf} was put back: the purge location still matches /purge/ anywhere in a path. The next EngineScript update tries again." >&2
        return 1
    fi
    rm -f "${backup}"
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
}


# ----------------------------------------------------------------
# Nginx: PHP in the uploads folder no longer runs through its folder's address
#
# Nginx looks a map's value up once per request and keeps it. For a folder in the uploads
# directory, $es_uploads_php was looked up with the folder's address (allowed), and Nginx's own
# redirect to the folder's index.php kept that answer, so the file ran. "volatile" makes Nginx look
# it up again. This adds it to the $es_uploads_php map in map-cache.conf, tests the configuration,
# and reloads Nginx when it runs; the file is put back when the test fails. ES_NGINX_GLOBALS
# overrides /etc/nginx/globals (for tests).
function migrate_nginx_uploads_folder_index() {
    local conf="${ES_NGINX_GLOBALS:-/etc/nginx/globals}/map-cache.conf"
    local backup="${conf}.pre-volatile" start='map $uri $es_uploads_php {'

    [[ -f "${conf}" ]] || return 0
    ES_START="${start}" awk '$0 == ENVIRON["ES_START"] { inside = 1 } inside && $1 == "volatile;" { found = 1 } inside && /^}/ { exit } END { exit !found }' "${conf}" && return 0
    if [[ "$(grep -cxF -e "${start}" "${conf}")" != "1" ]]; then
        echo "Error: ${conf} does not have EngineScript's \$es_uploads_php map, so it was left unchanged. Run Update Nginx, which writes EngineScript's files." >&2
        return 1
    fi

    echo "Nginx: PHP files in the uploads folder no longer run through their folder's address..."
    cp -p "${conf}" "${backup}" || return 1
    # Written into the file itself, which keeps its owner and mode
    ES_START="${start}" awk '{ print } $0 == ENVIRON["ES_START"] {
        print "  # Look the path up again after an internal redirect: a request for a folder is redirected to its"
        print "  # index.php, and the folder\047s own answer (0) would let that file run in the uploads directory"
        print "  volatile;"
    }' "${backup}" > "${conf}"

    if ! nginx -t > /dev/null 2>&1; then
        mv -f "${backup}" "${conf}"
        echo "Error: nginx -t failed, so ${conf} was put back: an index.php in the uploads folder can still run. The next EngineScript update tries again." >&2
        return 1
    fi
    rm -f "${backup}"
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
}


# ----------------------------------------------------------------
# Nginx: cached pages are read directly, not with asynchronous reads
#
# nginx.conf has "aio on", which costs CPU time for every 32 KB of a cached page and gains nothing there:
# on Linux, Nginx reads in the background only for files that "directio" covers (8 MB and more).
# This adds "aio off" to php-fpm.conf (PHP requests, cached pages, and feeds), tests the
# configuration, and reloads Nginx when it runs; the file is put back when the test fails. An "aio"
# line of the owner's own stays. ES_NGINX_GLOBALS overrides /etc/nginx/globals (for tests).
function migrate_nginx_page_aio() {
    local conf="${ES_NGINX_GLOBALS:-/etc/nginx/globals}/php-fpm.conf"
    local backup="${conf}.pre-aio" cache_line='fastcgi_cache EngineScriptWP;'

    [[ -f "${conf}" ]] || return 0
    if grep -qE '^[[:space:]]*aio[[:space:]]' "${conf}"; then
        return 0
    fi
    if [[ "$(grep -cxF -e "${cache_line}" "${conf}")" != "1" ]]; then
        echo "Error: ${conf} does not have EngineScript's cache line, so it was left unchanged. Run Update Nginx, which writes EngineScript's files." >&2
        return 1
    fi

    echo "Nginx: cached pages are read directly, with less CPU time..."
    cp -p "${conf}" "${backup}" || return 1
    # Written into the file itself, which keeps its owner and mode
    ES_CACHE_LINE="${cache_line}" awk '
        { print }
        $0 == ENVIRON["ES_CACHE_LINE"] {
            print ""
            print "# Read cached pages directly. The cache is on the disk (/var/cache/nginx), but Linux keeps files that"
            print "# were read recently in free RAM, so most reads do not wait for the disk. With asynchronous reads (aio"
            print "# on, nginx.conf) Nginx still requests, waits for, and collects each 32 KB. Benchmarked: 17-36% more"
            print "# cached pages per second on one full CPU. Responses under about 8 KB cost up to 0.02 ms more."
            print "aio off;"
        }
    ' "${backup}" > "${conf}"
    if ! nginx -t > /dev/null 2>&1; then
        mv -f "${backup}" "${conf}"
        echo "Error: nginx -t failed, so ${conf} was put back. The next EngineScript update tries again." >&2
        return 1
    fi
    rm -f "${backup}"
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
}


# ----------------------------------------------------------------
# Nginx: CSS and JavaScript files are looked up on the disk for every request
#
# open_file_cache keeps a file it has open for up to 2 minutes (open_file_cache_valid). After an
# update replaced a CSS or JavaScript file, the old one could go out under the new address (?ver=),
# where Cloudflare and browsers keep it for a year. This adds "open_file_cache off" to EngineScript's
# two CSS and JavaScript locations in static-files.conf, tests the configuration, and reloads Nginx
# when it runs; the file is put back when the test fails. A location that sets open_file_cache
# already is left as it is. ES_NGINX_GLOBALS overrides /etc/nginx/globals (for tests).
function migrate_nginx_css_js_file_cache() {
    local conf="${ES_NGINX_GLOBALS:-/etc/nginx/globals}/static-files.conf"
    local backup="${conf}.pre-file-cache"
    local plain='location ~* \.(?:css|m?js)(\.map)?$ {'
    local boost='location ~* ^/wp-content/boost-cache/static/.*\.(?:css|m?js)(\.map)?$ {'

    [[ -f "${conf}" ]] || return 0
    if [[ "$(grep -cxF -e "${plain}" "${conf}")" != "1" ]]; then
        echo "Error: ${conf} does not have EngineScript's CSS and JavaScript location, so it was left unchanged. Run Update Nginx, which writes EngineScript's files." >&2
        return 1
    fi

    cp -p "${conf}" "${backup}" || return 1
    # Written into the file itself, which keeps its owner and mode. The first pass over the file
    # finds the locations that set open_file_cache already.
    ES_PLAIN="${plain}" ES_BOOST="${boost}" awk '
        FNR == 1 { block = "" }
        $0 == ENVIRON["ES_PLAIN"] || $0 == ENVIRON["ES_BOOST"] { block = $0 }
        NR == FNR {
            if (block != "" && $1 == "open_file_cache") { has[block] = 1 }
            if ($0 == "}") { block = "" }
            next
        }
        { print }
        block == $0 && block != "" && !(block in has) {
            print "  # Look on the disk for every request. From open_file_cache, a file that an update replaced could go"
            print "  # out under its new address (?ver=), where Cloudflare and browsers keep it for a year."
            print "  open_file_cache off;"
        }
        $0 == "}" { block = "" }
    ' "${backup}" "${backup}" > "${conf}"
    if cmp -s "${backup}" "${conf}"; then
        rm -f "${backup}"
        return 0
    fi

    echo "Nginx: CSS and JavaScript files are looked up on the disk for every request..."
    if ! nginx -t > /dev/null 2>&1; then
        mv -f "${backup}" "${conf}"
        echo "Error: nginx -t failed, so ${conf} was put back: a CSS or JavaScript file can still be served from before its update for up to 2 minutes. The next EngineScript update tries again." >&2
        return 1
    fi
    rm -f "${backup}"
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
}


# ----------------------------------------------------------------
# Nginx: a cached page nobody asks for is kept 9 hours instead of a day
#
# An expired page (3 hours) stays in the cache until nobody has asked for it for "inactive", and the
# next visitor gets it at once. At 1d that page could be 27 hours old, past the 12 to 24 hours a
# WordPress form token (nonce) is valid, so a form on it could fail. Only EngineScript's own 1d is
# changed. ES_NGINX_CONF overrides /etc/nginx/nginx.conf (for tests).
function migrate_nginx_cache_inactive() {
    local conf="${ES_NGINX_CONF:-/etc/nginx/nginx.conf}"
    local backup="${conf}.pre-inactive" match='^[[:space:]]*fastcgi_cache_path [^;]*keys_zone=EngineScriptWP:[^;]* inactive=1d[ ;]'

    [[ -f "${conf}" ]] || return 0
    grep -qE "${match}" "${conf}" || return 0

    echo "Nginx: cached pages nobody asks for are kept 9 hours instead of a day..."
    cp -p "${conf}" "${backup}" || return 1
    sed -E "/${match}/s/ inactive=1d([ ;])/ inactive=9h\1/" "${backup}" > "${conf}"

    if ! nginx -t > /dev/null 2>&1; then
        mv -f "${backup}" "${conf}"
        echo "Error: nginx -t failed, so ${conf} was put back. The next EngineScript update tries again." >&2
        return 1
    fi
    rm -f "${backup}"
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
}


# ----------------------------------------------------------------
# Nginx: the admin subdomains see the visitor's address, not Cloudflare's
#
# The admin vhosts did not include cloudflare.conf and real-ip.conf, so their access logs and the
# control panel's log held Cloudflare's address, and an "allow" rule for the owner's own address
# refused the owner. This runs migrate_nginx_vhosts' step (add_admin_vhost_real_ip) now rather than
# with the next Nginx update. All files are put back when Nginx's test fails. ES_NGINX_ADMIN
# overrides /etc/nginx/admin (for tests).
function migrate_nginx_admin_real_ip() {
    local dir="${ES_NGINX_ADMIN:-/etc/nginx/admin}" backup file modified=0

    backup="$(mktemp -d)" || return 1
    for file in "${dir}"/admin.*.conf; do
        [[ -f "${file}" && "${file##*/}" != "admin.localhost.conf" ]] || continue
        cp -p "${file}" "${backup}/" || { rm -rf "${backup}"; return 1; }
        add_admin_vhost_real_ip "${file}"
        cmp -s "${file}" "${backup}/${file##*/}" || modified=1
    done
    if [[ "${modified}" -eq 0 ]]; then
        rm -rf "${backup}"
        return 0
    fi

    echo "Nginx: the admin subdomains see the visitor's address instead of Cloudflare's..."
    if ! nginx -t > /dev/null 2>&1; then
        cp -p "${backup}"/admin.*.conf "${dir}/"
        rm -rf "${backup}"
        echo "Error: nginx -t failed, so the admin vhosts in ${dir} were put back: they still log Cloudflare's address. The next EngineScript update tries again." >&2
        return 1
    fi
    rm -rf "${backup}"
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
}


# ----------------------------------------------------------------
# Nginx: keeps running when the kernel stops one of its workers for lack of memory
#
# systemd's default OOMPolicy (stop) answers that by stopping the whole service, every site with
# it, until Restart= starts it again 5 seconds later. Nginx's master replaces a lost worker by
# itself. systemd applies the setting at daemon-reload, without a restart. ES_SYSTEMD_DIR overrides
# /etc/systemd/system (for tests).
function migrate_nginx_oom_policy() {
    local unit="${ES_SYSTEMD_DIR:-/etc/systemd/system}/nginx.service"

    [[ -f "${unit}" ]] || return 0
    grep -qE '^OOMPolicy=' "${unit}" && return 0
    if [[ "$(grep -cx 'RestartSec=5s' "${unit}")" != "1" ]]; then
        echo "Error: ${unit} is not EngineScript's own, so it was left unchanged. Add OOMPolicy=continue to its [Service] section, or run Update Nginx, which writes EngineScript's file." >&2
        return 1
    fi

    echo "Nginx: it now keeps running when a worker is stopped for lack of memory..."
    sed -i '/^RestartSec=5s$/a\
# When the kernel stops one worker for lack of memory, the master starts another; systemd'"'"'s\
# default (stop) would stop all of Nginx\
OOMPolicy=continue' "${unit}" || return 1
    systemctl daemon-reload
}
