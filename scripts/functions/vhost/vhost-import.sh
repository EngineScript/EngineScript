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

# Source shared vhost functions library
source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-shared-vhost.sh || { echo "Error: Failed to source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-shared-vhost.sh" >&2; exit 1; }

# Source shared database credential functions
source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-db-credentials.sh || { echo "Error: Failed to source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-db-credentials.sh" >&2; exit 1; }

# Source the site archive functions (manifest values and site addresses)
source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-site-archive.sh || { echo "Error: Failed to source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-site-archive.sh" >&2; exit 1; }


#----------------------------------------------------------------------------------
# Start Main Script

# One site change at a time: two at once would race on the site list and Redis numbers
acquire_lock "sites" || exit 1

# --- Define Fixed Import Paths ---
IMPORT_BASE_DIR="/home/EngineScript/temp/site-import"
WP_EXTRACTED_PATH="${IMPORT_BASE_DIR}/extracted-root" # Temporary path for extracted files
WP_FILES_EXTRACTED_PATH="${IMPORT_BASE_DIR}/extracted-files" # Temporary path for nested files archives

# EngineScript combined site archive (enginescript-site-archive.sh describes it)
# Keep this contract aligned with the EngineScript Site Exporter WordPress plugin:
#   - The user places exactly one outer .zip file in IMPORT_BASE_DIR.
#   - The ZIP must contain manifest.txt, one database/<dump>.sql.zst or .sql.gz, and one
#     files/<wordpress-files>.tar.zst or .tar.gz. EngineScript writes zstd (format version 2);
#     the plugin, and EngineScript before 2026-11-20, write gzip (version 1). Either is read.
#   - This is the only supported import format.

# Note: ALLOWED_DB_CHARSETS is now defined in enginescript-db-credentials.sh

# Build the default URL validation regex from documented components.
# Pattern intent:
# - scheme: http:// or https://
# - host: one or more DNS labels separated by dots
# - port: optional :<1-5 digits>
# - suffix: optional path/query/fragment beginning with /, ?, or #
build_default_url_validation_regex() {
  local scheme='https?://'
  local host_label='[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
  local host="(${host_label}\\.)*${host_label}"
  local port='(:[0-9]{1,5})?'
  local suffix='([/?#].*)?'

  echo "^${scheme}${host}${port}${suffix}$"
  return 0
}

# On every exit, the extracted copies of the archive go. An import that fails after its first
# change on this server is also rolled back (site_rollback_on_exit).
import_on_exit() {
    local status=$?
    rm -rf "${WP_EXTRACTED_PATH}" "${WP_FILES_EXTRACTED_PATH}"
    site_rollback_on_exit "${status}"
}
trap import_on_exit EXIT

DEFAULT_URL_VALIDATION_REGEX="$(build_default_url_validation_regex)"
readonly DEFAULT_URL_VALIDATION_REGEX
URL_VALIDATION_REGEX="${URL_VALIDATION_REGEX:-$DEFAULT_URL_VALIDATION_REGEX}"

# Print the directory containing wp-config.php for a WordPress file tree.
find_wordpress_files_source_path() {
    local search_root="$1"
    local wp_config_rel_path=""
    local wp_config_dir=""

    wp_config_rel_path=$(find "${search_root}" -name "wp-config.php" -printf "%P\n" | sort | head -n 1)
    if [[ -z "${wp_config_rel_path}" ]]; then
        return 1
    fi

    wp_config_dir="$(dirname "${wp_config_rel_path}")"
    if [[ "${wp_config_dir}" == "." ]]; then
        echo "${search_root}"
    else
        echo "${search_root}/${wp_config_dir}"
    fi

    return 0
}

# --- Instructions for Preparing Files ---
echo ""
echo "${BOLD}Preparing Files for Import:${NORMAL}"
echo "---------------------------------------------------------------------"
echo "This import process accepts one combined EngineScript site archive:"
echo ""
echo "${BOLD}Single Combined Export File (EngineScript Site Exporter format)${NORMAL}"
echo "   - Use a single .zip file containing both WordPress files and one database dump."
echo "   - EngineScript's own exports and backups contain:"
echo "       manifest.txt"
echo "       database/<site>_db_<timestamp>.sql.zst"
echo "       files/<site>_files_<timestamp>.tar.zst"
echo "     The plugin, and EngineScript before November 2026, use .sql.gz and .tar.gz. Both work."
echo "   - ${YELLOW}If you don't have the plugin on your source site:${NORMAL}"
echo "     1. Download the plugin zip from: ${UNDERLINE}https://github.com/EngineScript/enginescript-site-exporter/releases/latest${NORMAL}"
echo "     2. In your source WordPress admin area, go to 'Plugins' -> 'Add New' -> 'Upload Plugin'."
echo "     3. Upload the downloaded .zip file and activate the 'EngineScript Site Exporter' plugin."
echo "   - Once the plugin is active on your source site:"
echo "     1. Go to 'Tools' -> 'Site Exporter' in your WordPress admin."
echo "     2. Click the 'Export Site' button."
echo "     3. Download the generated .zip file (e.g., site_export_es_se_... .zip)."
echo "   - Place this single downloaded .zip file directly inside the following directory on the EngineScript server:"
echo "     \`${IMPORT_BASE_DIR}\`"
echo "     (Ensure only this one .zip file is present in ${IMPORT_BASE_DIR})"
echo "   - Only this canonical single-archive format is supported."
echo "---------------------------------------------------------------------"
prompt_continue "Press [Enter] when your files are prepared and ready" 600
# --- End Instructions ---

# Check if services are running
check_required_services

# Intro Warning
echo ""
echo "-==-==-==-==-==-==-==-==-==-==-==-==-==-==-==-==-==-==-"
echo "|   Domain Import                                     |"
echo "-==-==-==-==-==-==-==-==-==-==-==-==-==-==-==-==-==-==-"
echo ""
echo "This script will import an existing WordPress site."
echo "Please ensure the following:"
echo "  1. Exactly one combined EngineScript site export .zip is placed in:"
echo "     ${IMPORT_BASE_DIR}"
echo "  2. The combined .zip contains manifest.txt, a database dump (database/*.sql.zst or"
echo "     *.sql.gz), and the site's files (files/*.tar.zst or *.tar.gz)."
echo ""
sleep 1

# --- Function Definitions ---

# Escape a string so it can be safely embedded as a literal inside a sed/grep -E pattern.
# Escaped characters:
#   [](){}.^$*+?|\\/-
# These are ERE metacharacters or delimiter-sensitive characters in this sed usage.
escape_ere_literal_for_sed() {
    local raw="$1"
    printf '%s' "$raw" | sed -E 's#[][(){}.^$*+?|\\/-]#\\&#g'
    return 0
}

# Function to extract define values (Handles single/double quotes)
extract_define() {
    local key="$1"
    local escaped_key
    escaped_key=$(escape_ere_literal_for_sed "$key")
    # Find the line defining the key
    local line
    line=$(grep -E "^\s*define\(\s*['\"]${escaped_key}['\"]\s*," "$WP_CONFIG_PATH")
    # Extract the value between single or double quotes after the comma
    local value
    value=$(echo "$line" | sed -E "s/.*,\s*['\"]([^'\"]*)['\"].*/\1/")
    echo "$value"
}

# Function to extract table prefix from the database dump file
extract_prefix_from_db() {
    local db_file="$1"
    local prefix=""
    local grep_cmd="grep"
    # Look for CREATE TABLE or INSERT INTO lines with common tables (_options or _users)
    # Capture the table name between backticks/quotes, then strip _options/_users to derive prefix
    local search_pattern="(CREATE TABLE|INSERT INTO)[[:space:]]+(\`|\")[^\`\"]+_(options|users)(\`|\")"
    # [^\`\"]+ finds the table even when its name has other characters; the caller then refuses a
    # prefix WordPress would not accept (site_archive_valid_table_prefix)
    local table_name=""

    # A compressed dump (.sql.zst, .sql.gz) is read through its decompressor; a plain .sql directly
    if [[ "$db_file" == *.zst || "$db_file" == *.gz ]]; then
        table_name=$(es_decompress "$db_file" 2> /dev/null | "$grep_cmd" -m 1 -oE "${search_pattern}" | head -n 1)
    else
        table_name=$("$grep_cmd" -m 1 -oE "${search_pattern}" "$db_file" | head -n 1)
    fi

    if [[ -n "$table_name" ]]; then
        # Keep only the quoted/backticked table identifier token (last whitespace-delimited field)
        table_name="${table_name##* }"
        # Remove surrounding quote/backtick and known suffix
        table_name="${table_name%\`}"
        table_name="${table_name%\"}"
        table_name="${table_name#\`}"
        table_name="${table_name#\"}"
        prefix="${table_name%_options}"
        prefix="${prefix%_users}"
    fi

    if [[ -n "$prefix" ]]; then
        # Ensure it ends with an underscore if it doesn't already
        if [[ "${prefix: -1}" != "_" ]]; then
            prefix="${prefix}_"
        fi
    else
         echo "Warning: Could not find common table pattern (like 'prefix_options') in the DB file." >&2 # Output warning to stderr
    fi

    # Return the extracted prefix (might be empty if not found)
    echo "$prefix" # This is the only echo that should output the final prefix
}

# --- Validate Import Paths and Files ---
echo "Validating import directories and files..."

COMBINED_ARCHIVE_FILE=""
DB_SOURCE_PATH=""
WP_FILES_SOURCE_PATH=""
WP_FILES_ARCHIVE_PATH=""
MANIFEST_PATH=""

mapfile -d '' -t COMBINED_ARCHIVE_CANDIDATES < <(find "${IMPORT_BASE_DIR}" -maxdepth 1 -type f -name "*.zip" -print0 | sort -z)
COMBINED_ARCHIVE_COUNT=${#COMBINED_ARCHIVE_CANDIDATES[@]}

if [[ "${COMBINED_ARCHIVE_COUNT}" -ne 1 ]]; then
    echo "FAILED: Could not detect a valid combined import archive."
    echo "Please place exactly one EngineScript site export .zip directly in:"
    echo "  ${IMPORT_BASE_DIR}"
    echo ""
    echo "The archive must contain manifest.txt, database/*.sql.zst (or .sql.gz), and files/*.tar.zst (or .tar.gz)."
    exit 1
fi

COMBINED_ARCHIVE_FILE="${COMBINED_ARCHIVE_CANDIDATES[0]}"
echo "PASSED: Detected combined EngineScript site archive: ${COMBINED_ARCHIVE_FILE}"

# --- Extraction Step ---
echo "Extracting combined archive content..."
# Clean up any previous extraction attempt
rm -rf "${WP_EXTRACTED_PATH}" "${WP_FILES_EXTRACTED_PATH}"
mkdir -p "${WP_EXTRACTED_PATH}"

EXTRACT_STATUS=1 # Default to failure

echo "Extracting combined zip file: ${COMBINED_ARCHIVE_FILE}"
if site_archive_check_entries "${COMBINED_ARCHIVE_FILE}"; then
    unzip -q "${COMBINED_ARCHIVE_FILE}" -d "${WP_EXTRACTED_PATH}"
    EXTRACT_STATUS=$?
else
    EXTRACT_STATUS=1
fi

# Check Extraction Status
if [[ $EXTRACT_STATUS -ne 0 ]]; then
    die "Extraction process failed."
fi

# Validate the canonical bundle layout. The WordPress plugin should write the same
# structure as vhost-export.sh so the import path stays intentionally narrow.
MANIFEST_PATH="${WP_EXTRACTED_PATH}/manifest.txt"
if [[ ! -f "${MANIFEST_PATH}" ]]; then
    die "manifest.txt not found at the root of the combined archive."
fi

if ! grep -Fxq "format=enginescript-site-archive" "${MANIFEST_PATH}"; then
    die "manifest.txt does not identify an EngineScript site archive."
fi

# Version 1 (gzip parts: the plugin, and EngineScript before 2026-11-20) and version 2 (zstd parts)
if ! grep -Exq "version=[12]" "${MANIFEST_PATH}"; then
    die "Unsupported EngineScript site archive manifest version."
fi

if [[ ! -d "${WP_EXTRACTED_PATH}/database" ]]; then
    die "database/ directory not found in the combined archive."
fi

if [[ ! -d "${WP_EXTRACTED_PATH}/files" ]]; then
    die "files/ directory not found in the combined archive."
fi

mapfile -d '' -t DB_SOURCE_CANDIDATES < <(find "${WP_EXTRACTED_PATH}/database" -maxdepth 1 -type f \( -name "*.sql.zst" -o -name "*.sql.gz" \) -print0 | sort -z)
if [[ ${#DB_SOURCE_CANDIDATES[@]} -ne 1 ]]; then
    echo "FAILED: Could not find exactly one compressed database file inside the combined archive."
    echo "Expected canonical path: database/<dump>.sql.zst (or .sql.gz)"
    exit 1
fi
DB_SOURCE_PATH="${DB_SOURCE_CANDIDATES[0]}"
echo "PASSED: Found database file within combined archive: ${DB_SOURCE_PATH}"

mapfile -d '' -t WP_FILES_ARCHIVE_CANDIDATES < <(find "${WP_EXTRACTED_PATH}/files" -maxdepth 1 -type f \( -name "*.tar.zst" -o -name "*.tar.gz" \) -print0 | sort -z)
if [[ ${#WP_FILES_ARCHIVE_CANDIDATES[@]} -ne 1 ]]; then
    echo "FAILED: Could not find exactly one WordPress files archive inside the combined archive."
    echo "Expected canonical path: files/<wordpress-files>.tar.zst (or .tar.gz)"
    exit 1
fi

WP_FILES_ARCHIVE_PATH="${WP_FILES_ARCHIVE_CANDIDATES[0]}"
echo "Extracting WordPress files archive: ${WP_FILES_ARCHIVE_PATH}"
mkdir -p "${WP_FILES_EXTRACTED_PATH}"
# The archive's owners and modes are not kept: its files belong to root until they are given to
# www-data with the site
if ! site_archive_check_entries "${WP_FILES_ARCHIVE_PATH}" \
    || ! tar "$(es_tar_read_option "${WP_FILES_ARCHIVE_PATH}")" -xf "${WP_FILES_ARCHIVE_PATH}" \
        --no-same-owner --no-same-permissions -C "${WP_FILES_EXTRACTED_PATH}"; then
    die "Could not extract WordPress files archive."
fi

if ! WP_FILES_SOURCE_PATH="$(find_wordpress_files_source_path "${WP_FILES_EXTRACTED_PATH}")"; then
    die "wp-config.php not found within the extracted WordPress files archive."
fi
echo "PASSED: Archive extracted. WordPress source path set to: ${WP_FILES_SOURCE_PATH}"

# --- Table Prefix ---
# The manifest's table_prefix is the site's $table_prefix (EngineScript's exports and the Site
# Exporter plugin write it). Archives without it: taken from the table names in the dump.
PREFIX="$(site_archive_manifest_value "${MANIFEST_PATH}" table_prefix)"
if site_archive_valid_table_prefix "${PREFIX}"; then
    echo "PASSED: Table prefix from manifest.txt: ${PREFIX}"
else
    echo "Extracting table prefix from database file: ${DB_SOURCE_PATH}"
    PREFIX=$(extract_prefix_from_db "$DB_SOURCE_PATH")
    if [[ -z "$PREFIX" ]]; then
        echo "FAILED: Could not automatically determine table prefix from database file: ${DB_SOURCE_PATH}"
        echo "Please ensure the database dump contains standard WordPress tables like 'wp_options'/'yourprefix_options' or 'wp_users'/'yourprefix_users'."
        exit 1 # Exit if DB extraction fails
    fi
    # The name comes from the archive: WordPress accepts only letters, digits, and underscores,
    # and anything else would also reach the sed that writes wp-config.php below
    if ! site_archive_valid_table_prefix "${PREFIX}"; then
        echo "FAILED: The table names in ${DB_SOURCE_PATH} give a prefix with characters WordPress does not accept"
        echo "(only letters, digits, and underscores): $(printf '%q' "${PREFIX}")"
        exit 1
    fi
    echo "PASSED: Determined table prefix from database: ${PREFIX}"
fi
# --- End Prefix Extraction ---


# --- Site Address ---
# The manifest's home_url is the address WordPress stores in its home option (WP_HOME when
# wp-config.php defines it): the address the site's content uses. Archives without it: WP_HOME
# or WP_SITEURL in wp-config.php.
WP_CONFIG_PATH="${WP_FILES_SOURCE_PATH}/wp-config.php" # Use the determined source path
SITE_URL_RAW="$(site_archive_manifest_value "${MANIFEST_PATH}" home_url)"
SITE_URL_SOURCE="manifest.txt (home_url)"
# A value that is not an address (other output that strayed into the manifest) is not used
if ! site_address_is_url "${SITE_URL_RAW}"; then
    SITE_URL_RAW=""
fi
if [[ -z "$SITE_URL_RAW" ]]; then
    SITE_URL_RAW=$(extract_define 'WP_HOME')
    SITE_URL_SOURCE="wp-config.php (WP_HOME)"
fi
if [[ -z "$SITE_URL_RAW" ]]; then
    SITE_URL_RAW=$(extract_define 'WP_SITEURL')
    SITE_URL_SOURCE="wp-config.php (WP_SITEURL)"
fi

if [[ -z "$SITE_URL_RAW" ]]; then
    die "The archive does not say the site's address: manifest.txt has no home_url that is an address (https://...), and wp-config.php defines neither WP_HOME nor WP_SITEURL."
fi

# The WordPress address (siteurl), which shows WordPress kept in its own folder
WP_ADDRESS_RAW="$(site_archive_manifest_value "${MANIFEST_PATH}" site_url)"
if ! site_address_is_url "${WP_ADDRESS_RAW}"; then
    WP_ADDRESS_RAW=""
fi
if [[ -z "$WP_ADDRESS_RAW" ]]; then
    WP_ADDRESS_RAW=$(extract_define 'WP_SITEURL')
fi
echo "Site address from ${SITE_URL_SOURCE}: ${SITE_URL_RAW}"

# EngineScript serves each site, and WordPress, at the root of its domain. A site in a subfolder
# (example.com/blog), or with WordPress in its own folder (example.com/wp), is not imported: its
# links, and for /wp the index.php that loads WordPress, would not work at the root.
if site_address_has_path "${SITE_URL_RAW}" || { [[ -n "${WP_ADDRESS_RAW}" ]] && site_address_has_path "${WP_ADDRESS_RAW}"; }; then
    echo "FAILED: EngineScript only hosts sites at the root of their domain, such as https://example.com."
    echo "  Site address:      ${SITE_URL_RAW}"
    echo "  WordPress address: ${WP_ADDRESS_RAW:-(not in the archive)}"
    echo "Sites in a subfolder (such as /blog), and sites that keep WordPress in its own folder (such as /wp),"
    echo "cannot be imported. Nothing was changed."
    exit 1
fi

# The address the site's URLs start with; they are moved to the new address below
ORIGINAL_SITE_URL="$(site_address_without_scheme "${SITE_URL_RAW}")"
# The domain the site had, kept when [C] Change gives it a new one (for its email addresses)
ORIGINAL_DOMAIN="$(site_address_domain "${SITE_URL_RAW}")"
# The domain the site is served at (the host, without www.); it can be changed below
SITE_URL="$(site_address_domain "${SITE_URL_RAW}")"
# The host in the site's new address: the domain, or www.<domain> when the import keeps www
SITE_HOST="${SITE_URL}"
ORIGINAL_USES_WWW=0
if site_address_uses_www "${SITE_URL_RAW}"; then
    ORIGINAL_USES_WWW=1
fi

# EngineScript serves sites at the bare domain, and WordPress redirects www.<domain> to it. A site
# that used www can move there (the default) or keep www.<domain> as its address.
choose_site_host() {
    SITE_HOST="${SITE_URL}"
    if (( ORIGINAL_USES_WWW == 0 )); then
        return 0
    fi
    echo ""
    echo "The site's address used www (${SITE_URL_RAW})."
    echo "EngineScript serves sites at the bare domain, such as https://${SITE_URL}; www.${SITE_URL} then redirects to it."
    if ! prompt_yes_no "Move the site to https://${SITE_URL}? Answer n to keep https://www.${SITE_URL}." "y" 300; then
        SITE_HOST="www.${SITE_URL}"
    fi
}
choose_site_host

if ! validate_site_domain "${SITE_URL}"; then
    echo "Warning: '${SITE_URL}' is not a domain this server can serve. Choose [C] Change below to enter the domain."
fi

# Extract DB Charset (optional, for reference)
DB_CHARSET=$(extract_define 'DB_CHARSET')
if [[ -z "$DB_CHARSET" ]]; then
    echo "Warning: Could not extract DB_CHARSET from wp-config.php. Using default utf8mb4."
    DB_CHARSET="utf8mb4" # Default if not found
fi

sleep 1 # Short pause

# --- Confirmation and Correction Step ---
while true; do
  echo ""
  echo "-------------------------------------------------------"
  echo "${BOLD}Extracted Site Information:${NORMAL}"
  echo "-------------------------------------------------------"
  echo "  Domain:      ${SITE_URL}"
  echo "  New address: https://${SITE_HOST}"
  echo "  Old URLs:    ${ORIGINAL_SITE_URL}"
  echo "  DB Prefix:   ${PREFIX}"
  echo "  DB Charset:  ${DB_CHARSET}"
  echo "-------------------------------------------------------"
  echo ""
  read -r -p "Are these details correct? ([Y] Yes / [C] Change / [E] Exit): " confirm_details
  case $confirm_details in
    [Yy]* )
      if ! validate_site_domain "${SITE_URL}"; then
          echo "'${SITE_URL}' is not a domain this server can serve. Choose [C] Change to enter the domain."
          continue
      fi
      echo "Details confirmed."
      sleep 1
      break # Exit the confirmation loop and proceed
      ;;
    [Cc]* )
      echo "Please enter the correct values:"
      
      # Domain input with validation. Takes https://example.com or example.com, and keeps the
      # domain: EngineScript serves each site at the root of its own domain, and a leading www.
      # is dropped (the www question below decides it). The old URLs stay those of the archive,
      # so they move to the new domain.
      while true; do
          new_site_url=$(prompt_input "Enter correct domain" "${SITE_URL}" 300) || exit 1
          if [[ -z "$new_site_url" ]]; then
              break  # Keep existing value
          fi
          if site_address_has_path "${new_site_url}"; then
              echo "Enter the domain without a path, for example example.com."
              continue
          fi
          new_site_url="$(site_address_domain "${new_site_url}")"
          if validate_site_domain "${new_site_url}"; then
              SITE_URL="${new_site_url}"
              break
          fi
          echo "Invalid domain. Please use format: example.com or https://example.com (no path)"
      done
      choose_site_host

      # DB Prefix input with validation
      new_prefix=$(prompt_input "Enter correct DB Prefix" "${PREFIX}" 300 "^[a-zA-Z0-9_]+$" true) || exit 1
      if [[ -n "$new_prefix" ]]; then
          # Ensure prefix ends with _ if not empty
          if [[ "${new_prefix: -1}" != "_" ]]; then
              new_prefix="${new_prefix}_"
              echo "  (Appended '_' to prefix)"
          fi
          PREFIX="$new_prefix"
      fi

      # DB Charset input with validation
      new_db_charset=$(prompt_input "Enter correct DB Charset" "${DB_CHARSET}" 300 "^[a-zA-Z0-9_]+$" true) || exit 1
      if [[ -n "$new_db_charset" ]]; then
          DB_CHARSET="$new_db_charset"
      fi

      echo "Values updated. Please review again."
      sleep 1
      ;; # Loop back to show updated values
    [Ee]* )
      echo "Exiting script as requested."
      exit 0
      ;;
    * )
      echo "Invalid input. Please enter 'y', 'c', or 'e'."
      ;;
  esac
done
# --- End Confirmation and Correction Step ---

# Derive DOMAIN from the final SITE_URL (after any user corrections)
DOMAIN="${SITE_URL}"

# Verify if the extracted domain is already configured. Before anything else changes: the
# Cloudflare step below can point the domain's A record at this server.
if es_site_exists "${DOMAIN}"; then
  echo -e "\n\n${BOLD}Pre-import Check: Failed${NORMAL}\n\nDomain ${DOMAIN} is already configured in EngineScript.\n\nIf you want to replace it, please remove the existing domain first with: ${BOLD}es.menu${NORMAL} > Domain Configuration Tools > Remove Domain\n\n"
  exit 1
fi
LEFTOVERS="$(site_leftovers "${DOMAIN}")"
if [[ -n "${LEFTOVERS}" ]]; then
  echo -e "\n\n${BOLD}Pre-import Check: Failed${NORMAL}\n\n${DOMAIN} is not on the site list, but parts of a site are already on this server:\n${LEFTOVERS}\n\nRemove them first: es.menu > Domain Configuration Tools > Remove Domain, then choose to type the domain.\n" >&2
  exit 1
fi
echo "${BOLD}Pre-import Check: Passed${NORMAL}"

# Cloudflare API Settings
# Set Cloudflare settings for the domain using the Cloudflare API
configure_cloudflare_settings "${DOMAIN}"

# Canonical URL used for import/search-replace workflows: the site's URLs move from
# ORIGINAL_SITE_URL (http or https) to it.
NEW_URL="https://${SITE_HOST}" # Assume https for consistency

# Logging
LOG_FILE="/var/log/EngineScript/vhost-import.log"
exec > >(tee -a "${LOG_FILE}") 2>&1
echo "Starting domain import for ${DOMAIN} from combined ZIP ${COMBINED_ARCHIVE_FILE} at $(date)"

# Continue the installation
# Create domain log directories and files. Before the vhost: Nginx cannot open a log in a missing
# directory, so its configuration test, and the reload after the certificate is installed, would fail.
# A step that fails from here on removes what this import set up (remove_site)
arm_site_rollback "${DOMAIN}"
create_domain_logs "${DOMAIN}" || die "Could not create the log files for ${DOMAIN}."

# Create nginx vhost configuration files
create_nginx_vhost "${DOMAIN}" || die "Could not create the Nginx configuration for ${DOMAIN}."

# Create and install SSL certificates
create_ssl_certificate "${DOMAIN}" || die "Could not get a certificate for ${DOMAIN}."

# Print date for logs
echo "System Date: $(date)"

# --- Database and File Handling ---

# Table Prefix is already extracted and stored in $PREFIX

# Domain Creation Variables (Generate *new* secure credentials for this server)
generate_db_name "${DOMAIN}" || exit 1
DB="${ES_DB_NAME}"
USR="$(es_random 16)"
PSWD="$(es_random 32)"

# Domain Database Credentials (Store the *new* credentials)
write_credentials_file "/home/EngineScript/mysql-credentials" "${DOMAIN}" "${DB}" "${USR}" "${PSWD}"

echo "Generated new MySQL database credentials for ${SITE_URL}."

# Create *new* database and user (Use extracted charset if needed, though default is usually fine)
# Validate SQL inputs before interpolation to prevent SQL injection/syntax issues.
DB_CHARSET="${DB_CHARSET:-utf8mb4}"
validate_import_credentials "${DB}" "${USR}" "${PSWD}" "${DB_CHARSET}" || exit 1
DB_CHARSET="${ES_DB_CHARSET_VALIDATED}"
DB_COLLATION="${ES_DB_COLLATION}"

execute_import_sql "${DB}" "${USR}" "${PSWD}" "${DB_CHARSET}" "${DB_COLLATION}" || exit 1

# Create backup directories
create_backup_directories "${SITE_URL}" || die "Could not create the backup folders for ${SITE_URL}."

# Site Root (WP_SITE_ROOT: where wp_site runs WP-CLI, as www-data)
TARGET_WP_PATH="/var/www/sites/${SITE_URL}/html"
# shellcheck disable=SC2034  # read by wp_site (enginescript-shared-vhost.sh)
WP_SITE_ROOT="${TARGET_WP_PATH}"
create_site_folder "${SITE_URL}" || die "Could not create ${TARGET_WP_PATH}."

# --- Import WordPress Files ---
echo "Copying WordPress files from ${WP_FILES_SOURCE_PATH} to ${TARGET_WP_PATH}..." # Use the determined source path
# Without the archive's owners, devices, or special files, and with plain modes (no setuid)
rsync -rlptv --chmod=D0755,F0644 --no-devices --no-specials --exclude 'wp-config.php' "${WP_FILES_SOURCE_PATH}/" "${TARGET_WP_PATH}/" \
    || die "Could not copy the WordPress files to ${TARGET_WP_PATH}."
echo "WordPress files copied."

# Ownership and permissions, before anything else is written into the site: from here on the
# site's files are written as www-data, and WP-CLI runs on the site as www-data. chmod runs as
# www-data, as in the daily permissions job: the imported files can include links, and a root
# chmod would follow them outside the site.
set_www_data_tree "/var/www/sites/${SITE_URL}"

# Create Extra WordPress Directories
# WordPress often doesn't include these directories by default, despite them being used or checked in the Health Check plugin.
create_extra_wp_dirs "${SITE_URL}"

# --- Create wp-config.php ---
# Built where only root can reach it, then written into the site as www-data
# (new_wp_config_draft, install_wp_config)
echo "Creating new wp-config.php with EngineScript settings..."
WP_CONFIG_DRAFT="$(new_wp_config_draft)" || die "Could not create wp-config.php."
# The prefix was checked above; checked again here because it reaches sed
site_archive_valid_table_prefix "${PREFIX}" || die "The table prefix is not one WordPress accepts."
# Use *new* DB credentials and *original* prefix. The addresses (https://SEDURL) take the site's
# host, www.<domain> when the import keeps www; the log and file paths keep the domain.
sed -i \
    -e "s|https://SEDURL|https://${SITE_HOST}|g" \
    -e "s|SEDWPDB|${DB}|g" \
    -e "s|SEDWPUSER|${USR}|g" \
    -e "s|SEDWPPASS|${PSWD}|g" \
    -e "s|SEDPREFIX_|${PREFIX}|g" \
    -e "s|SEDURL|${SITE_URL}|g" \
    -e "s|define( 'DB_CHARSET', 'utf8mb4' );|define( 'DB_CHARSET', '${DB_CHARSET}' );|g" \
    "${WP_CONFIG_DRAFT}" # Use original prefix and extracted DB Charset

# Configure Redis for WordPress
configure_redis "${SITE_URL}" "${WP_CONFIG_DRAFT}" || die "Could not set the site's Redis key prefix."

# WP Salt Creation (Generate new salts)
fetch_wp_salts "${WP_CONFIG_DRAFT}"

# Configure wp-config.php settings
configure_wpconfig_settings "${SITE_URL}" "${WP_CONFIG_DRAFT}"
install_wp_config "${WP_CONFIG_DRAFT}" "${TARGET_WP_PATH}" || die "Could not create wp-config.php."

# Create robots.txt file (its Host and Sitemap lines name the site's host)
create_robots_txt "${SITE_HOST}" "${TARGET_WP_PATH}"

# --- Import Database ---
echo "Importing database from ${DB_SOURCE_PATH}..." # DB_SOURCE_PATH is already set
cd "${TARGET_WP_PATH}" || die "Failed to change to ${TARGET_WP_PATH}"

# Import the database using WP-CLI. The dump (database/*.sql.zst or .sql.gz, checked above) is
# decompressed into the import, with no uncompressed copy on disk for other users to read.
if ! (set -o pipefail; es_decompress "${DB_SOURCE_PATH}" | wp_site db import -); then
    die "Failed to import the database. Please check the database file and credentials."
fi
echo "Database imported successfully."

# Tables from older servers may be MyISAM; convert them to InnoDB
if ! convert_myisam_tables_to_innodb "${DB}"; then
    echo "Some tables stay MyISAM (see the warnings above). The site works, but those tables lack InnoDB's crash safety and row locking."
fi

# --- Post Import Tasks ---

# Search and Replace URLs
echo "Running search-replace for URL consistency in the database..."
echo "Ensuring URL is '${NEW_URL}' (the export's URLs were for ${ORIGINAL_SITE_URL})"

run_url_search_replace_if_present() {
    local original_url="$1" new_url="$2"

    # Nothing to move when the address stays the same
    if [[ "${original_url}" == "${new_url}" ]]; then
        return 0
    fi
    # Run search-replace directly; --report-changed-only will emit output only for changed rows.
    wp_site search-replace "${original_url}" "${new_url}" --all-tables --report-changed-only
    return
}

# The URLs as written in HTML and serialized data, and as escaped in JSON (page builders store
# https:\/\/example.com), from http and https
for url_scheme in http https; do
    run_url_search_replace_if_present "${url_scheme}://${ORIGINAL_SITE_URL}" "${NEW_URL}"
    run_url_search_replace_if_present "${url_scheme}:\\/\\/${ORIGINAL_SITE_URL}" "https:\\/\\/${SITE_HOST}"
done

# On a new domain, WordPress's own sender address moves with the site: wordpress@<domain> (the
# From address wp_mail makes from the site's host, without www.), which plugins such as Contact
# Form 7 save in their settings. Mail from the old domain's address can fail the new domain's SPF
# and DMARC checks. Other addresses at the old domain may be real mailboxes the owner keeps, so
# they are not changed; they are listed at the end for the owner to check.
OLD_DOMAIN_ADDRESSES=""
if [[ "${ORIGINAL_DOMAIN}" != "${SITE_URL}" ]]; then
    echo "Moving WordPress's sender address wordpress@${ORIGINAL_DOMAIN} to wordpress@${SITE_URL}..."
    run_url_search_replace_if_present "wordpress@${ORIGINAL_DOMAIN}" "wordpress@${SITE_URL}"
    OLD_DOMAIN_ADDRESSES="$(wp_site db export - 2> /dev/null \
        | grep -oiE "[a-z0-9._%+-]+@${ORIGINAL_DOMAIN//./\\.}\b" | sort -fu | head -n 20 | paste -sd ' ' -)"
fi

# The stored addresses. wp-config.php defines WP_HOME and WP_SITEURL as the new address, so this
# keeps the database in step with it, also when the old WordPress address used another host.
wp_site option update home "${NEW_URL}" --skip-plugins --skip-themes || die "Could not set the site's home address."
wp_site option update siteurl "${NEW_URL}" --skip-plugins --skip-themes || die "Could not set the site's WordPress address."

# Flush Cache and Rewrite Rules
clear_wordpress_caches

# Install and activate required WordPress plugins
install_required_wp_plugins

# Install extra WordPress plugins if enabled
if [[ "${INSTALL_EXTRA_WP_PLUGINS}" == "1" ]]; then
    install_extra_wp_plugins
else
    echo "Skipping extra WordPress plugins installation (disabled in config)..."
fi

# Install EngineScript custom plugins if enabled
install_enginescript_plugins "${SITE_URL}" || echo "Warning: The EngineScript plugins were not fully installed; es.update installs them again." >&2

# Clear WordPress caches, transients, and rewrite rules
clear_wordpress_caches

# Enable Redis Cache via WP-CLI
if wp_site plugin is-active redis-cache; then
  echo "Enabling Redis object cache..."
  wp_site redis enable
else
  echo "Warning: Redis Cache plugin not active. Skipping 'wp redis enable'."
fi

# Set permalink structure for FastCGI cache (good practice)
# Changing the permalink structure would probably catastrophically break existing sites and their SEO if they use a different structure, so this is commented out by default.
#echo "Setting permalink structure to /%category%/%postname%/..."
#wp_site option update permalink_structure '/%category%/%postname%/'
#flush_wordpress_rewrites

# Final File Permissions, for the files the EngineScript plugins and root-run steps added
echo "Setting final file permissions..."
set_www_data_tree "${TARGET_WP_PATH}"
# Secure specific files
run_as_www_data chmod 600 "${TARGET_WP_PATH}/wp-config.php"
# Ensure wp-cron is executable if it exists
if [[ -f "${TARGET_WP_PATH}/wp-cron.php" ]]; then
    run_as_www_data chmod +x "${TARGET_WP_PATH}/wp-cron.php"
fi

clear

# Perform site backup
perform_site_backup "${SITE_URL}"

# Display final credentials summary
display_credentials_summary "${SITE_URL}" "${DB}" "${PREFIX}" "${USR}" "${PSWD}"

# Load the new site: delete any cached pages a previous site on this domain left, and reload
# Nginx and PHP-FPM. Every other site keeps its caches, and Redis keeps running: Redis Object
# Cache shows an error page on every site while Redis is unreachable.
clear_site_nginx_cache "${DOMAIN}"
reload_web_services

# The site is imported: nothing below rolls it back (answering n at the check below leaves it in
# place for a closer look)
disarm_site_rollback

echo ""
echo "============================================================="
echo ""
echo "        Domain import completed for ${SITE_URL}."
echo ""
echo "        Your domain should be available now at:"
echo "        ${NEW_URL}"
echo ""
echo "        ${BOLD}ACTION REQUIRED:${NORMAL}"
echo "        Please open your web browser and thoroughly verify the site functionality."
echo "        Check pages, posts, images, forms, and plugin features."
echo ""
if [[ -n "${OLD_DOMAIN_ADDRESSES}" ]]; then
    echo "        The site still uses these addresses at its old domain ${ORIGINAL_DOMAIN}:"
    echo "          ${OLD_DOMAIN_ADDRESSES}"
    echo "        Keep them if those mailboxes still exist; otherwise change them in WordPress"
    echo "        (Settings > General, users' profiles, and the settings of forms and shops)."
    echo ""
fi
echo "        If the site is NOT working correctly:"
echo "          - Answer 'n' to the prompt below."
echo "          - The script will exit WITHOUT removing temporary import files."
echo "          - You can then investigate the issue."
echo "          - Afterwards, use the main EngineScript menu (es.menu) -> Domain Configuration Tools -> Remove Domain"
echo "            to clean up the partially imported site."
echo ""
echo "============================================================="
echo ""

# --- Site Verification Step ---
echo ""
if prompt_yes_no "Is the imported site at ${NEW_URL} working correctly?" "n" 600; then
    echo "Great! Proceeding with cleanup..."
    # Move import files to completed-backups directory
    BACKUP_DIR="/home/EngineScript/temp/site-import-completed-backups"
    mkdir -p "${BACKUP_DIR}"
    if [[ -n "${COMBINED_ARCHIVE_FILE}" ]] && [[ -f "${COMBINED_ARCHIVE_FILE}" ]]; then
        mv "${COMBINED_ARCHIVE_FILE}" "${BACKUP_DIR}/"
        echo "Moved ${COMBINED_ARCHIVE_FILE} to ${BACKUP_DIR}/"
    fi
    rm -rf "${WP_EXTRACTED_PATH}" "${WP_FILES_EXTRACTED_PATH}"
    echo "Cleanup complete. Import files moved to ${BACKUP_DIR}."
    sleep 2 # Short pause after cleanup message
else
    echo "Site verification failed by user."
    echo "Removing temporary extracted file directories: ${WP_EXTRACTED_PATH}, ${WP_FILES_EXTRACTED_PATH}"
    rm -rf "${WP_EXTRACTED_PATH}" "${WP_FILES_EXTRACTED_PATH}"
    echo "Original combined import file (${COMBINED_ARCHIVE_FILE}) in ${IMPORT_BASE_DIR} will NOT be removed."
    echo "Please investigate the issue and use 'es.menu' to remove the domain '${SITE_URL}' when ready."
    echo "Exiting script now."
    exit 1 # Exit without full cleanup
fi
# --- End Site Verification Step ---


echo "Returning to main menu..." # Message if 'y' was chosen
sleep 5

# Exit cleanly (only reached if 'y' was chosen)
exit 0
