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

ONE_TIME_UPGRADES=(
  # Certificates of existing sites: reload Nginx after each renewal
  migrate_acme_reload_commands
  # PHP-FPM log: move existing installs back to the package default, which logrotate covers
  migrate_php_fpm_log_path
  # PHP: igbinary installed by name (Redis Object Cache's serializer), not only as a dependency
  ensure_php_igbinary
  # PHP: turn off session upload progress (security; WordPress does not use it)
  migrate_php_upload_progress
  # Redis: 128 databases, and every site on its own database number
  migrate_redis_databases
  # Redis: cache flushes free memory in the background
  migrate_redis_lazy_user_flush
  # Redis: no TCP port; the socket only (security; the panel's installer applies it live)
  migrate_redis_tcp_off
  # Kernel Samepage Merging: nothing on these servers can use it
  disable_ksm
  # Import: the empty folders of the old import format
  remove_old_import_folders
  # Site list: no longer loads the variables and install options itself
  remove_site_list_variable_sources
  # Nginx: logged-in pages keep WordPress's Cache-Control (private, no-store)
  migrate_nginx_php_cache_control
  # SSH: fail2ban on servers set up before it was part of the install
  install_fail2ban
  # Install options: the automatic software update options, for the admin to see and change
  add_auto_update_options
  # GCC: Ubuntu 26.04 compiles with GCC 15, not the GCC 16 development snapshot
  migrate_gcc_15_on_ubuntu_26_04
  # liburing: the copy compiled from source, which nothing used
  remove_source_built_liburing
  # Gixy-Next: mkdocs and its packages, which pipx brought in as recommendations
  remove_pipx_recommended_packages
  # ktls-utils: its tlshd service is for TLS inside the kernel, which Nginx's kTLS does not use
  remove_ktls_utils
  # Development libraries nothing compiles against, and libjemalloc2 (kept while a package needs it)
  remove_unused_dev_libraries
  # zlib1g-dev: the system zlib's headers, which the line above removed until 2026-11-27
  restore_zlib_dev
  # PHP-FPM: keeps running when the kernel kills a worker at its memory ceiling (OOMPolicy)
  migrate_php_fpm_oom_policy
  # MariaDB: site users read mysql.table_stats (the MariaDB Health Checks plugin's histograms)
  grant_site_users_table_stats
  # PHP: the SOAP extension (shipping and payment connectors, Site Health)
  ensure_php_soap
  # Nginx: cached feeds and sitemaps never hand one visitor's cookie to another (security)
  migrate_nginx_feed_cookies
  # Install options: PHP's and MariaDB's patch releases come through apt, so their options are gone
  remove_apt_auto_update_options
  # Nginx: responses to requests with an Authorization header are never cached (security)
  migrate_nginx_authorization_cache
  # Nginx: post-quantum key exchange preferred, and logged (X25519MLKEM768)
  migrate_nginx_pq_preference
  # Nginx: hidden files such as .env and .git/ are refused (security)
  migrate_nginx_block_hidden_files
  # Nginx: 303, 307, and 308 redirects are never cached, as 301 and 302 already were
  migrate_nginx_redirects_uncached
  # Nginx: a missing PHP file gets Nginx's 404, without starting PHP
  migrate_nginx_php_missing_404
  # Nginx: backup copies, database dumps, logs, and wp-config.php are refused (security)
  migrate_nginx_block_sensitive_files
  # Nginx: TLS 1.3 early data refused; Cloudflare's Early-Data header reaches PHP (security)
  migrate_nginx_early_data_off
  # acme.sh: the pinned release from its signed git tag, without its daily self-upgrade (security)
  migrate_acme_sh_release
  # Site certificates: an ECDSA P-384 key, new at each renewal (from the next renewal)
  migrate_acme_p384_keys
  # Install options: HIGH_SECURITY_SSL is gone (every site gets a P-384 key)
  remove_high_security_ssl_option
  # Nginx: P-384 preferred over X25519, P-256 dropped, after post-quantum X25519MLKEM768 (security)
  migrate_nginx_key_exchange_p384
)

if [[ "${1:-}" == "--record-all" ]]; then
  for upgrade in "${ONE_TIME_UPGRADES[@]}"; do
    record_upgrade_done "${upgrade}"
  done
  exit 0
fi

# EngineScript must be fully installed (es.update has checked already)
require_installation_complete "The one-time upgrades"

FAILED_UPGRADES=()
for upgrade in "${ONE_TIME_UPGRADES[@]}"; do
  run_once "${upgrade}" 2>> "${ES_STEP_ERROR_LOG}" || FAILED_UPGRADES+=("${upgrade}")
  print_last_errors
done

# An upgrade that failed is reported here, in the update's own output and log, and to the admin
# once: FAILED_UPGRADES_FILE holds the names already reported, so a failure that repeats on every
# update does not send a note every day.
FAILED_UPGRADES_FILE="/var/lib/enginescript/upgrades-failed.conf"
if [[ "${#FAILED_UPGRADES[@]}" -eq 0 ]]; then
  rm -f "${FAILED_UPGRADES_FILE}"
  exit 0
fi

echo ""
echo "WARNING: These one-time upgrades did not finish: ${FAILED_UPGRADES[*]}"
echo "Their errors are in /var/log/EngineScript/install-error-log.log. Each runs again on the next EngineScript update."
echo ""
if [[ "$(cat "${FAILED_UPGRADES_FILE}" 2> /dev/null)" != "${FAILED_UPGRADES[*]}" ]]; then
  notify_admin "Server: ${IP_ADDRESS:-}" "EngineScript could not finish these one-time upgrades: ${FAILED_UPGRADES[*]}. The errors are in /var/log/EngineScript/install-error-log.log. Each runs again on the next EngineScript update." || true
  mkdir -p "$(dirname "${FAILED_UPGRADES_FILE}")"
  echo "${FAILED_UPGRADES[*]}" > "${FAILED_UPGRADES_FILE}"
fi
exit 1
