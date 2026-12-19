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


#----------------------------------------------------------------------------------
# Start Main Script

# Return to /usr/src
return_to_src

# --fetched: this copy was started by the previous step, after fetching the new version
# --scheduled: started by the daily maintenance job rather than by hand
FETCHED=0
SCHEDULED=0
for arg in "$@"; do
    case "${arg}" in
        --fetched) FETCHED=1 ;;
        --scheduled) SCHEDULED=1 ;;
    esac
done

# One update at a time (the lock is shared with the Nginx, PHP, and MariaDB updates)
acquire_lock "update" || exit 1

# --------------------------------------------------------
# Update EngineScript

# Determine which branch to use based on TEST_MODE setting
if [[ "${TEST_MODE}" == "1" ]]; then
    ENGINESCRIPT_BRANCH="update-software-versions"
else
    ENGINESCRIPT_BRANCH="master"
fi

# Copy EngineScript, then run the new copy of this script for the rest of the update (--fetched).
# Bash keeps running the text of the file it started with, and the shared functions sourced
# above are the old ones, so without the restart an update would run the previous version's steps.
if [[ "${FETCHED}" != "1" ]]; then
    if [[ "${TEST_MODE}" == "1" ]]; then
        echo "TEST_MODE enabled: Updating from development branch (update-software-versions)"
    else
        echo "Updating from production branch (master)"
    fi
    cd /usr/local/bin/enginescript || { echo "Error: Failed to change to /usr/local/bin/enginescript" >&2; exit 1; }
    echo "Fetching ${ENGINESCRIPT_BRANCH} branch..."
    # Stop when the fetch fails: FETCH_HEAD would still name the previous fetch, which may be the
    # other branch if TEST_MODE changed since. After a successful fetch it names the new commit.
    if ! git fetch --quiet origin "${ENGINESCRIPT_BRANCH}" 2>> "${ES_STEP_ERROR_LOG}"; then
        print_last_errors
        echo "Error: Could not fetch the ${ENGINESCRIPT_BRANCH} branch from GitHub. EngineScript was not updated." >&2
        exit 1
    fi
    run_step "EngineScript Git Pull" git checkout --quiet -f -B "${ENGINESCRIPT_BRANCH}" FETCH_HEAD || die "Could not switch EngineScript to the fetched ${ENGINESCRIPT_BRANCH} branch. EngineScript was not updated."

    # The checkout has LF line ends (.gitattributes) and executable scripts (their mode in git);
    # the daily permissions job puts them back if something changes them

    exec bash /usr/local/bin/enginescript/scripts/update/enginescript-update.sh --fetched "$@"
fi

echo ""
echo ""
echo "============================================================="
echo ""
echo "${BOLD}EngineScript has been updated${NORMAL}"
echo ""
echo "============================================================="
echo ""
echo ""


# --------------------------------------------------------
# Check Installation Completion Status
verify_installation_completion "EngineScript Update"

echo "============================================================="
echo "Installation Verification Complete - Proceeding with Updates"
echo "============================================================="
echo ""


# --------------------------------------------------------
# One-time upgrades for servers installed by earlier versions (each runs once per server). One
# that fails runs again on the next update; the update carries on. The script writes what it
# applied and what failed to UPGRADE_SUMMARY, printed at the end of the update, and on a
# scheduled update (--scheduled) sends the admin a note listing the upgrades it applied.
UPGRADE_SUMMARY="$(mktemp)"
trap 'rm -f "${UPGRADE_SUMMARY}"' EXIT
UPGRADE_ARGS=(--report "${UPGRADE_SUMMARY}")
if [[ "${SCHEDULED}" == "1" ]]; then
    UPGRADE_ARGS+=(--scheduled)
fi
run_step "Auto-Upgrades" /usr/local/bin/enginescript/scripts/functions/auto-upgrade/normal-auto-upgrade.sh "${UPGRADE_ARGS[@]}" || true

# MariaDB's patch releases come through apt. Servers installed before 2026-12 have a repository
# for one release only; a server where the change failed earlier gets it here too.
use_mariadb_series_repository || true

# Server settings that follow EngineScript's files (cron jobs, logrotate, kernel settings).
# A scheduled update syncs them only when it fetched a new version; a manual update always does.
# The cron jobs are checked on every update, since they follow the install options too.
if [[ "${SCHEDULED}" == "1" ]]; then
    /usr/local/bin/enginescript/scripts/functions/auto-upgrade/sync-server-config.sh 2>> "${ES_STEP_ERROR_LOG}"
else
    /usr/local/bin/enginescript/scripts/functions/auto-upgrade/sync-server-config.sh --force 2>> "${ES_STEP_ERROR_LOG}"
fi
print_last_errors
debug_pause "Server Settings Sync"


# --------------------------------------------------------
# Update EngineScript Frontend

TOOLS_DIR="/var/www/admin/tools"

# Verify tools directory exists and is not empty (contains user configurations)
if [[ -d "$TOOLS_DIR" ]]; then
    TOOLS_COUNT=$(find "$TOOLS_DIR" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)
    if [[ "$TOOLS_COUNT" -gt 0 ]]; then
        echo "✓ Admin tools directory verified: $TOOLS_COUNT tool(s) found in $TOOLS_DIR"
        echo "  Tools are kept; only Tiny File Manager's EngineScript configuration is refreshed."
    fi
else
    echo "ℹ Admin tools directory not found. Creating..."
    mkdir -p "$TOOLS_DIR"
fi

# Admin Control Panel - replace with the new version
# The installer builds the new panel beside the running one and swaps it in only when it is
# complete: files the new version no longer has go away, and a failed update leaves the
# running panel as it was. Admin tools (phpMyAdmin, TinyFileManager, phpSysInfo, Adminer,
# phpinfo) are stored in /var/www/admin/tools/ and are kept, apart from Tiny File Manager's
# config.php below.
run_step "Admin Control Panel Update" /usr/local/bin/enginescript/scripts/install/tools/frontend/admin-control-panel-install.sh

# Tiny File Manager is installed once; its EngineScript configuration follows each update.
# www-data owns the folder, so the file is written as www-data: a link planted at config.php is
# replaced, where a root copy would write through it to the file it points at.
if [[ -d "${TOOLS_DIR}/tinyfilemanager" ]]; then
    replace_as_www_data "${TOOLS_DIR}/tinyfilemanager/config.php" \
        < /usr/local/bin/enginescript/config/var/www/admin/tools/tinyfilemanager/config.php 2>> "${ES_STEP_ERROR_LOG}" \
        || echo "Warning: Tiny File Manager's configuration was not updated." >&2
    print_last_errors
fi

# Update configuration files from main credentials file
echo "Updating configuration files with user credentials..."
run_step "Config Files Update" /usr/local/bin/enginescript/scripts/functions/shared/update-config-files.sh

# Set permissions for EngineScript frontend directories
set_enginescript_frontend_permissions

# ---------------------------------------------------------
# Update EngineScript plugins

# Both EngineScript plugins, in every site (each zip is downloaded once)
es_sites
if [[ "${#SITES[@]}" -gt 0 ]]; then
  install_enginescript_plugins "${SITES[@]}" || echo "Warning: Some EngineScript plugins were not updated (see above); the sites keep their current copies." >&2
fi
debug_pause "EngineScript Plugins Update"

# Warn when the installed PHP version is no longer supported
INSTALLED_PHP_VER="$(get_installed_php_version)"
if [[ -n "${INSTALLED_PHP_VER}" ]] && ! printf '%s\n' "${SUPPORTED_PHP_VERSIONS[@]}" | grep -qxF "${INSTALLED_PHP_VER}"; then
  echo ""
  echo "WARNING: PHP ${INSTALLED_PHP_VER} is no longer supported by EngineScript (supported: ${SUPPORTED_PHP_VERSIONS[*]})."
  echo "Switch to a supported version with: es.menu > Update Software > Switch PHP Version"
  echo ""
fi

echo ""
echo ""
echo "============================================================="
echo ""
echo "${BOLD}EngineScript has been updated${NORMAL}"
echo ""
echo "Branch: ${ENGINESCRIPT_BRANCH}"
echo ""
echo "============================================================="
echo ""
echo ""

# The one-time upgrades this update applied, and any that did not finish (nothing when none ran)
if [[ -s "${UPGRADE_SUMMARY}" ]]; then
    cat "${UPGRADE_SUMMARY}"
    echo ""
    echo ""
fi


# --------------------------------------------------------
# Automatic Nginx updates, on scheduled runs only. They follow the versions just fetched and
# the AUTO_UPDATE_NGINX install option, and have their own log.
if [[ "${SCHEDULED}" == "1" ]]; then
    AUTO_UPDATE_LOG="/var/log/EngineScript/cron-software-auto-update.log"
    if [[ ! -e "${AUTO_UPDATE_LOG}" ]]; then
        (umask 077 && : > "${AUTO_UPDATE_LOG}")
    fi
    echo "$(date '+%Y-%m-%d %H:%M:%S') Started." >> "${AUTO_UPDATE_LOG}"
    /usr/local/bin/enginescript/scripts/update/software-auto-update.sh >> "${AUTO_UPDATE_LOG}" 2>&1
    AUTO_UPDATE_STATUS=$?
    echo "$(date '+%Y-%m-%d %H:%M:%S') Finished with exit status ${AUTO_UPDATE_STATUS}." >> "${AUTO_UPDATE_LOG}"
    if [[ "${AUTO_UPDATE_STATUS}" -ne 0 ]]; then
        echo "An automatic software update failed. See ${AUTO_UPDATE_LOG}." >&2
    fi
fi
