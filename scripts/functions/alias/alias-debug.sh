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

# Add proper error handling for critical operations
set -o pipefail

# Create temp file with date stamp
DEBUG_FILE="/tmp/enginescript-debug-$(date +%Y%m%d-%H%M%S 2>/dev/null || echo "unknown").md"

# ANSI color codes
NORMAL="\e[0m"
GREEN="\e[32m"
YELLOW="\e[33m"

# Persistent error log path
ERROR_LOG="/var/log/EngineScript/install-error-log.log"

# Function to log errors to persistent error log
log_error() {
    echo -e "$1" >> "$ERROR_LOG"
}

# Function to write to both console, file, and error log if applicable
debug_print() {
    echo -e "$1"
    echo -e "$2" >> "$DEBUG_FILE"
    if [[ "$1" == *"ERROR"* || "$1" == *"FAILED"* ]]; then
        log_error "$1"
    fi
}

# Get server info from alias-server-info.sh functions
get_server_info() {
    # System Info with error checking
    if ! BIT_TYPE=$(getconf LONG_BIT 2>/dev/null); then
        BIT_TYPE="unknown"
        debug_print "WARNING: Failed to retrieve system architecture." "WARNING: Failed to retrieve system architecture."
    fi
    
    if ! IP_ADDRESS=$(hostname -I 2>/dev/null | awk '{print $1}'); then
        IP_ADDRESS="unknown"
        debug_print "WARNING: Failed to retrieve IP address." "WARNING: Failed to retrieve IP address."
    fi
    
    # The release, from /etc/os-release (lsb_release is not on every server)
    UBUNTU_TYPE="$(. /etc/os-release 2>/dev/null && echo "${NAME:-}")"
    if [[ -z "${UBUNTU_TYPE}" ]]; then
        UBUNTU_TYPE="unknown"
        debug_print "WARNING: Failed to retrieve Ubuntu type." "WARNING: Failed to retrieve Ubuntu type."
    fi

    UBUNTU_VERSION="$(. /etc/os-release 2>/dev/null && echo "${VERSION_ID:-}")"
    if [[ -z "${UBUNTU_VERSION}" ]]; then
        UBUNTU_VERSION="unknown"
        debug_print "WARNING: Failed to retrieve Ubuntu version." "WARNING: Failed to retrieve Ubuntu version."
    fi

    UBUNTU_CODENAME="$(. /etc/os-release 2>/dev/null && echo "${VERSION_CODENAME:-}")"
    if [[ -z "${UBUNTU_CODENAME}" ]]; then
        UBUNTU_CODENAME="unknown"
        debug_print "WARNING: Failed to retrieve Ubuntu codename." "WARNING: Failed to retrieve Ubuntu codename."
    fi
    
    # CPU Info with enhanced error checking
    if ! CPU_INFO=$(lscpu 2>/dev/null | grep -E "^Model name:" | cut -d":" -f2 | xargs); then
        CPU_INFO="unknown"
        debug_print "WARNING: Failed to retrieve CPU model information." "WARNING: Failed to retrieve CPU model information."
    fi
    
    if ! CPU_CORES=$(nproc 2>/dev/null); then
        CPU_CORES="unknown"
        debug_print "WARNING: Failed to retrieve CPU core count." "WARNING: Failed to retrieve CPU core count."
    fi
    
    # Memory Info with error checking
    if ! TOTAL_RAM=$(free -h 2>/dev/null | awk '/^Mem:/ {print $2}'); then
        TOTAL_RAM="unknown"
        debug_print "WARNING: Failed to retrieve total RAM." "WARNING: Failed to retrieve total RAM."
    fi
    
    if ! USED_RAM=$(free -h 2>/dev/null | awk '/^Mem:/ {print $3}'); then
        USED_RAM="unknown"
        debug_print "WARNING: Failed to retrieve used RAM." "WARNING: Failed to retrieve used RAM."
    fi
    
    if ! FREE_RAM=$(free -h 2>/dev/null | awk '/^Mem:/ {print $4}'); then
        FREE_RAM="unknown"
        debug_print "WARNING: Failed to retrieve free RAM." "WARNING: Failed to retrieve free RAM."
    fi
    
    if ! SWAP_TOTAL=$(free -h 2>/dev/null | awk '/^Swap:/ {print $2}'); then
        SWAP_TOTAL="unknown"
        debug_print "WARNING: Failed to retrieve total swap." "WARNING: Failed to retrieve total swap."
    fi
    
    if ! SWAP_USED=$(free -h 2>/dev/null | awk '/^Swap:/ {print $3}'); then
        SWAP_USED="unknown"
        debug_print "WARNING: Failed to retrieve used swap." "WARNING: Failed to retrieve used swap."
    fi
    
    # Disk Info with error checking
    if ! ROOT_TOTAL=$(df -h / 2>/dev/null | awk 'NR==2 {print $2}'); then
        ROOT_TOTAL="unknown"
        debug_print "WARNING: Failed to retrieve root disk total." "WARNING: Failed to retrieve root disk total."
    fi
    
    if ! ROOT_USED=$(df -h / 2>/dev/null | awk 'NR==2 {print $3}'); then
        ROOT_USED="unknown"
        debug_print "WARNING: Failed to retrieve root disk used." "WARNING: Failed to retrieve root disk used."
    fi
    
    if ! ROOT_FREE=$(df -h / 2>/dev/null | awk 'NR==2 {print $4}'); then
        ROOT_FREE="unknown"
        debug_print "WARNING: Failed to retrieve root disk free." "WARNING: Failed to retrieve root disk free."
    fi
    
    if ! ROOT_PCENT=$(df -h / 2>/dev/null | awk 'NR==2 {print $5}'); then
        ROOT_PCENT="unknown"
        debug_print "WARNING: Failed to retrieve root disk percentage." "WARNING: Failed to retrieve root disk percentage."
    fi
    
}

# Start debug report
debug_print "\n# EngineScript Debug Report\n" "# EngineScript Debug Report\n"
debug_print "Generated: $(date '+%Y-%m-%d %H:%M:%S')\n" "Generated: $(date '+%Y-%m-%d %H:%M:%S')\n"

# Get server info
get_server_info

# Basic Information
debug_print "## Basic Information\n" "## Basic Information\n"
debug_print "| Component | Value |" "| Component | Value |"
debug_print "|-----------|--------|" "|-----------|--------|"
debug_print "Architecture | ${BIT_TYPE}-bit" "| Architecture | \`${BIT_TYPE}-bit\` |"
debug_print "Ubuntu Version | ${UBUNTU_TYPE} ${UBUNTU_VERSION} (${UBUNTU_CODENAME})" "| Ubuntu Version | \`${UBUNTU_TYPE} ${UBUNTU_VERSION} (${UBUNTU_CODENAME})\` |"

# System Information
debug_print "\n## System Information\n" "\n## System Information\n"
debug_print "| Component | Details |" "| Component | Details |"
debug_print "|-----------|----------|" "|-----------|----------|"
HOSTNAME_VAL=$(hostname 2>/dev/null || echo "unknown")
debug_print "Hostname | ${HOSTNAME_VAL}" "| Hostname | \`${HOSTNAME_VAL}\` |"
debug_print "IP Address | ${IP_ADDRESS}" "| IP Address | \`${IP_ADDRESS}\` |"
debug_print "CPU Model | ${CPU_INFO}" "| CPU Model | \`${CPU_INFO}\` |"
debug_print "CPU Cores | ${CPU_CORES}" "| CPU Cores | \`${CPU_CORES}\` |"

# Network Information
debug_print "\n## Network Information\n" "\n## Network Information\n"
debug_print "### IP Addresses\n" "### IP Addresses\n"
debug_print "| Interface | IP Address |" "| Interface | IP Address |"
debug_print "|-----------|------------|" "|-----------|------------|"
if ip -4 addr show 2>/dev/null | grep inet >/dev/null 2>&1; then
    ip -4 addr show 2>/dev/null | grep inet | while read -r line; do
        if IFACE=$(echo "$line" | awk '{print $NF}' 2>/dev/null) && IP=$(echo "$line" | awk '{print $2}' | cut -d/ -f1 2>/dev/null); then
            debug_print "${IFACE} | ${IP}" "| ${IFACE} | \`${IP}\` |"
        fi
    done
else
    debug_print "Unknown | Unable to retrieve" "| Unknown | \`Unable to retrieve\` |"
fi

debug_print "\n\n"

debug_print "\n### Active Ports\n" "### Active Ports\n"
debug_print "\`\`\`" "\`\`\`"
NETSTAT_OUTPUT=$(netstat -tuln 2>/dev/null | grep LISTEN || echo "Unable to retrieve port information")
debug_print "${NETSTAT_OUTPUT}" "${NETSTAT_OUTPUT}"
debug_print "\`\`\`\n" "\`\`\`\n"

# Memory Information
debug_print "\n## Memory Information\n" "\n## Memory Information\n"
debug_print "| Type | Total | Used | Free |" "| Type | Total | Used | Free |"
debug_print "|------|-------|------|------|" "|------|-------|------|------|"
debug_print "RAM | ${TOTAL_RAM} | ${USED_RAM} | ${FREE_RAM}" "| RAM | \`${TOTAL_RAM}\` | \`${USED_RAM}\` | \`${FREE_RAM}\` |"
debug_print "Swap | ${SWAP_TOTAL} | ${SWAP_USED} | N/A" "| Swap | \`${SWAP_TOTAL}\` | \`${SWAP_USED}\` | \`N/A\` |"

# Disk Information
debug_print "\n## Disk Information\n" "\n## Disk Information\n"
debug_print "| Mount | Total | Used | Free | Usage |" "| Mount | Total | Used | Free | Usage |"
debug_print "|-------|-------|------|------|-------|" "|-------|-------|------|------|-------|"
debug_print "Root (/) | ${ROOT_TOTAL} | ${ROOT_USED} | ${ROOT_FREE} | ${ROOT_PCENT}" "| Root (/) | \`${ROOT_TOTAL}\` | \`${ROOT_USED}\` | \`${ROOT_FREE}\` | \`${ROOT_PCENT}\` |"

# Configuration Review
debug_print "\n## Configuration Review\n" "\n## Configuration Review\n"

# EngineScript Install Options
debug_print "### EngineScript Install Options\n" "### EngineScript Install Options\n"
debug_print "| Option | Value |" "| Option | Value |"
debug_print "|--------|--------|" "|--------|--------|"
# Settings only: this report is meant for GitHub issues, so it never shows credentials
for setting_name in "${ENGINESCRIPT_SETTING_NAMES[@]}"; do
    debug_print "${setting_name} | ${!setting_name}" "| ${setting_name} | \`${!setting_name}\` |"
done

# Backup Settings
debug_print "\n### Backup Configuration\n" "\n### Backup Configuration\n"
resolve_backup_settings
debug_print "| Backup | Setting |" "| Backup | Setting |"
debug_print "|--------|---------|" "|--------|---------|"
debug_print "Databases | ${BACKUP_DATABASE_FREQUENCY}, keep ${BACKUP_DATABASE_KEEP_DAYS} days" "| Databases | \`${BACKUP_DATABASE_FREQUENCY}\`, keep ${BACKUP_DATABASE_KEEP_DAYS} days |"
debug_print "Files (site archive) | ${BACKUP_FILES_FREQUENCY}, keep ${BACKUP_FILES_KEEP_COPIES} copies" "| Files (site archive) | \`${BACKUP_FILES_FREQUENCY}\`, keep ${BACKUP_FILES_KEEP_COPIES} copies |"
debug_print "EngineScript configuration | ${BACKUP_CONFIG_FREQUENCY}, keep ${BACKUP_CONFIG_KEEP_DAYS} days" "| EngineScript configuration | \`${BACKUP_CONFIG_FREQUENCY}\`, keep ${BACKUP_CONFIG_KEEP_DAYS} days |"
debug_print "Amazon S3 | ${BACKUP_S3} (configuration: ${BACKUP_S3_INCLUDE_CONFIG}, keep: ${BACKUP_S3_KEEP_DAYS:-not deleted})" "| Amazon S3 | \`${BACKUP_S3}\` (configuration: ${BACKUP_S3_INCLUDE_CONFIG}, keep: ${BACKUP_S3_KEEP_DAYS:-not deleted}) |"

# Automatic Software Updates: each part's switch, the last automatic update, and a release that
# waits or failed (software-auto-update.sh)
debug_print "\n### Automatic Software Updates\n" "\n### Automatic Software Updates\n"
source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-auto-update.sh
resolve_auto_update_settings
AUTO_UPDATE_STATE_DIR="$(auto_update_dir)"
debug_print "| Part | Switch | Last automatic update | Waiting | Failed |" "| Part | Switch | Last automatic update | Waiting | Failed |"
debug_print "|------|--------|-----------------------|---------|--------|" "|------|--------|-----------------------|---------|--------|"
auto_part="nginx"
auto_setting="AUTO_UPDATE_${auto_part^^}"
auto_switch="${!auto_setting}"
if auto_update_paused "${auto_part}"; then
    auto_switch="${auto_switch} (paused by EngineScript)"
fi
auto_last="$(cat "${AUTO_UPDATE_STATE_DIR}/${auto_part}.last" 2> /dev/null)"
# The waiting release, with the day the server first saw it
auto_waiting="$(paste -sd' ' "${AUTO_UPDATE_STATE_DIR}/${auto_part}.pending" 2> /dev/null)"
auto_failed="$(cat "${AUTO_UPDATE_STATE_DIR}/${auto_part}.failed" 2> /dev/null)"
debug_print "${auto_part} | ${auto_switch} | ${auto_last:-none} | ${auto_waiting:-none} | ${auto_failed:-none}" \
    "| ${auto_part} | \`${auto_switch}\` | ${auto_last:-none} | ${auto_waiting:-none} | ${auto_failed:-none} |"

# Software Versions: what is installed, beside the version this copy of EngineScript installs
debug_print "\n## Software Versions\n" "\n## Software Versions\n"
debug_print "| Software | Installed | EngineScript's version |" "| Software | Installed | EngineScript's version |"
debug_print "|----------|-----------|------------------------|" "|----------|-----------|------------------------|"
# Usage: version_row <software> <installed version, or nothing> <EngineScript's version>
version_row() {
    debug_print "$1 | ${2:-not found} | $3" "| $1 | \`${2:-not found}\` | \`$3\` |"
}
ES_NGINX_BUILD="$(nginx_build_fingerprint)"
PHP_PACKAGE_VER="$(dpkg-query -W -f='${Version}' "php${PHP_VER}-fpm" 2> /dev/null)"
# phpMyAdmin's folder has an empty file named after its release
PHPMYADMIN_INSTALLED="$(find /var/www/admin/tools/phpmyadmin -maxdepth 1 -name 'RELEASE-DATE-*' 2> /dev/null | sed -n '1s/.*RELEASE-DATE-//p')"
# shellcheck disable=SC2153  # MARIADB_VER comes from enginescript-variables.txt
version_row "MariaDB" "$(mariadb_installed_version)" "${MARIADB_VER}${MARIADB_PREV_VER:+ (previous series: ${MARIADB_PREV_VER})}"
version_row "NGINX" "$(nginx_installed_part nginx)" "${NGINX_VER}"
version_row "OpenSSL (in NGINX)" "$(nginx_installed_part openssl)" "${OPENSSL_VER}"
version_row "PCRE2 (in NGINX)" "$(nginx_installed_part pcre2)" "${PCRE2_VER}"
version_row "PHP" "${PHP_PACKAGE_VER%%[-+~]*}" "${PHP_CONFIGURED_VER}"
version_row "phpMyAdmin" "${PHPMYADMIN_INSTALLED}" "${PHPMYADMIN_VER}"
version_row "Zlib (in NGINX)" "$(nginx_installed_part zlib)" "$(sed -n 's/.* zlib=\([^ ]*\).*/\1/p' <<< "${ES_NGINX_BUILD}")"

# NGINX Details
debug_print "\n### NGINX Configuration\n" "\n### NGINX Configuration\n"
debug_print "\`\`\`" "\`\`\`"
NGINX_INFO=$(nginx -V 2>&1)
debug_print "${NGINX_INFO}" "${NGINX_INFO}"
debug_print "\`\`\`\n" "\`\`\`\n"

debug_print "#### NGINX Modules\n" "#### NGINX Modules\n"
debug_print "\`\`\`" "\`\`\`"
NGINX_MODULES=$(nginx -V 2>&1 | grep -oP "(?<=--with-)[^\s]+")
debug_print "${NGINX_MODULES}" "${NGINX_MODULES}"
debug_print "\`\`\`\n" "\`\`\`\n"

debug_print "#### NGINX Configuration Test\n" "#### NGINX Configuration Test\n"
if ! nginx -t 2>&1; then
    debug_print "ERROR: NGINX configuration test failed." "ERROR: NGINX configuration test failed."
fi
debug_print "\`\`\`" "\`\`\`"
NGINX_TEST=$(nginx -t 2>&1)
debug_print "${NGINX_TEST}" "${NGINX_TEST}"
debug_print "\`\`\`\n" "\`\`\`\n"

debug_print "#### NGINX Security Properties\n" "#### NGINX Security Properties\n"
debug_print "\`\`\`json" "\`\`\`json"
debug_print "$(checksec --format=json --file=/usr/sbin/nginx --extended | jq -r)" "$(checksec --format=json --file=/usr/sbin/nginx --extended | jq -r)"
debug_print "\`\`\`\n" "\`\`\`\n"

# Post-quantum key exchange: what this server negotiates (a local test with the OpenSSL client
# the Nginx build compiled), and what Cloudflare used for recent requests to the admin sites
debug_print "#### Post-Quantum Key Exchange\n" "#### Post-Quantum Key Exchange\n"
debug_print "| Check | Result |" "| Check | Result |"
debug_print "|-------|--------|" "|-------|--------|"
PQ_SITES=()
mapfile -t PQ_SITES < <(SITES=(); es_sites; printf '%s\n' "${SITES[@]}")
if [[ -n "${PQ_SITES[0]:-}" ]]; then
  debug_print "Client offering only X25519MLKEM768 | $(nginx_key_exchange_probe "${PQ_SITES[0]}" X25519MLKEM768)" \
    "| Client offering only X25519MLKEM768 (${PQ_SITES[0]}) | \`$(nginx_key_exchange_probe "${PQ_SITES[0]}" X25519MLKEM768)\` |"
  debug_print "Client sending X25519 first, also offering X25519MLKEM768 | $(nginx_key_exchange_probe "${PQ_SITES[0]}" X25519:X25519MLKEM768)" \
    "| Client sending X25519 first, also offering X25519MLKEM768 | \`$(nginx_key_exchange_probe "${PQ_SITES[0]}" X25519:X25519MLKEM768)\` |"
  # Classical clients: P-384 (secp384r1) when the client supports it, whatever key share it
  # sends first; X25519 still works for a client that offers only that; P-256 alone is refused
  PQ_CLASSICAL="$(nginx_key_exchange_probe "${PQ_SITES[0]}" X25519:P-256:P-384)"
  debug_print "Client offering only classical X25519, P-256, and P-384 | ${PQ_CLASSICAL}" \
    "| Client offering only classical X25519, P-256, and P-384 | \`${PQ_CLASSICAL}\` |"
  PQ_FALLBACK="$(nginx_key_exchange_probe "${PQ_SITES[0]}" X25519)"
  debug_print "Client offering only classical X25519 (fallback) | ${PQ_FALLBACK}" \
    "| Client offering only classical X25519 (fallback) | \`${PQ_FALLBACK}\` |"
  PQ_P256="$(nginx_key_exchange_probe "${PQ_SITES[0]}" P-256)"
  debug_print "Client offering only P-256 (refused) | ${PQ_P256}" \
    "| Client offering only P-256 (refused) | \`${PQ_P256}\` |"
else
  debug_print "Local test | no site yet" "| Local test | no site yet |"
fi
PQ_COUNTS="$(key_exchange_counts /var/log/domains/admin.*-nginx-access.log | head -n 5 | awk '{ printf "%s%s %s", (NR > 1 ? ", " : ""), $2, $1 }')"
debug_print "Cloudflare's recent requests to the admin sites | ${PQ_COUNTS:-none logged yet}" \
  "| Cloudflare's recent requests to the admin sites (key exchange, requests) | \`${PQ_COUNTS:-none logged yet}\` |"

# Origin checks: who can reach the sites without going through Cloudflare, read from the files
debug_print "\n#### Origin Checks\n" "\n#### Origin Checks\n"
debug_print "| Check | Result |" "| Check | Result |"
debug_print "|-------|--------|" "|-------|--------|"
while IFS=$'\t' read -r origin_check origin_result; do
  debug_print "${origin_check} | ${origin_result}" "| ${origin_check} | ${origin_result} |"
done < <(origin_checks)

# PHP Details
debug_print "\n### PHP Configuration\n" "\n### PHP Configuration\n"
debug_print "Version:\n\`\`\`" "Version:\n\`\`\`"
debug_print "$(php -version)" "$(php -version)"
debug_print "\`\`\`\n" "\`\`\`\n"

debug_print "Loaded Modules:\n\`\`\`" "Loaded Modules:\n\`\`\`"
debug_print "$(php -m)" "$(php -m)"
debug_print "\`\`\`\n" "\`\`\`\n"

# Database Versions
debug_print "\n### Database Versions\n" "\n### Database Versions\n"
debug_print "MariaDB: $(mariadb -V)" "MariaDB: \`$(mariadb -V)\`"

debug_print "\n#### MariaDB Server Configuration\n" "#### MariaDB Server Configuration\n"
debug_print "The following variables are loaded from the .cnf files:\n" "The following variables are loaded from the .cnf files:\n"
debug_print "\`\`\`" "\`\`\`"
MARIADB_VARS=$(sudo -u mysql mariadbd --verbose --help 2>/dev/null | sed -n '/^Variables (--variable-name=value)/,$p')
if [[ -n "$MARIADB_VARS" ]]; then
    debug_print "${MARIADB_VARS}" "${MARIADB_VARS}"
else
    debug_print "Unable to retrieve MariaDB variables. Check permissions or if mariadbd is in PATH for mysql user." "Unable to retrieve MariaDB variables. Check permissions or if mariadbd is in PATH for mysql user."
fi
debug_print "\`\`\`\n" "\`\`\`\n"

debug_print "Redis: $(redis-server --version)" "Redis: \`$(redis-server --version)\`"

# Service Status
debug_print "\n## Service Status\n" "\n## Service Status\n"
debug_print "| Service | Status |" "| Service | Status |"
debug_print "|---------|---------|" "|---------|---------|"
services=(
  "nginx"
  "php${PHP_VER}-fpm"
  "mariadb"
  "redis-server"
)
for service in "${services[@]}"; do
    status=$(systemctl is-active "$service")
    if [[ "$status" == "active" ]]; then
        debug_print "${service} | ${GREEN}${status}${NORMAL}" "| ${service} | 🟢 \`${status}\` |"
    else
        debug_print "${service} | ${YELLOW}${status}${NORMAL}" "| ${service} | 🟡 \`${status}\` |"
    fi
done

# Website Status
debug_print "\n## Website Status\n" "\n## Website Status\n"
debug_print "| Domain | Status |" "| Domain | Status |"
debug_print "|--------|---------|" "|--------|---------|"

# Store first domain for header sample
first_domain=""

while IFS= read -r site; do
    # Get full domain name with error checking
    if ! site_dir=$(dirname "$site" 2>/dev/null); then
        continue # Skip if we can't get the directory
    fi
    if ! domain=$(basename "$site_dir" 2>/dev/null); then
        continue # Skip if we can't get the domain name
    fi
    
    # Store first domain encountered
    if [[ -z "$first_domain" ]]; then
        first_domain="$domain"
    fi
    
    # Get HTTP status with error handling
    if ! curl_result=$(curl -sL --proto '=https' -w "%{http_code}" "https://$domain" -o /dev/null 2>/dev/null); then
        curl_result="000" # Default to connection failed
    fi
    
    # Set status emoji
    case $curl_result in
        200) status_emoji="🟢" ;;
        301|302) status_emoji="🔄" ;;
        404) status_emoji="🟡" ;;
        *) status_emoji="🔴" ;;
    esac
    
    # Print domain and status
    debug_print "$domain | $status_emoji HTTP $curl_result" "| $domain | $status_emoji \`HTTP $curl_result\` |"
done < <(find /var/www/sites/*/html -maxdepth 0 -type d 2>/dev/null)

debug_print "\n\n"

# Show sample headers from first domain
if [[ -n "$first_domain" ]]; then
    debug_print "\n### Sample HTTP Headers\n" "\n### Sample HTTP Headers\n"
    debug_print "Below is a sample of HTTP headers from \`$first_domain\`. Other domains may have different configurations.\n" "Below is a sample of HTTP headers from \`$first_domain\`. Other domains may have different configurations.\n"
    debug_print "To check headers for other domains, use: \`curl -I https://domain.com\`\n" "To check headers for other domains, use: \`curl -I https://domain.com\`\n"
    debug_print "\`\`\`" "\`\`\`"
    debug_print "$(curl -sI "https://$first_domain" 2>/dev/null)" "$(curl -sI "https://$first_domain" 2>/dev/null)"
    debug_print "\`\`\`\n" "\`\`\`\n"
fi

# Final instructions
debug_print "\nDebug report has been saved to: ${DEBUG_FILE}" ""
debug_print "\nTo view the formatted report:" ""
debug_print "cat ${DEBUG_FILE}" ""
debug_print "\nTo copy to clipboard (if xclip is installed):" ""
debug_print "cat ${DEBUG_FILE} | xclip -selection clipboard" ""

# Add GitHub issue template
cat << 'EOF' >> "$DEBUG_FILE"

## Additional Information
<!-- Please provide any additional context about the issue you're experiencing -->

## Steps to Reproduce
1. 
2. 
3. 

## Expected Behavior
<!-- What did you expect to happen? -->

## Actual Behavior
<!-- What actually happened? -->
EOF

# Append install error log if it exists
if [[ -f /var/log/EngineScript/install-error-log.log ]]; then
    echo -e "\n## EngineScript Install Error Log (Full Contents)\n" >> "$DEBUG_FILE"
    cat /var/log/EngineScript/install-error-log.log >> "$DEBUG_FILE"
fi
