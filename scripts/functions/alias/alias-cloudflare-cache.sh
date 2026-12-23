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
#
# es.cloudflare-cache [<domain>|all]: clear one site or every site from Cloudflare's cache. Without
# an argument it asks which. es.cache clears the server's own caches and leaves Cloudflare's alone,
# because every file Cloudflare drops is asked from this server again.

if [[ "$#" -gt 1 ]]; then
  echo "Usage: es.cloudflare-cache [<domain>|all]" >&2
  exit 1
fi

target="${1:-}"
if [[ -z "${target}" ]]; then
  select_site "All sites" || exit 0
  target="${SELECTED_SITE}"
  if [[ "${target}" == "All sites" ]]; then
    target="all"
  fi
fi
target="${target,,}"

SITES=()
es_sites

if [[ "${target}" == "all" ]]; then
  if [[ "${#SITES[@]}" -eq 0 ]]; then
    echo "There are no sites on this server yet."
    exit 0
  fi
  echo "This clears Cloudflare's cache for all ${#SITES[@]} site(s). Until it fills up again, Cloudflare"
  echo "asks this server for every file, so the server is busier for a while."
  prompt_yes_no "Clear them all?" n || exit 0
  clear_cloudflare_caches "${SITES[@]}"
  exit
fi

for site in "${SITES[@]}"; do
  if [[ "${site}" == "${target}" ]]; then
    clear_cloudflare_caches "${site}"
    exit
  fi
done
echo "Error: ${target} is not a site on this server. List the sites with es.sites." >&2
exit 1
