#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript - A High-Performance WordPress Server Built on Ubuntu and Cloudflare
#----------------------------------------------------------------------------------
# Website:      https://EngineScript.com
# GitHub:       https://github.com/Enginescript/EngineScript
# License:      GPL v3.0
#----------------------------------------------------------------------------------

# WPScan: look for known vulnerabilities in a site's WordPress, plugins, and themes.
# Needs prompt_yes_no (enginescript-prompts.sh) and the WPSCANAPI option.


# ----------------------------------------------------------------
# Print the folder names of a site's installed plugins or themes, active or not, one per line.
# The site's own code can create folders there, so a name that is not a plain one is left out.
# ES_SITES_DIR overrides /var/www/sites (for tests).
# Usage: wpscan_installed <site> <plugins|themes>
function wpscan_installed() {
    find "${ES_SITES_DIR:-/var/www/sites}/$1/html/wp-content/$2" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2> /dev/null \
        | grep -xE '[A-Za-z0-9_][A-Za-z0-9._-]*' | LC_ALL=C sort
}


# ----------------------------------------------------------------
# Print how many API requests the WPScan token has left today: a number, "unlimited", or nothing
# when WPScan does not say (no connection, or a token it does not accept)
function wpscan_requests_left() {
    local left
    # The token goes to curl on stdin: other users can read a command's arguments
    left="$(printf 'header = "Authorization: Token token=%s"\n' "${WPSCANAPI}" \
        | curl -sS --proto '=https' --max-time 20 -K - https://wpscan.com/api/v4/status 2> /dev/null \
        | jq -r '.requests_remaining' 2> /dev/null)"
    if [[ "${left}" == "-1" ]]; then
        echo "unlimited"
    elif [[ "${left}" =~ ^[0-9]+$ ]]; then
        echo "${left}"
    fi
}


# ----------------------------------------------------------------
# Run WPScan on a site, and have it look for the plugins and themes that are installed there. The
# names go in files, one per line: WPScan 3 (on Ubuntu 24.04) does not accept a long list as an
# argument. WPScan 3 also needs the rest spelled out, which is the default in WPScan 4: "mixed"
# asks the site for each name instead of only reading its pages, and -e at makes it use the list of
# themes (the lists replace the "all" that ap and at stand for). cb looks for copies of
# wp-config.php that anyone can download. Threshold 0: no limit on how many it may find.
# Usage: wpscan_run <site>
function wpscan_run() {
    local site="$1" lists type args=() status=0
    lists="$(mktemp -d)" || return 1
    args=(--url "https://${site}" --enumerate "ap,at,cb")
    for type in plugins themes; do
        wpscan_installed "${site}" "${type}" > "${lists}/${type}"
        if [[ -s "${lists}/${type}" ]]; then
            args+=("--${type}-list" "${lists}/${type}" "--${type}-detection" mixed "--${type}-threshold" 0)
        fi
    done
    wpscan "${args[@]}" || status=$?
    rm -rf "${lists}"
    return "${status}"
}


# ----------------------------------------------------------------
# Scan a site. WPScan looks at a site from outside, so it only finds the plugins and themes it
# looks for: it gets the names of the installed ones (wpscan_run).
#
# Vulnerabilities come from WPScan's API: one request for WordPress, and one for each plugin and
# theme. When the token's daily requests run out during a scan, WPScan shows the rest without
# vulnerabilities and without a warning, so this counts them first.
# Usage: wpscan_site <site>
function wpscan_site() {
    local site="$1" plugins themes needed left="" status=0
    plugins="$(wpscan_installed "${site}" plugins | wc -l)"
    themes="$(wpscan_installed "${site}" themes | wc -l)"
    needed=$((1 + plugins + themes))

    echo ""
    echo "Installed on ${site}: $((plugins)) plugins and $((themes)) themes."
    if [[ -z "${WPSCANAPI:-}" || "${WPSCANAPI}" == "PLACEHOLDER" ]]; then
        echo ""
        echo "WARNING: WPSCANAPI is not set, so this scan cannot show known vulnerabilities. It only shows"
        echo "what WPScan finds from outside. For the vulnerabilities, create an API token at"
        echo "https://wpscan.com/register and add it with es.config. A free token has 25 requests a day;"
        echo "WPScan requires a paid plan for commercial use."
        echo ""
        wpscan_run "${site}"
        return
    fi

    left="$(wpscan_requests_left)"
    echo "The scan uses about ${needed} of your WPScan API token's daily requests (left today: ${left:-unknown})."
    if [[ "${left}" == "0" ]]; then
        echo "There are none left, so WPScan cannot check for vulnerabilities. Try again tomorrow."
        return 1
    fi
    if [[ "${left}" =~ ^[0-9]+$ && "${left}" -lt "${needed}" ]]; then
        echo ""
        echo "WARNING: That is not enough for the whole scan. After the last request, WPScan shows plugins and"
        echo "themes without vulnerabilities, even when they have some."
        prompt_yes_no "Scan anyway?" "n" || return 1
    fi
    echo ""

    # WPScan reads the token from its environment, which other users cannot read
    WPSCAN_API_TOKEN="${WPSCANAPI}" wpscan_run "${site}" || status=$?

    if [[ "$(wpscan_requests_left)" == "0" ]]; then
        echo ""
        echo "WARNING: The API token's daily requests ran out, so this scan may not be complete. A plugin or"
        echo "theme shown without vulnerabilities may still have some."
    fi
    return "${status}"
}
