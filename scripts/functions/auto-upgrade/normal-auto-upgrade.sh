#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript - A High-Performance WordPress Server Built on Ubuntu and Cloudflare
#----------------------------------------------------------------------------------
# Website:      https://EngineScript.com
# GitHub:       https://github.com/Enginescript/EngineScript
# License:      GPL v3.0
#----------------------------------------------------------------------------------

# EngineScript settings and shared functions
source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-env.sh || { echo "Error: Failed to source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-env.sh" >&2; exit 1; }

# The one-time upgrades
source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-upgrades.sh || { echo "Error: Failed to source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-upgrades.sh" >&2; exit 1; }

#----------------------------------------------------------------------------------
# Start Main Script
#
# One-time upgrades: bring a server installed by an earlier version up to the current setup.
# Each runs once per server and is recorded in /var/lib/enginescript/upgrades-done.conf when it
# succeeds (run_once); one that fails runs again on the next update, so each must still be safe
# to run again. New installs record them all as done (--record-all) without running them.
#
# The updater (enginescript-update.sh) starts this script as a new process after fetching the
# new version, so it always runs the new code. Settings that follow every EngineScript change
# (cron jobs, logrotate, kernel settings) are in sync-server-config.sh instead.
#
# Usage: normal-auto-upgrade.sh [--report <file>] [--scheduled]
#        normal-auto-upgrade.sh --record-all
#   --report <file>  write the summary of what ran to <file> rather than printing it, so the
#                    updater can print it at the end of the update
#   --scheduled      started by the daily maintenance: the admin gets a note listing the
#                    upgrades that were applied
#
# Each entry is "<function>|<description>". The function is in enginescript-upgrades.sh, and its
# name is what upgrades-done.conf records. The description is what the update's summary and the
# admin's note show, so it is written for the server's owner.

ONE_TIME_UPGRADES=(
  "migrate_acme_reload_commands|Site certificates: Nginx reloads after each renewal"
  "migrate_php_fpm_log_path|PHP-FPM: its log is back at the package's path, which logrotate rotates"
  "ensure_php_igbinary|PHP: igbinary installed in its own right (Redis Object Cache's serializer)"
  "migrate_php_upload_progress|PHP: session upload progress turned off (security; WordPress does not use it)"
  "migrate_redis_databases|Redis: 128 databases, and every site on its own database number"
  "migrate_redis_lazy_user_flush|Redis: cache flushes free memory in the background"
  "migrate_redis_tcp_off|Redis: its TCP port turned off; sites reach it through its socket (security)"
  "disable_ksm|Kernel Samepage Merging turned off (nothing on the server can use it)"
  "remove_old_import_folders|Import: the empty folders of the old import format removed"
  "remove_site_list_variable_sources|Site list: no longer loads the variables and install options itself"
  "migrate_nginx_php_cache_control|Nginx: logged-in pages keep WordPress's Cache-Control (private, no-store)"
  "install_fail2ban|SSH: fail2ban installed (bans addresses after repeated failed logins)"
  "add_auto_update_options|Install options: the automatic software update options added"
  "migrate_gcc_15_on_ubuntu_26_04|GCC: Ubuntu 26.04 compiles with GCC 15, not the GCC 16 development snapshot"
  "remove_source_built_liburing|liburing: the copy compiled from source removed (nothing used it)"
  "remove_pipx_recommended_packages|Gixy-Next: mkdocs and its packages removed (pipx added them as recommendations)"
  "remove_ktls_utils|ktls-utils removed (its tlshd service is for kernel TLS, which Nginx's kTLS does not use)"
  "remove_unused_dev_libraries|Development libraries that nothing compiles against removed"
  "restore_zlib_dev|zlib1g-dev installed again (the system zlib's headers, for software compiled on the server)"
  "migrate_php_fpm_oom_policy|PHP-FPM: keeps running when the kernel stops a worker at its memory limit"
  "grant_site_users_table_stats|MariaDB: site users can read mysql.table_stats (for the MariaDB Health Checks plugin)"
  "ensure_php_soap|PHP: the SOAP extension installed (shipping and payment connectors, Site Health)"
  "migrate_nginx_feed_cookies|Nginx: cached feeds and sitemaps never hand one visitor's cookie to another (security)"
  "remove_apt_auto_update_options|Install options: AUTO_UPDATE_PHP and AUTO_UPDATE_MARIADB removed (install their updates with Update Ubuntu Software, or with apt)"
  "migrate_nginx_authorization_cache|Nginx: responses to requests with an Authorization header are never cached (security)"
  "migrate_nginx_pq_preference|Nginx: post-quantum key exchange (X25519MLKEM768) preferred, and logged"
  "migrate_nginx_block_hidden_files|Nginx: hidden files such as .env and .git/ are refused (security)"
  "migrate_nginx_redirects_uncached|Nginx: 303, 307, and 308 redirects are never cached, as 301 and 302 already were"
  "migrate_nginx_php_missing_404|Nginx: a missing PHP file gets Nginx's 404, without starting PHP"
  "migrate_nginx_block_sensitive_files|Nginx: backup copies, database dumps, logs, and wp-config.php are refused (security)"
  "migrate_nginx_early_data_off|Nginx: TLS 1.3 early data refused; Cloudflare's Early-Data header reaches PHP (security)"
  "migrate_acme_sh_release|acme.sh: the pinned release from its signed git tag, without its daily self-upgrade (security)"
  "migrate_acme_p384_keys|Site certificates: a new ECDSA P-384 key at each renewal, from the next renewal"
  "remove_high_security_ssl_option|Install options: HIGH_SECURITY_SSL removed (every site gets a P-384 key)"
  "migrate_systemd_osc_context_off|Shell prompt: systemd's terminal codes turned off (many SSH clients printed them before every prompt)"
  "migrate_nginx_key_exchange_p384|Nginx: P-256 no longer accepted for key exchange, and P-384 preferred over X25519, after post-quantum X25519MLKEM768 (security)"
  "migrate_redis_apt_key|Redis: its apt repository's new signing key installed (Redis revoked the old one; security)"
  "migrate_wp_cli_packages_shared|WP-CLI: its packages moved to a shared folder, so the doctor scan runs as www-data, not root (security)"
  "migrate_nginx_purge_anchor|Nginx: the cache purge location matches only paths that start with /purge/ (security)"
  "migrate_nginx_uploads_folder_index|Nginx: an index.php in the uploads folder no longer runs through its folder's address (security)"
  "migrate_nginx_admin_real_ip|Nginx: the admin subdomains log and check the visitor's address, not Cloudflare's"
  "migrate_nginx_cache_inactive|Nginx: cached pages nobody asks for are kept 9 hours, so form tokens in them still work"
  "migrate_nginx_oom_policy|Nginx: keeps running when the kernel stops a worker for lack of memory"
  "migrate_redis_prefixes|Redis: every site on its own key prefix, so two sites never mix up their caches"
  "migrate_nginx_css_js_file_cache|Nginx: a CSS or JavaScript file that an update replaced is served at once"
  "migrate_nginx_page_aio|Nginx: cached pages are read directly, with less CPU time"
  "add_manual_updates_text|Install options: a reminder that PHP and MariaDB updates, security fixes included, are not automatic (install them with es.menu > Update Software > Update Ubuntu Software)"
)

RECORD_ALL=0
REPORT_FILE=""
SCHEDULED=0
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --record-all) RECORD_ALL=1 ;;
    --report) REPORT_FILE="${2:-}"; shift ;;
    --scheduled) SCHEDULED=1 ;;
    *) echo "Error: Unknown option: $1" >&2; exit 1 ;;
  esac
  shift
done

if [[ "${RECORD_ALL}" == "1" ]]; then
  for upgrade in "${ONE_TIME_UPGRADES[@]}"; do
    record_upgrade_done "${upgrade%%|*}"
  done
  exit 0
fi

# EngineScript must be fully installed (es.update has checked already)
require_installation_complete "The one-time upgrades"

run_upgrades "${ONE_TIME_UPGRADES[@]}"

# The summary (nothing when no upgrade ran). The updater prints it below its last banner; it is
# printed here instead when there is no report file, or the file cannot be written.
if [[ -z "${REPORT_FILE}" ]] || ! print_upgrade_summary > "${REPORT_FILE}"; then
  print_upgrade_summary
fi

notify_upgrade_results "${SCHEDULED}"

if [[ "${#UPGRADES_FAILED[@]}" -gt 0 ]]; then
  exit 1
fi
exit 0
