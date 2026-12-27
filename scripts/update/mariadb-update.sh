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

# mariadb_installed_version
source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-auto-update.sh || { echo "Error: Failed to source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-auto-update.sh" >&2; exit 1; }


#----------------------------------------------------------------------------------
# Start Main Script
#
# Update flow:
#   1. Back up every database (mariadb-dump), my.cnf, and EngineScript's systemd override
#   2. Upgrade the MariaDB packages (apt restarts MariaDB with the current configuration)
#   3. Prepare the new configuration in a staging file while MariaDB keeps running, and check
#      it (mariadbd --help --verbose rejects unknown options and invalid values)
#   4. Swap the new configuration in and restart MariaDB once
#   5. Verify that MariaDB answers and that every site that reached its database before the
#      update still does
#   6. On a failure in steps 3 to 5, restore the previous configuration and restart
# Package upgrades cannot be rolled back automatically; the dump from step 1 is kept for a
# manual restore.
#
# Patch releases also come through apt, from the repository of the installed series. This script
# is for moving to a new series, and applies EngineScript's current configuration. It never
# installs an older release than the server has. However it ends, the repository is the
# installed series' again (finish_repository).
#
# The release installed: --version <release> (MARIADB_VER or MARIADB_PREV_VER), otherwise
# MARIADB_VER. On a server that runs the previous series
# (MARIADB_PREV_VER's), the admin chooses between moving to MARIADB_VER and staying on that
# series at MARIADB_PREV_VER. A move to an older series is refused.
#
# Usage: mariadb-update.sh [--version <release>]

REQUESTED_VER=""
# The arguments as given, for the new copy of this script after an EngineScript update
SCRIPT_ARGS=("$@")
while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      REQUESTED_VER="${2:-}"
      [[ -n "${REQUESTED_VER}" ]] || { echo "Error: --version needs a release, such as ${MARIADB_VER}." >&2; exit 2; }
      shift 2
      ;;
    *)
      echo "Error: unknown option: $1 (usage: mariadb-update.sh [--version <release>])" >&2
      exit 2
      ;;
  esac
done

ROLLBACK_DIR="/home/EngineScript/config-backups/mariadb/pre-update"
OVERRIDE_FILE="/etc/systemd/system/mariadb.service.d/enginescript-limits.conf"
STAGED_CONFIG="/etc/mysql/my.cnf.enginescript-new"

# Returns success when MariaDB answers a query over the local socket
mariadb_is_serving() {
  local attempt
  for attempt in 1 2 3 4 5 6 7 8 9 10; do
    # A unit that failed to start, or is waiting to retry after a failed start
    # (Restart=always in EngineScript's override), will not recover by waiting
    if systemctl is-failed --quiet mariadb || [[ "$(systemctl show -p SubState --value mariadb)" == "auto-restart" ]]; then
      return 1
    fi
    if mariadb --protocol=socket -N -e "SELECT 1" > /dev/null 2>&1; then
      return 0
    fi
    echo "Waiting for MariaDB to answer (attempt ${attempt} of 10)..."
    sleep 3
  done
  return 1
}

# Returns success when every site that reached its database before the update still does
sites_reach_database() {
  local new_failures
  new_failures="$(newly_failing_sites "${SITES_FAILING_BEFORE}" "$(get_sites_without_database)")"
  if [[ -n "${new_failures}" ]]; then
    echo "These sites can no longer reach their database:" >&2
    printf '  %s\n' "${new_failures//$'\n'/$'\n'  }" >&2
    return 1
  fi
  return 0
}

# Puts back the configuration saved in step 1 and restarts MariaDB
restore_previous_config() {
  echo "Restoring the previous MariaDB configuration..."
  cp -f "${ROLLBACK_DIR}/my.cnf" /etc/mysql/my.cnf
  if [[ -f "${ROLLBACK_DIR}/enginescript-limits.conf" ]]; then
    cp -p "${ROLLBACK_DIR}/enginescript-limits.conf" "${OVERRIDE_FILE}"
  fi
  rm -f "${STAGED_CONFIG}"
  systemctl daemon-reload
  systemctl restart mariadb
  if mariadb_is_serving; then
    echo "MariaDB is running with the previous configuration." >&2
  else
    echo "CRITICAL: MariaDB does not start with the previous configuration either. Check 'systemctl status mariadb' and /var/log/mysql/mysql-error.log." >&2
    echo "The databases were saved before the update in ${ROLLBACK_DIR}/all-databases.sql.zst." >&2
  fi
}

# Runs when the script ends, with any result, once it has changed the repository. After a move
# to a new series that did not happen, the previous repository comes back: with the new one, a
# later apt upgrade would make the move without a backup. Then the installed series' repository
# replaces the one for a single release.
finish_repository() {
  local installed
  installed="$(mariadb_installed_version)"
  if [[ "${installed%.*}" != "${TARGET_VER%.*}" ]]; then
    rm -f /etc/apt/sources.list.d/mariadb.list /etc/apt/sources.list.d/mariadb.sources
    cp -p "${ROLLBACK_DIR}"/apt-sources/mariadb.* /etc/apt/sources.list.d/ 2> /dev/null
    echo "MariaDB's previous package repository was put back." >&2
  fi
  use_mariadb_series_repository || true
}

# One update at a time (the lock is shared with es.update and the other software updates)
acquire_lock "update" || exit 1

# Prompt for EngineScript Update. After it, run the new copy of this script: bash keeps running
# the text of the file it started with, and the shared functions sourced above are the old ones.
if [[ "${ES_ENGINESCRIPT_UPDATED:-0}" != "1" ]]; then
    if prompt_yes_no "Do you want to update EngineScript before continuing?\nThis will ensure you have the latest core scripts and variables."; then
        run_step "EngineScript Update" /usr/local/bin/enginescript/scripts/update/enginescript-update.sh
        ES_ENGINESCRIPT_UPDATED=1 exec bash /usr/local/bin/enginescript/scripts/update/mariadb-update.sh "${SCRIPT_ARGS[@]}"
    else
        echo "Skipping EngineScript update."
    fi
fi

# The release to install (chosen after the EngineScript update, which can change both variables)
INSTALLED_VER="$(mariadb_installed_version)"
if [[ -n "${REQUESTED_VER}" ]]; then
  if [[ "${REQUESTED_VER}" != "${MARIADB_VER}" && "${REQUESTED_VER}" != "${MARIADB_PREV_VER:-}" ]]; then
    echo "Error: EngineScript installs MariaDB ${MARIADB_VER}${MARIADB_PREV_VER:+ (or ${MARIADB_PREV_VER} on servers that keep the ${MARIADB_PREV_VER%.*} series)}, not ${REQUESTED_VER}." >&2
    exit 1
  fi
  TARGET_VER="${REQUESTED_VER}"
else
  TARGET_VER="${MARIADB_VER}"
  if [[ -n "${MARIADB_PREV_VER:-}" && "${INSTALLED_VER%.*}" == "${MARIADB_PREV_VER%.*}" ]]; then
    echo "This server runs MariaDB ${INSTALLED_VER}. EngineScript installs MariaDB ${MARIADB_VER%.*} on new servers, and still updates the ${MARIADB_PREV_VER%.*} series."
    echo "Moving to ${MARIADB_VER%.*} cannot be undone except by restoring the database backup this update makes first."
    if ! prompt_yes_no "Move this server to MariaDB ${MARIADB_VER}? Answer n to stay on MariaDB ${MARIADB_PREV_VER%.*} and install ${MARIADB_PREV_VER}." "n"; then
      TARGET_VER="${MARIADB_PREV_VER}"
    fi
  fi
fi
# MariaDB's data files cannot go back to an older series
if [[ -n "${INSTALLED_VER}" && "${INSTALLED_VER%.*}" != "${TARGET_VER%.*}" \
  && "$(printf '%s\n' "${INSTALLED_VER%.*}" "${TARGET_VER%.*}" | sort -V | tail -n 1)" == "${INSTALLED_VER%.*}" ]]; then
  echo "Error: this server runs MariaDB ${INSTALLED_VER}, a newer series than ${TARGET_VER}. MariaDB cannot be moved back to an older series; nothing was changed." >&2
  exit 1
fi
# A newer patch release than EngineScript lists, from apt, is kept. Its own repository is used
# below: MariaDB's has priority 1000 in apt, which allows an older release.
if [[ -n "${INSTALLED_VER}" && "${INSTALLED_VER}" != "${TARGET_VER}" && "${INSTALLED_VER%.*}" == "${TARGET_VER%.*}" \
  && "$(printf '%s\n' "${INSTALLED_VER}" "${TARGET_VER}" | sort -V | tail -n 1)" == "${INSTALLED_VER}" ]]; then
  echo "This server has MariaDB ${INSTALLED_VER}, which is newer than ${TARGET_VER}. It is kept, and only the configuration is updated."
  TARGET_VER="${INSTALLED_VER}"
fi
echo "Updating MariaDB ${INSTALLED_VER:-(not installed)} to ${TARGET_VER}."

if ! mariadb_is_serving; then
  echo "Error: MariaDB is not running. Start it and fix any problem before updating, so its databases can be backed up first." >&2
  exit 1
fi

# Sites that cannot reach their database before the update (not held against it in step 5)
SITES_FAILING_BEFORE="$(get_sites_without_database)"

# 1. Back up every database, my.cnf, and the systemd override
echo "Backing up all databases and the MariaDB configuration to ${ROLLBACK_DIR}..."
rm -rf "${ROLLBACK_DIR}"
mkdir -p "${ROLLBACK_DIR}"
chmod 700 "${ROLLBACK_DIR}"

# The compressed dump is smaller than the data directory, so require that much free space
DATADIR_KB="$(du -sk /var/lib/mysql 2> /dev/null | awk '{print $1}')"
FREE_KB="$(df -Pk "${ROLLBACK_DIR}" | awk 'NR==2 {print $4}')"
if [[ -n "${DATADIR_KB}" && -n "${FREE_KB}" && "${FREE_KB}" -lt "${DATADIR_KB}" ]]; then
  echo "Error: Not enough free disk space for the pre-update database backup (need about $((DATADIR_KB / 1024)) MB, $((FREE_KB / 1024)) MB free). The update stopped; nothing was changed." >&2
  exit 1
fi

if ! (set -o pipefail; mariadb-dump --all-databases --single-transaction --routines --events --triggers --hex-blob 2>> "${ES_STEP_ERROR_LOG}" | es_compress > "${ROLLBACK_DIR}/all-databases.sql.zst"); then
  print_last_errors
  echo "Error: Could not back up the databases. The update stopped; nothing was changed." >&2
  exit 1
fi
cp -p /etc/mysql/my.cnf "${ROLLBACK_DIR}/my.cnf"
if [[ -f "${OVERRIDE_FILE}" ]]; then
  cp -p "${OVERRIDE_FILE}" "${ROLLBACK_DIR}/enginescript-limits.conf"
fi
chmod 600 "${ROLLBACK_DIR}"/*
echo "Database backup: ${ROLLBACK_DIR}/all-databases.sql.zst ($(du -h "${ROLLBACK_DIR}/all-databases.sql.zst" | cut -f1))"

# Older installs replaced /etc/mysql/my.cnf, the MariaDB packages' link to
# /etc/mysql/mariadb.cnf, with a regular file, and left the untuned template (with SED
# placeholders) in mariadb.cnf. A package upgrade restores the link, so MariaDB would restart on
# that template. Put the current configuration into mariadb.cnf and restore the link first; the
# content MariaDB reads does not change.
if [[ -f /etc/mysql/my.cnf && ! -L /etc/mysql/my.cnf && -f /etc/mysql/mariadb.cnf ]]; then
  echo "Moving the MariaDB configuration back behind the package's /etc/mysql/my.cnf link..."
  cp -f /etc/mysql/my.cnf /etc/mysql/mariadb.cnf
  if [[ -L /etc/alternatives/my.cnf ]]; then
    ln -sfn /etc/alternatives/my.cnf /etc/mysql/my.cnf
  else
    ln -sfn /etc/mysql/mariadb.cnf /etc/mysql/my.cnf
  fi
fi

# 2. Upgrade the MariaDB packages. EngineScript's configuration replaces the packaged
# /etc/mysql/mariadb.cnf, so dpkg would ask whether to keep it (and fail without a terminal);
# --force-confold keeps it, and step 3 re-applies the current template anyway.
# MariaDB's repository setup script is saved before it runs: a download that breaks off cannot run
# part of it, and a failed download stops here, before the repository list is removed.
REPO_SETUP="$(mktemp)"
if ! curl -fLsS --proto '=https' -o "${REPO_SETUP}" https://downloads.mariadb.com/MariaDB/mariadb_repo_setup 2>> "${ES_STEP_ERROR_LOG}"; then
  rm -f "${REPO_SETUP}"
  print_last_errors
  echo "Error: Could not download MariaDB's repository setup script. The update stopped; the MariaDB packages were not changed." >&2
  exit 1
fi
# The setup script refuses a version MariaDB does not publish, and then writes no repository
# list. The previous list is kept until it succeeds: without one, apt would find no newer
# MariaDB, report the installed one as current, and the update would go on as if it had worked.
mkdir -p "${ROLLBACK_DIR}/apt-sources"
cp -p /etc/apt/sources.list.d/mariadb.list /etc/apt/sources.list.d/mariadb.sources "${ROLLBACK_DIR}/apt-sources/" 2> /dev/null
rm -f /etc/apt/sources.list.d/mariadb.list
if ! bash "${REPO_SETUP}" --mariadb-server-version="${TARGET_VER}" --skip-maxscale 2>> "${ES_STEP_ERROR_LOG}"; then
  rm -f "${REPO_SETUP}"
  # The setup script's reason, shown here (print_last_errors shows it only in debug mode)
  REPO_SETUP_ERRORS="$(grep -F '[error]' "${ES_STEP_ERROR_LOG}" 2> /dev/null | sed 's/^# \[error\] //' | head -5)"
  print_last_errors
  rm -f /etc/apt/sources.list.d/mariadb.list /etc/apt/sources.list.d/mariadb.sources
  cp -p "${ROLLBACK_DIR}"/apt-sources/mariadb.* /etc/apt/sources.list.d/ 2> /dev/null
  echo "Error: MariaDB's repository setup failed for MariaDB ${TARGET_VER}: ${REPO_SETUP_ERRORS:-see /var/log/EngineScript/install-error-log.log}" >&2
  echo "The update stopped; the MariaDB packages and configuration were not changed." >&2
  exit 1
fi
rm -f "${REPO_SETUP}"
trap finish_repository EXIT
print_last_errors
debug_pause "MariaDB Repository"

apt-get update --allow-releaseinfo-change -y 2>> "${ES_STEP_ERROR_LOG}"
if ! sh -c 'DEBIAN_FRONTEND=noninteractive apt-get install -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold mariadb-server mariadb-client -y' 2>> "${ES_STEP_ERROR_LOG}"; then
  print_last_errors
  echo "Error: The MariaDB package upgrade failed. The configuration was not changed." >&2
  if ! mariadb_is_serving; then
    systemctl start mariadb
  fi
  exit 1
fi
print_last_errors
debug_pause "MariaDB Installation"

if ! mariadb_is_serving; then
  systemctl start mariadb
  if ! mariadb_is_serving; then
    echo "CRITICAL: MariaDB does not run after the package upgrade (with the previous configuration). Check 'systemctl status mariadb' and /var/log/mysql/mysql-error.log." >&2
    echo "The databases were saved before the update in ${ROLLBACK_DIR}/all-databases.sql.zst." >&2
    exit 1
  fi
fi

# 3. Prepare and check the new configuration while MariaDB keeps running
cp -f /usr/local/bin/enginescript/config/etc/mysql/my.cnf "${STAGED_CONFIG}"
# Directories for secure_file_priv and tmpdir (my.cnf); MariaDB does not start without them
install -d -o mysql -g mysql -m 750 /var/lib/mysql-files
install -d -o mysql -g mysql -m 750 /var/lib/mysql-tmp
run_step "MariaDB Configuration" /usr/local/bin/enginescript/scripts/install/mariadb/mariadb-tune.sh "${STAGED_CONFIG}"

CONFIG_PROBLEM=""
if grep -q 'SED[A-Z0-9]' "${STAGED_CONFIG}"; then
  CONFIG_PROBLEM="placeholders were not filled in: $(grep -o 'SED[A-Z0-9]*' "${STAGED_CONFIG}" | sort -u | tr '\n' ' ')"
else
  # Exits non-zero for unknown options; invalid values are reported as [ERROR] lines
  CHECK_OUTPUT="$(mariadbd --defaults-file="${STAGED_CONFIG}" --help --verbose 2>&1 > /dev/null)"
  CHECK_RC=$?
  if [[ "${CHECK_RC}" -ne 0 ]] || grep -q '\[ERROR\]' <<< "${CHECK_OUTPUT}"; then
    CONFIG_PROBLEM="$(grep -E '\[(ERROR|Warning)\]' <<< "${CHECK_OUTPUT}" | head -5)"
    CONFIG_PROBLEM="${CONFIG_PROBLEM:-mariadbd exited with ${CHECK_RC}}"
  fi
fi
if [[ -n "${CONFIG_PROBLEM}" ]]; then
  echo "ERROR: The new MariaDB configuration failed its check:" >&2
  printf '  %s\n' "${CONFIG_PROBLEM//$'\n'/$'\n'  }" >&2
  mv -f "${STAGED_CONFIG}" "${ROLLBACK_DIR}/my.cnf.failed"
  if [[ -f "${ROLLBACK_DIR}/enginescript-limits.conf" ]]; then
    cp -p "${ROLLBACK_DIR}/enginescript-limits.conf" "${OVERRIDE_FILE}"
    systemctl daemon-reload
  fi
  echo "The update kept the previous configuration (the failed one is in ${ROLLBACK_DIR}/my.cnf.failed). MariaDB was not restarted with it." >&2
  exit 1
fi

# 4. Swap the new configuration in and restart once. cp (like mariadb-install.sh) writes
# through /etc/mysql/my.cnf, which the MariaDB packages manage as a link to mariadb.cnf.
cp -f "${STAGED_CONFIG}" /etc/mysql/my.cnf
rm -f "${STAGED_CONFIG}"
systemctl daemon-reload

# 5. Verify, and restore the previous configuration on a failure
if ! systemctl restart mariadb || ! mariadb_is_serving || ! sites_reach_database; then
  echo "ERROR: MariaDB did not start correctly with the new configuration, or a site lost its database." >&2
  systemctl status mariadb --no-pager 2>&1 | tail -15
  restore_previous_config
  echo "The update restored the previous configuration. The MariaDB packages stay upgraded." >&2
  exit 1
fi
echo "PASSED: MariaDB is running with the new configuration."

# MariaDB Database Upgrade (system tables for the new version)
run_step "MariaDB Database Upgrade" mariadb-upgrade --force

# Since MariaDB 12.3 the server packages no longer depend on Galera (cluster use installs
# mariadb-server-galera). After a move from an older series, galera-4 and the packages only it
# needed (pv, stunnel4) are left installed; apt removes what nothing depends on any more.
if grep -q 'ok installed' < <(dpkg-query -W -f='${Status}' galera-4 2> /dev/null) \
  && ! grep -q 'ok installed' < <(dpkg-query -W -f='${Status}' mariadb-server-galera 2> /dev/null) \
  && grep -q '^Remv galera-4 ' < <(apt-get -s autoremove 2> /dev/null); then
  echo "Removing galera-4, which MariaDB ${TARGET_VER%.*} no longer uses..."
  DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y 2>> "${ES_STEP_ERROR_LOG}"
  print_last_errors
fi

set_install_state "MARIADB" "1"

mariadbd --verbose --help 2>/dev/null | sed -n '/^Variables (--variable-name=value)/,$p'
