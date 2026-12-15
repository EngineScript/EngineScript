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

# WP-CLI: the release in WP_CLI_VER, with its signature checked (install_wp_cli_release)
install_wp_cli_release /usr/local/bin/wp || exit 1
WP_CLI_BIN="/usr/local/bin/wp"

# The packages add commands; WP-CLI works without them, so a package that fails to install (for
# example one not yet updated for a new WP-CLI) is reported and the install goes on.
# WP-CLI shows Composer's whole dependency resolution, so that output is shown only on a failure.
install_wp_cli_package() {
    local package="$1" output

    if ! output="$("${WP_CLI_BIN}" package install "${package}" --allow-root 2>&1)"; then
        echo "${output}" >&2
        echo "Warning: Failed to install WP-CLI package ${package}. WP-CLI works without it; install it later with: wp package install ${package} --allow-root" >&2
        return 1
    fi
    echo "Installed WP-CLI package ${package}"
}

mkdir -p ~/.wp-cli/cache
chown -R www-data:www-data ~/.wp-cli/cache
chmod 775 ~/.wp-cli/cache

# Install WP-CLI Extensions
# @stable lets Composer pick the newest release that works with the installed WP-CLI.
configure_wp_cli_package_fetching || exit 1
install_wp_cli_package "pantheon-systems/wp_launch_check:@stable"
install_wp_cli_package "wp-cli/doctor-command:@stable"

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
