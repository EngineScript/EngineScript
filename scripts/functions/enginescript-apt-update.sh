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

# Update & Upgrade
# EngineScript replaces some packages' configuration files (for example /etc/redis/redis.conf),
# so dpkg would ask whether to keep them on an upgrade, and fail without a terminal. Keep them.
# ucf asks the same for its own files (for example php.ini) and needs UCF_FORCE_CONFFOLD. Do not
# add --force-confdef: Ubuntu 26.04's ucf then ignores UCF_FORCE_CONFFOLD and asks.
# Exits non-zero when either command fails, so a caller can stop instead of installing from
# stale package lists.
apt_update_with_retry || exit 1
UCF_FORCE_CONFFOLD=1 apt-get upgrade -y -o Dpkg::Options::=--force-confold || {
  echo "Error: apt-get upgrade failed." >&2
  exit 1
}
