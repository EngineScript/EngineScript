#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript CI Test: MariaDB's Package Repository
#----------------------------------------------------------------------------------
# use_mariadb_series_repository: the repository of one release becomes the one of the installed
# series, never of another series, and the old address comes back when apt cannot read the new one.
# Also when the scripts run it, and that Update MariaDB never installs an older release.

# The settings set here are read by the functions under test
# shellcheck disable=SC2034

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
export ES_APT_SOURCES_DIR="${WORK}/sources"
export TMPDIR="${WORK}/tmp"
mkdir -p "${ES_APT_SOURCES_DIR}" "${TMPDIR}"
SUPPORTED_PHP_VERSIONS=("8.5")
source "${REPO_ROOT}/scripts/functions/shared/enginescript-common.sh"

TESTS_PASSED=0
TESTS_FAILED=0

# Usage: check "<description>" "<actual>" "<expected>"
check() {
  local description="$1" actual="$2" expected="$3"
  if [[ "${actual}" == "${expected}" ]]; then
    echo "  PASSED: ${description}"
    TESTS_PASSED=$((TESTS_PASSED + 1))
  else
    echo "  FAILED: ${description} (expected '${expected}', got '${actual}')" >&2
    TESTS_FAILED=$((TESTS_FAILED + 1))
  fi
}

# The installed package version, whether apt can read the repository, and apt's calls
FAKE_INSTALLED=""
APT_STATUS=0
dpkg-query() { [[ -n "${FAKE_INSTALLED}" ]] && printf '%s' "${FAKE_INSTALLED}"; }
apt-get() { echo "$*" >> "${WORK}/apt-calls"; return "${APT_STATUS}"; }

SOURCES="${ES_APT_SOURCES_DIR}/mariadb.sources"
LIST="${ES_APT_SOURCES_DIR}/mariadb.list"
# Usage: write_sources <version in the address>: as MariaDB's setup script writes it
write_sources() {
  rm -f "${SOURCES}" "${LIST}" "${WORK}/apt-calls"
  cat > "${SOURCES}" << EOF
X-Repolib-Name: MariaDB Server
Types: deb
URIs: https://dlm.mariadb.com/repo/mariadb-server/$1/repo/ubuntu
Suites: noble
Components: main
Signed-By: /etc/apt/keyrings/mariadb-keyring-2019.gpg
EOF
}
# Usage: run_change. Sets RESULT: the status, the version in the address, and the number of apt calls
run_change() {
  local status=0
  use_mariadb_series_repository > /dev/null 2> "${WORK}/errors" || status=$?
  RESULT="${status}:$(sed -n 's|.*/mariadb-server/\([^/]*\)/.*|\1|p' "${SOURCES}" 2> /dev/null):$(wc -l 2> /dev/null < "${WORK}/apt-calls" | tr -d ' ' || true)"
  RESULT="${RESULT%:}"
}

echo "The installed series"
FAKE_INSTALLED="1:11.8.9+maria~ubu2404"
write_sources 11.8.9
cp "${SOURCES}" "${WORK}/before"
run_change
check "11.8.9 becomes 11.8, and apt reads it once" "${RESULT}" "0:11.8:1"
check "nothing else in the file changes" "$(diff "${WORK}/before" "${SOURCES}" | grep -c '^>')" "1"
check "only MariaDB's repository is read, and the other package lists stay" \
  "$(grep -cF -- "--error-on=any -o Dir::Etc::sourcelist=${SOURCES} -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0" "${WORK}/apt-calls")" "1"
check "no other file is left where apt reads them" "$(ls "${ES_APT_SOURCES_DIR}")" "mariadb.sources"
check "no temporary file is left" "$(find "${TMPDIR}" -type f | wc -l | tr -d ' ')" "0"
rm -f "${WORK}/apt-calls"
run_change
check "running it again changes nothing, and does not use apt" "${RESULT}" "0:11.8"
FAKE_INSTALLED="1:12.3.4+maria~ubu2604"
write_sources 12.3.4
run_change
check "12.3.4 becomes 12.3" "${RESULT}" "0:12.3:1"
FAKE_INSTALLED="1:12.3.10+maria~ubu2604"
write_sources 12.3.10
run_change
check "a two-digit release too" "${RESULT}" "0:12.3:1"
write_sources 12.3.4
run_change
check "also when apt already installed a newer release of the series" "${RESULT}" "0:12.3:1"

echo "Other series"
FAKE_INSTALLED="1:11.8.9+maria~ubu2404"
write_sources 12.3.4
run_change
check "11.8 with a 12.3 release's repository: an error, and nothing changes" "${RESULT}" "1:12.3.4"
check "the error names the installed series" "$(grep -c 'another MariaDB series than the installed 11.8' "${WORK}/errors")" "1"
FAKE_INSTALLED="1:11.8.9+maria~ubu2404"
write_sources 11.80.1
run_change
check "11.80 is not 11.8" "${RESULT}" "1:11.80.1"

echo "When apt cannot read the new repository"
APT_STATUS=100
write_sources 11.8.9
cp "${SOURCES}" "${WORK}/before"
run_change
check "the old address comes back, with an error" "${RESULT}:$(cmp "${WORK}/before" "${SOURCES}" && echo same)" "1:11.8.9:1:same"
check "no temporary file is left then either" "$(find "${TMPDIR}" -type f | wc -l | tr -d ' ')" "0"
APT_STATUS=0

echo "Other servers"
rm -f "${SOURCES}" "${WORK}/apt-calls"
echo "deb [arch=amd64] https://dlm.mariadb.com/repo/mariadb-server/11.8.9/repo/ubuntu noble main" > "${LIST}"
echo "deb [arch=amd64] https://dlm.mariadb.com/repo/mariadb-tools/1.2.3/repo noble main" >> "${LIST}"
use_mariadb_series_repository > /dev/null
check "an older server's mariadb.list changes too, and its other lines do not" \
  "$(grep -c 'mariadb-server/11.8/' "${LIST}"):$(grep -c 'mariadb-tools/1.2.3/' "${LIST}")" "1:1"
rm -f "${LIST}" "${WORK}/apt-calls"
run_change
check "a server without the repository is fine" "${RESULT}" "0:"
FAKE_INSTALLED=""
write_sources 12.3.4
run_change
check "without MariaDB installed nothing changes" "${RESULT}" "0:12.3.4"

echo "Where it runs"
line_of() { grep -nF -m 1 -- "$2" "${REPO_ROOT}/$1" | cut -d: -f1; }
INSTALL="scripts/install/enginescript-install.sh"
check "es.install runs it after its last install step, once the install is complete" \
  "$([[ "$(line_of "${INSTALL}" 'run_install_step "TOOLS"')" -lt "$(line_of "${INSTALL}" 'use_mariadb_series_repository')" \
    && "$(grep -B2 -F 'use_mariadb_series_repository' "${REPO_ROOT}/${INSTALL}" | grep -c 'check_installation_completion "true"')" == "1" ]] && echo yes || echo no)" "yes"
# shellcheck disable=SC2016  # the script's text
check "new servers still install exactly MARIADB_VER" \
  "$(grep -cF -- '--mariadb-server-version="${MARIADB_VER}"' "${REPO_ROOT}/scripts/install/mariadb/mariadb-install.sh")" "1"
check "every EngineScript update runs it" "$(grep -c '^use_mariadb_series_repository' "${REPO_ROOT}/scripts/update/enginescript-update.sh")" "1"
check "Update MariaDB runs it however it ends" \
  "$(grep -c '^trap finish_repository EXIT$' "${REPO_ROOT}/scripts/update/mariadb-update.sh")" "1"

echo ""
echo "Passed: ${TESTS_PASSED}, failed: ${TESTS_FAILED}"
[[ "${TESTS_FAILED}" -eq 0 ]]
