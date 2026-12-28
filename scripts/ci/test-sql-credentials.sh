#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript - A High-Performance WordPress Server Built on Ubuntu and Cloudflare
#----------------------------------------------------------------------------------
# Website:      https://EngineScript.com
# GitHub:       https://github.com/Enginescript/EngineScript
# License:      GPL v3.0
#----------------------------------------------------------------------------------
# CI Test: SQL Credential Creation
# Tests the database credential generation, validation, and SQL execution
# functions used by vhost-install.sh and vhost-import.sh. It also checks the
# import and site archive builder source for the canonical single-archive format
# contract.
#
# This script sources the shared enginescript-db-credentials.sh library and
# calls the exact same functions that production uses, so any change to
# the credential logic is automatically tested. Archive contract checks are
# intentionally source-level because vhost-import.sh is an interactive
# production script that requires a real WordPress site; test-site-archive.sh
# builds real archives.
#----------------------------------------------------------------------------------

set -euo pipefail

# CI safety net: if running inside GitHub Actions, re-exec under a timeout so a
# future stall cannot reach the runner's default 6-hour limit.
if [[ "${CI:-}" == "true" && "${_CI_TIMEOUT_GUARD:-}" != "1" ]]; then
  export _CI_TIMEOUT_GUARD=1
  exec timeout 600 "$0" "$@"
fi

# Resolve the repo root relative to this script's location (scripts/ci/)
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

# The shared functions (es_random) and the database credential functions from the repo checkout
# shellcheck source=scripts/functions/shared/enginescript-common.sh
source "${REPO_ROOT}/scripts/functions/shared/enginescript-common.sh" || {
  echo "Error: Failed to source enginescript-common.sh" >&2
  exit 1
}
source "${REPO_ROOT}/scripts/functions/shared/enginescript-db-credentials.sh" || {
  echo "Error: Failed to source enginescript-db-credentials.sh" >&2
  exit 1
}

TESTS_PASSED=0
TESTS_FAILED=0

pass() {
  echo "  PASSED: $1"
  TESTS_PASSED=$((TESTS_PASSED + 1))
}

fail() {
  echo "  FAILED: $1" >&2
  TESTS_FAILED=$((TESTS_FAILED + 1))
}

assert_file_contains() {
  local file_path="$1"
  local pattern="$2"
  local description="$3"

  if grep -Eq -- "${pattern}" "${file_path}"; then
    pass "${description}"
  else
    fail "${description}"
  fi
}

# A site user's privileges: everything on its own database, SELECT on mysql.table_stats (the
# MariaDB Health Checks plugin's histograms), and nothing else. Checked in MariaDB's privilege
# tables and by logging in as the user.
# Usage: check_site_user_privileges <user> <password> <database>
check_site_user_privileges() {
  local usr="$1" pswd="$2" db="$3" grantee got
  grantee="'${usr}'@'localhost'"
  got="$(sudo mariadb -N -B -e "SELECT CONCAT(TABLE_SCHEMA, '.', TABLE_NAME, ':', PRIVILEGE_TYPE) FROM information_schema.TABLE_PRIVILEGES WHERE GRANTEE = \"${grantee}\";")"
  if [[ "${got}" == "mysql.table_stats:SELECT" ]]; then
    pass "Site user can read mysql.table_stats, and no other table outside its database"
  else
    fail "Site user's table privileges are '${got}', expected only mysql.table_stats:SELECT"
  fi
  got="$(sudo mariadb -N -B -e "SELECT DISTINCT TABLE_SCHEMA FROM information_schema.SCHEMA_PRIVILEGES WHERE GRANTEE = \"${grantee}\";")"
  if [[ "${got}" == "${db}" ]]; then
    pass "Site user has database privileges on its own database only"
  else
    fail "Site user has database privileges on '${got//$'\n'/, }', expected '${db}'"
  fi
  got="$(sudo mariadb -N -B -e "SELECT PRIVILEGE_TYPE FROM information_schema.USER_PRIVILEGES WHERE GRANTEE = \"${grantee}\";")"
  if [[ "${got}" == "USAGE" ]]; then
    pass "Site user has no server-wide privileges"
  else
    fail "Site user's server-wide privileges are '${got//$'\n'/, }'"
  fi
  if MYSQL_PWD="${pswd}" mariadb -u "${usr}" -N -e "SELECT COUNT(*) FROM mysql.table_stats;" > /dev/null 2>&1; then
    pass "Site user can read mysql.table_stats"
  else
    fail "Site user cannot read mysql.table_stats"
  fi
  if MYSQL_PWD="${pswd}" mariadb -u "${usr}" -N -e "SELECT COUNT(*) FROM mysql.column_stats;" > /dev/null 2>&1 \
    || MYSQL_PWD="${pswd}" mariadb -u "${usr}" -N -e "SELECT COUNT(*) FROM mysql.global_priv;" > /dev/null 2>&1; then
    fail "Site user can read mysql.column_stats or mysql.global_priv"
  else
    pass "Site user cannot read mysql.column_stats (column values) or mysql.global_priv (password hashes)"
  fi
}


#----------------------------------------------------------------------------------
# Test 1: vhost-install credential creation methods
#----------------------------------------------------------------------------------
echo ""
echo "======================================================="
echo "  Test 1: vhost-install.sh credential methods"
echo "======================================================="
echo ""

# --- Step 1: Random strings, made when asked (es_random) ---
echo "Step 1: es_random"

for length in 2 4 8 16 24 32; do
  ok=1
  # Many draws: base64 output also has + / =, and every string must still reach its length
  for _ in $(seq 1 200); do
    value="$(es_random "${length}")"
    if [[ ${#value} -ne ${length} || ! "${value}" =~ ^[a-zA-Z0-9]+$ ]]; then
      ok=0
      break
    fi
  done
  if [[ "${ok}" -eq 1 ]]; then
    pass "es_random ${length} gives ${length} letters and digits, every time (200 draws)"
  else
    fail "es_random ${length} gave '${value}'"
  fi
done
first_draw="$(es_random 32)"
second_draw="$(es_random 32)"
if [[ "${first_draw}" != "${second_draw}" ]]; then
  pass "es_random gives a new string on each call"
else
  fail "es_random gave the same string twice"
fi
if ! es_random 0 > /dev/null 2>&1 && ! es_random x > /dev/null 2>&1; then
  pass "es_random refuses a length that is not a positive number"
else
  fail "es_random accepted a bad length"
fi

# --- Step 2: Generate install DB name ---
echo ""
echo "Step 2: generate_db_name"

# Every domain Create Domain and Import Domain accept must give a valid database name:
# hyphens, a leading digit, multi-part suffixes, subdomains, and names past the 64-char limit
LONG_LABEL="$(printf 'a%.0s' {1..63})"
while IFS='|' read -r test_domain expected_base; do
  if generate_db_name "${test_domain}" && [[ ${#ES_DB_NAME} -le 64 ]] \
      && [[ "${ES_DB_NAME}" =~ ^${expected_base}_[0-9a-f]{8}_[a-zA-Z0-9]{4}$ ]]; then
    pass "generate_db_name ${test_domain}: '${ES_DB_NAME}'"
  else
    fail "generate_db_name ${test_domain}: got '${ES_DB_NAME:-}' (expected ${expected_base}_<hash>_<4 random>, at most 64 characters)"
  fi
done << EOF
wordpresstesting.com|wordpresstesting
my-site.com|my_site
1password.com|db_1password
example.co.uk|example
my-shop.com.au|my_shop
example.co.jp|example
blog.example.com|blog_example
blog.example.co.uk|blog_example
x.io|x
${LONG_LABEL}.${LONG_LABEL}.com|a{50}
EOF

INSTALL_DOMAIN="wordpresstesting.com"
generate_db_name "${INSTALL_DOMAIN}" || { fail "generate_db_name returned non-zero"; }

if [[ -n "${ES_DB_NAME:-}" ]]; then
  pass "ES_DB_NAME is set: '${ES_DB_NAME}'"
else
  fail "ES_DB_NAME is empty after generate_db_name"
fi

if [[ ${#ES_DB_NAME} -le 64 ]]; then
  pass "ES_DB_NAME length (${#ES_DB_NAME}) <= 64 char limit"
else
  fail "ES_DB_NAME length (${#ES_DB_NAME}) exceeds 64 char limit"
fi

# --- Step 3: Validate install credentials ---
echo ""
echo "Step 3: validate_install_credentials"
database_name="${ES_DB_NAME}"
database_user="$(es_random 16)"
database_password="$(es_random 32)"

if validate_install_credentials "${database_user}" "${database_password}" "${INSTALL_DOMAIN}"; then
  pass "validate_install_credentials accepted generated credentials"
else
  fail "validate_install_credentials rejected generated credentials"
fi

# --- Step 4: Write credentials file ---
echo ""
echo "Step 4: write_credentials_file"
INSTALL_CREDS_DIR="$(mktemp -d)"
write_credentials_file "${INSTALL_CREDS_DIR}" "${INSTALL_DOMAIN}" "${database_name}" "${database_user}" "${database_password}"

if [[ -f "${INSTALL_CREDS_DIR}/${INSTALL_DOMAIN}.txt" ]]; then
  pass "Credentials file created at ${INSTALL_CREDS_DIR}/${INSTALL_DOMAIN}.txt"
else
  fail "Credentials file not found"
fi

if [[ -n "${DB:-}" && -n "${USR:-}" && -n "${PSWD:-}" ]]; then
  pass "DB, USR, PSWD variables set after sourcing credentials file"
else
  fail "DB, USR, or PSWD not set after sourcing credentials file"
fi

if [[ "${DB}" == "${database_name}" && "${USR}" == "${database_user}" && "${PSWD}" == "${database_password}" ]]; then
  pass "Sourced values match written values"
else
  fail "Sourced values do not match written values"
fi

# --- Step 5: Execute SQL ---
echo ""
echo "Step 5: execute_install_sql"
if execute_install_sql "${DB}" "${USR}" "${PSWD}" "${INSTALL_DOMAIN}"; then
  pass "execute_install_sql completed successfully"
else
  fail "execute_install_sql returned non-zero"
fi

# --- Step 6: Verify in MariaDB ---
echo ""
echo "Step 6: Verify database and user in MariaDB"
if grep -q "${DB}" < <(sudo mariadb -e "SHOW DATABASES LIKE '${DB}';"); then
  pass "Database '${DB}' exists in MariaDB"
else
  fail "Database '${DB}' not found in MariaDB"
fi

if grep -q "${USR}" < <(sudo mariadb -e "SELECT User FROM mysql.user WHERE User='${USR}';"); then
  pass "User '${USR}' exists in MariaDB"
else
  fail "User '${USR}' not found in MariaDB"
fi

check_site_user_privileges "${USR}" "${PSWD}" "${DB}"

# Clean up temp dir
rm -rf "${INSTALL_CREDS_DIR}"

echo ""
echo "  vhost-install test complete."


#----------------------------------------------------------------------------------
# Test 2: vhost-import credential creation methods
#----------------------------------------------------------------------------------
echo ""
echo "======================================================="
echo "  Test 2: vhost-import.sh credential methods"
echo "======================================================="
echo ""

# --- Step 2: Domain name construction (import method) ---
echo ""
echo "Step 2: generate_db_name"
IMPORT_DOMAIN="importtest.com"
DB_CHARSET="utf8mb4"

generate_db_name "${IMPORT_DOMAIN}" || { fail "generate_db_name returned non-zero"; }
DB="${ES_DB_NAME}"
USR="$(es_random 16)"
PSWD="$(es_random 32)"
GENERATED_IMPORT_DB="${DB}"
GENERATED_IMPORT_USR="${USR}"
GENERATED_IMPORT_PSWD="${PSWD}"

if [[ -n "${DB}" && "${DB}" =~ ^importtest_[0-9a-f]{8}_[a-zA-Z0-9]{4}$ ]]; then
  pass "Import DB constructed and assigned like vhost-import.sh: '${DB}'"
else
  fail "Import DB construction unexpected: '${DB}'"
fi

if [[ -n "${USR}" && -n "${PSWD}" ]]; then
  pass "Import USR and PSWD assigned like vhost-import.sh"
else
  fail "Import USR or PSWD was not assigned"
fi

# --- Step 3: Write credentials file ---
echo ""
echo "Step 3: write_credentials_file"
IMPORT_CREDS_DIR="$(mktemp -d)"
write_credentials_file "${IMPORT_CREDS_DIR}" "${IMPORT_DOMAIN}" "${DB}" "${USR}" "${PSWD}"

if [[ -f "${IMPORT_CREDS_DIR}/${IMPORT_DOMAIN}.txt" ]]; then
  pass "Credentials file created"
else
  fail "Credentials file not found"
fi

if [[ "${DB}" == "${GENERATED_IMPORT_DB}" && "${USR}" == "${GENERATED_IMPORT_USR}" && "${PSWD}" == "${GENERATED_IMPORT_PSWD}" ]]; then
  pass "Sourced values preserve generated import credentials"
else
  fail "Sourced values do not preserve generated import credentials"
fi

# --- Step 4: Validate import credentials ---
echo ""
echo "Step 4: validate_import_credentials"
if validate_import_credentials "${DB}" "${USR}" "${PSWD}" "${DB_CHARSET}"; then
  pass "validate_import_credentials accepted generated credentials"
else
  fail "validate_import_credentials rejected generated credentials"
fi

if [[ "${ES_DB_CHARSET_VALIDATED}" == "utf8mb4" ]]; then
  pass "ES_DB_CHARSET_VALIDATED = '${ES_DB_CHARSET_VALIDATED}'"
else
  fail "ES_DB_CHARSET_VALIDATED unexpected: '${ES_DB_CHARSET_VALIDATED}'"
fi

if [[ "${ES_DB_COLLATION}" == "utf8mb4_unicode_ci" ]]; then
  pass "ES_DB_COLLATION = '${ES_DB_COLLATION}'"
else
  fail "ES_DB_COLLATION unexpected: '${ES_DB_COLLATION}'"
fi

# --- Step 5: Execute SQL ---
echo ""
echo "Step 5: execute_import_sql"
if execute_import_sql "${DB}" "${USR}" "${PSWD}" "${ES_DB_CHARSET_VALIDATED}" "${ES_DB_COLLATION}"; then
  pass "execute_import_sql completed successfully"
else
  fail "execute_import_sql returned non-zero"
fi

# --- Step 6: Verify in MariaDB ---
echo ""
echo "Step 6: Verify database and user in MariaDB"
if grep -q "${DB}" < <(sudo mariadb -e "SHOW DATABASES LIKE '${DB}';"); then
  pass "Database '${DB}' exists in MariaDB"
else
  fail "Database '${DB}' not found in MariaDB"
fi

if grep -q "${USR}" < <(sudo mariadb -e "SELECT User FROM mysql.user WHERE User='${USR}';"); then
  pass "User '${USR}' exists in MariaDB"
else
  fail "User '${USR}' not found in MariaDB"
fi

check_site_user_privileges "${USR}" "${PSWD}" "${DB}"

# Clean up temp dir
rm -rf "${IMPORT_CREDS_DIR}"

echo ""
echo "  vhost-import test complete."


#----------------------------------------------------------------------------------
# Test 3: vhost import/export single-archive contract
#----------------------------------------------------------------------------------
echo ""
echo "======================================================="
echo "  Test 3: vhost import/export archive contract"
echo "======================================================="
echo ""

IMPORT_SCRIPT="${REPO_ROOT}/scripts/functions/vhost/vhost-import.sh"
EXPORT_SCRIPT="${REPO_ROOT}/scripts/functions/vhost/vhost-export.sh"
ARCHIVE_LIB="${REPO_ROOT}/scripts/functions/shared/enginescript-site-archive.sh"
ARCHIVE_ZIP_TOOL="${REPO_ROOT}/scripts/functions/shared/site-archive-zip.py"

assert_file_contains "${EXPORT_SCRIPT}" 'build_site_archive "\$\{SELECTED_SITE\}"' "vhost-export builds its archive with the shared site archive builder"
assert_file_contains "${ARCHIVE_LIB}" 'manifest\.txt' "the site archive builder documents manifest.txt in the bundle"
assert_file_contains "${ARCHIVE_LIB}" 'database/<site>_db_<timestamp>\.sql\.zst' "the site archive builder documents database/<site>_db_<timestamp>.sql.zst"
assert_file_contains "${ARCHIVE_LIB}" 'files/<site>_files_<timestamp>\.tar\.zst' "the site archive builder documents files/<site>_files_<timestamp>.tar.zst"
assert_file_contains "${ARCHIVE_LIB}" 'db_name="\$\{site\}_db_\$\{stamp\}\.sql\.zst"' "the site archive builder names the dump .sql.zst"
assert_file_contains "${ARCHIVE_LIB}" 'files_name="\$\{site\}_files_\$\{stamp\}\.tar\.zst"' "the site archive builder names the files archive .tar.zst"
assert_file_contains "${ARCHIVE_LIB}" '--add-drop-table \| es_compress;' "the site archive builder compresses the dump with zstd (es_compress)"
assert_file_contains "${ARCHIVE_LIB}" 'tar -C "\$\{site_root\}" "\$\{ES_TAR_ZSTD\}" -cf -' "the site archive builder writes the files archive with zstd (ES_TAR_ZSTD)"
assert_file_contains "${ARCHIVE_LIB}" 'python3 -I "\$\{SITE_ARCHIVE_ZIP_TOOL\}"' "the site archive builder writes the outer ZIP with site-archive-zip.py"
assert_file_contains "${ARCHIVE_ZIP_TOOL}" 'compress_type = zipfile\.ZIP_STORED' "site-archive-zip.py stores the already-compressed payloads in the outer ZIP"
assert_file_contains "${ARCHIVE_LIB}" 'format=enginescript-site-archive' "the site archive builder writes the EngineScript archive format marker"
assert_file_contains "${ARCHIVE_LIB}" 'echo "version=2"' "the site archive builder writes archive version 2"
assert_file_contains "${ARCHIVE_LIB}" 'database_path=database/\$\{db_name\}' "the site archive builder writes the canonical database manifest path"
assert_file_contains "${ARCHIVE_LIB}" 'files_archive_path=files/\$\{files_name\}' "the site archive builder writes the canonical files manifest path"

assert_file_contains "${IMPORT_SCRIPT}" 'MANIFEST_PATH="\$\{WP_EXTRACTED_PATH\}/manifest\.txt"' "vhost-import requires manifest.txt at the archive root"
assert_file_contains "${IMPORT_SCRIPT}" 'format=enginescript-site-archive' "vhost-import validates the EngineScript archive format marker"
assert_file_contains "${IMPORT_SCRIPT}" 'grep -Exq "version=\[12\]"' "vhost-import accepts archive versions 1 (gzip) and 2 (zstd)"
assert_file_contains "${IMPORT_SCRIPT}" 'find "\$\{WP_EXTRACTED_PATH\}/database" -maxdepth 1 -type f .*-name "\*\.sql\.zst" -o -name "\*\.sql\.gz"' "vhost-import requires exactly one database/*.sql.zst or *.sql.gz file"
assert_file_contains "${IMPORT_SCRIPT}" 'find "\$\{WP_EXTRACTED_PATH\}/files" -maxdepth 1 -type f .*-name "\*\.tar\.zst" -o -name "\*\.tar\.gz"' "vhost-import requires exactly one files/*.tar.zst or *.tar.gz archive"
assert_file_contains "${IMPORT_SCRIPT}" 'es_decompress "\$\{DB_SOURCE_PATH\}" \| wp_site db import -' "vhost-import decompresses the dump by its name (zstd or gzip) into the import"
assert_file_contains "${IMPORT_SCRIPT}" 'tar "\$\(es_tar_read_option "\$\{WP_FILES_ARCHIVE_PATH\}"\)" -xf' "vhost-import extracts the files archive by its name (zstd or gzip)"

if grep -Eq 'two_file|SINGLE_ZIP_FILE|WP_ARCHIVE_DIR|DB_IMPORT_DIR|root-directory|database-file' "${IMPORT_SCRIPT}"; then
  fail "vhost-import still contains legacy separate-file import markers"
else
  pass "vhost-import no longer contains legacy separate-file import markers"
fi

echo ""
echo "  vhost import/export archive contract test complete."


#----------------------------------------------------------------------------------
# Test 4: MariaDB install root authentication contract
#----------------------------------------------------------------------------------
echo ""
echo "======================================================="
echo "  Test 4: MariaDB install root authentication"
echo "======================================================="
echo ""

MARIADB_INSTALL_SCRIPT="${REPO_ROOT}/scripts/install/mariadb/mariadb-install.sh"

assert_file_contains \
  "${MARIADB_INSTALL_SCRIPT}" \
  "ALTER USER 'root'@'localhost' IDENTIFIED VIA unix_socket OR mysql_native_password USING PASSWORD" \
  "MariaDB install keeps socket auth and enables mysql_native_password"
assert_file_contains \
  "${MARIADB_INSTALL_SCRIPT}" \
  'mariadb --protocol=socket' \
  "MariaDB install uses the local socket for root bootstrap SQL"

if grep -Eq 'ed25519|UPDATE mysql\.global_priv SET priv=.*root' "${MARIADB_INSTALL_SCRIPT}"; then
  fail "MariaDB install still contains unsupported ed25519 root auth or direct root global_priv rewrites"
else
  pass "MariaDB install avoids unsupported ed25519 root auth and direct root global_priv rewrites"
fi

echo ""
echo "  MariaDB install root authentication test complete."


#----------------------------------------------------------------------------------
# Test 5: Site database users get no privileges on the mysql system database
#----------------------------------------------------------------------------------
echo ""
echo "======================================================="
echo "  Test 5: Site database user privileges"
echo "======================================================="
echo ""

DB_CREDENTIALS_LIBRARY="${REPO_ROOT}/scripts/functions/shared/enginescript-db-credentials.sh"

# Privileges on mysql.* would let one site change any account's privileges and reach every
# other site's database. The one exception is SELECT on mysql.table_stats (table names and row
# counts, no data), for the MariaDB Health Checks plugin. The backticks are MySQL's identifier
# quotes, matched literally.
# shellcheck disable=SC2016
if grep -Eiqv 'GRANT SELECT ON mysql\.table_stats TO' \
  < <(grep -Ei 'GRANT[^;]*ON[[:space:]]+`?mysql`?\.' "${DB_CREDENTIALS_LIBRARY}"); then
  fail "Site database users are granted privileges on the mysql system database beyond SELECT on mysql.table_stats"
else
  pass "Site database users get privileges on their own database, and SELECT on mysql.table_stats only"
fi

echo ""
echo "  Site database user privileges test complete."


#----------------------------------------------------------------------------------
# Test 6: Imported sites' MyISAM tables are converted to InnoDB
#----------------------------------------------------------------------------------
echo ""
echo "======================================================="
echo "  Test 6: MyISAM to InnoDB conversion"
echo "======================================================="
echo ""

sudo mariadb -e "DROP DATABASE IF EXISTS es_myisam_test; DROP DATABASE IF EXISTS es_other_test;
  CREATE DATABASE es_myisam_test; CREATE DATABASE es_other_test;
  CREATE TABLE es_myisam_test.wp_posts (ID INT PRIMARY KEY, post_content TEXT, FULLTEXT KEY body (post_content)) ENGINE=MyISAM;
  INSERT INTO es_myisam_test.wp_posts VALUES (1, 'hello world'), (2, 'second post');
  CREATE TABLE es_myisam_test.\`odd\`\`name\` (id INT PRIMARY KEY) ENGINE=MyISAM;
  CREATE TABLE es_myisam_test.wp_options (option_id INT PRIMARY KEY) ENGINE=InnoDB;
  CREATE TABLE es_other_test.legacy (id INT PRIMARY KEY) ENGINE=MyISAM;"

if convert_myisam_tables_to_innodb "es_myisam_test"; then
  pass "convert_myisam_tables_to_innodb reported success"
else
  fail "convert_myisam_tables_to_innodb reported a failure"
fi

engines="$(sudo mariadb -N -e "SELECT CONCAT(TABLE_NAME, '=', ENGINE) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 'es_myisam_test' ORDER BY TABLE_NAME;" | tr '\n' ' ')"
if [[ "${engines}" == 'odd`name=InnoDB wp_options=InnoDB wp_posts=InnoDB ' ]]; then
  pass "Every table in the imported database is InnoDB (including a name with a backtick)"
else
  fail "Engines after conversion: ${engines}"
fi

rows="$(sudo mariadb -N -e "SELECT COUNT(*) FROM es_myisam_test.wp_posts WHERE MATCH(post_content) AGAINST ('hello');")"
if [[ "${rows}" == "1" ]]; then
  pass "Rows and the FULLTEXT index survive the conversion"
else
  fail "FULLTEXT search after conversion returned '${rows}'"
fi

other="$(sudo mariadb -N -e "SELECT ENGINE FROM information_schema.TABLES WHERE TABLE_SCHEMA = 'es_other_test' AND TABLE_NAME = 'legacy';")"
if [[ "${other}" == "MyISAM" ]]; then
  pass "Tables in other databases are left alone"
else
  fail "A table in another database was changed to ${other}"
fi

if convert_myisam_tables_to_innodb "es_myisam_test" > /dev/null; then
  pass "A database without MyISAM tables is left as it is"
else
  fail "A database without MyISAM tables reported a failure"
fi

sudo mariadb -e "DROP DATABASE es_myisam_test; DROP DATABASE es_other_test;"

echo ""
echo "  MyISAM to InnoDB conversion test complete."


#----------------------------------------------------------------------------------
# Summary
#----------------------------------------------------------------------------------
echo ""
echo "======================================================="
echo "  RESULTS: ${TESTS_PASSED} passed, ${TESTS_FAILED} failed"
echo "======================================================="
echo ""

if [[ ${TESTS_FAILED} -gt 0 ]]; then
  exit 1
fi
