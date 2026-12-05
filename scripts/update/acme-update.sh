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

# acme.sh is pinned to the release in ACME_SH_VER: a server on any other version gets it, from its
# signed git tag (update_acme_sh_release), and acme.sh's own daily self-upgrade stays off. A new
# release reaches servers when EngineScript's version check raises ACME_SH_VER.
if ! update_acme_sh_release /root/.acme.sh 2>> "${ES_STEP_ERROR_LOG}"; then
    echo "acme.sh update failed. See /var/log/EngineScript/install-error-log.log for details." >&2
    exit 1
fi
