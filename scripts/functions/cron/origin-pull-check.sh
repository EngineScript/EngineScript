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

# Sites switched to their own Cloudflare origin certificate (Domain Configuration Tools): after 24
# hours, Nginx accepts only the site's own; the client certificate is renewed 60 days before it
# expires; a site switched off goes back to Cloudflare's shared certificate after 24 hours
# (origin_pull_daily). Daily, from the daily maintenance job.
origin_pull_daily
