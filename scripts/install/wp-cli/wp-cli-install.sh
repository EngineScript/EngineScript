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

# Root's WP-CLI commands run from /: WP-CLI loads the wp-cli.yml of the current folder
cd / || exit 1

# WP-CLI: the release in WP_CLI_VER, with its signature checked (install_wp_cli_release)
install_wp_cli_release /usr/local/bin/wp || exit 1

mkdir -p ~/.wp-cli/cache
chown -R www-data:www-data ~/.wp-cli/cache
chmod 775 ~/.wp-cli/cache

# WP-CLI's packages (wp_launch_check and doctor-command), in the folder www-data can read
# (wp_cli_packages_dir). WP-CLI works without them, so a package that fails to install (for
# example one not yet updated for a new WP-CLI) is reported and the install goes on; the daily
# WP-CLI update tries it again.
configure_wp_cli_package_fetching || exit 1
install_wp_cli_packages || true

echo ""
echo ""
echo "============================================================="
echo ""
echo "${BOLD}WP-CLI installed.${NORMAL}"
echo ""
echo "Learn about WP-CLI"
echo "https://make.wordpress.org/cli/handbook/"
echo ""
echo "============================================================="
echo ""
echo ""


sleep 5
