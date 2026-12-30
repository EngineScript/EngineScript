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

printf "Please select the site you want to scan for issues\n"
select_site || exit 0
cd "/var/www/sites/${SELECTED_SITE}/html" || exit 1

# The scan loads the site's WordPress, plugins, and wp-cli.yml, so it runs as www-data, as the
# site's own code does. WP-CLI finds the doctor command in the shared packages folder, which root
# owns (wp_cli_packages_dir).
WP_CLI_PACKAGES_DIR="$(wp_cli_packages_dir)"
if [[ ! -d "${WP_CLI_PACKAGES_DIR}/vendor/wp-cli/doctor-command" ]]; then
  echo "The WP-CLI doctor command is not installed. Run Update Server Tools (es.menu > Update Software), then try again."
  pause
  exit 1
fi
echo "WP-CLI Doctor is running. The scan may take a bit; stand by for results."
run_as_www_data env WP_CLI_PACKAGES_DIR="${WP_CLI_PACKAGES_DIR}" wp doctor check --all

# Ask user to acknowledge that the scan has completed before moving on
pause
