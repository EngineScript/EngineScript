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


# Define BOLD and NORMAL terminal codes using tput if available
if command -v tput > /dev/null; then
    BOLD=$(tput bold)
    NORMAL=$(tput sgr0)
else
    # Fallback if tput is not available
    BOLD=""
    NORMAL=""
fi

# Print the information. The text is printf's argument, not its format, so a % or a backslash in it
# prints as written; double quotes expand ${BOLD} and ${NORMAL} and keep the newlines.
printf '%s' "${BOLD}EngineScript Commands:${NORMAL}
--------------------------------
es.backup           - Backs up every site's database and files and the EngineScript configuration now (and to S3 if enabled)
es.cache            - Clears FastCGI cache, OPcache, and Redis (server-wide)
es.cloudflare-cache - Clears Cloudflare's cache for one site or all sites
es.config           - Opens the configuration file in Nano
es.debug            - Displays debug information for EngineScript
es.debugmode        - Turns debug mode on or off (pauses after each install and update step); on, off, or status
es.help             - Displays EngineScript commands and locations
es.images           - Losslessly compress all images in the WordPress /uploads directory (server-wide)
es.info             - Displays server information
es.install          - Runs the main EngineScript install script
es.menu             - EngineScript menu
es.permissions      - Resets the permissions of all files in the WordPress directory (server-wide)
es.restart          - Restarts Nginx and PHP-FPM (starts Redis if it is down)
es.sites            - Lists all WordPress sites installed on the server
es.update           - Updates EngineScript
es.variables        - Opens the variable file in Nano. This file resets when EngineScript is updated

${BOLD}EngineScript Locations:${NORMAL}
-----------------------
/etc/mysql                  - MySQL (MariaDB) config
/etc/nginx                  - Nginx config
/etc/php                    - PHP config
/etc/redis                  - Redis config
/home/EngineScript          - EngineScript user directories
/usr/local/bin/enginescript - EngineScript source
/var/lib/mysql              - MySQL database
/var/log                    - Server logs
/var/www/admin/control-panel - EngineScript Admin Dashboard
/var/www/admin/tools        - Admin tools (phpMyAdmin, TinyFileManager, etc.)
/var/www/sites/YOURDOMAIN/html - Root directory for your WordPress installation
"
