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

# Source the site archive builder
source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-site-archive.sh || { echo "Error: Failed to source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-site-archive.sh" >&2; exit 1; }


#----------------------------------------------------------------------------------
# Start Main Script

# Date
NOW=$(date +%m-%d-%Y-%H)

# Select site
printf "Please select the site you want to remove infected files on:\n"
select_site || exit 0
BACKUP_DIR="/home/EngineScript/site-backups/${SELECTED_SITE}/wordfence-cli-remediate-backup/${NOW}"
echo "Wordfence CLI will attempt to remediate infections of known files by reverting them back to their original version."
echo -e "\nEngineScript will now back up your site's files and database as a site archive.\n"

# A site archive, so Import Domain can restore the site from it
if ! build_site_archive "${SELECTED_SITE}" "${BACKUP_DIR}/${SELECTED_SITE}-site-archive.zip"; then
  echo ""
  echo "The backup failed (see the message above), so the remediation was not started."
  pause
  exit 1
fi

echo -e "\nBackup completed.
\n\nIf something goes wrong, the backup can be found in:
\n${BACKUP_DIR}/${SELECTED_SITE}-site-archive.zip\n\n"

# Remediate
echo -e "\nStarting the remediate process...
\n\nThis will take a while.\n\n"
sleep 3

# Remediation writes known files back to their original contents. It runs as www-data, which owns
# the site's files: a file that the site swapped for a link then leads only where the site could
# write anyway, not to a root file. Wordfence CLI reads its license from root's configuration
# (wordfence configure); www-data gets a copy of that file for this run only. The site's code runs
# as www-data too, so it could read the license while the remediation runs.
WORDFENCE_CONFIG="/root/.config/wordfence/wordfence-cli.ini"
WORDFENCE_ARGS=()
if [[ -f "${WORDFENCE_CONFIG}" && ! -L "${WORDFENCE_CONFIG}" ]]; then
  WORDFENCE_CONFIG_COPY="$(mktemp)" || exit 1
  trap 'rm -f "${WORDFENCE_CONFIG_COPY}"' EXIT
  cat "${WORDFENCE_CONFIG}" > "${WORDFENCE_CONFIG_COPY}" \
    && chown root:www-data "${WORDFENCE_CONFIG_COPY}" && chmod 640 "${WORDFENCE_CONFIG_COPY}" || exit 1
  WORDFENCE_ARGS=(--configuration "${WORDFENCE_CONFIG_COPY}")
fi
(cd / && run_as_www_data wordfence remediate "${WORDFENCE_ARGS[@]}" "/var/www/sites/${SELECTED_SITE}/html")

# Ask user to acknowledge that the scan has completed before moving on
echo ""
echo ""
echo "The remediate process has been completed."
pause
