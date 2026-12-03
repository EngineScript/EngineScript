#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript CI Test: WP-CLI Release
#----------------------------------------------------------------------------------
# install_wp_cli_release installs exactly WP_CLI_VER from its GitHub release, and only a phar
# whose signature is good for the WP-CLI release key and that reports that version replaces the
# installed WP-CLI. A failed download or check leaves it as it was. The key EngineScript keeps is
# WP-CLI's, and the install and the daily update use the release, not the nightly build.
# Needs gpg, gpgv, and php. The downloads are stand-ins, signed with a throwaway key.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
GNUPG_TEST="${WORK}/gnupg"
cleanup() {
  gpgconf --homedir "${GNUPG_TEST}" --kill gpg-agent > /dev/null 2>&1 || true
  rm -rf "${WORK}"
}
trap cleanup EXIT
source "${REPO_ROOT}/scripts/functions/shared/enginescript-common.sh"

TESTS_PASSED=0
TESTS_FAILED=0

# Usage: check "<description>" "<actual>" "<expected>"
check() {
  if [[ "$2" == "$3" ]]; then
    echo "  PASSED: $1"
    TESTS_PASSED=$((TESTS_PASSED + 1))
  else
    echo "  FAILED: $1 (expected '$3', got '$2')" >&2
    TESTS_FAILED=$((TESTS_FAILED + 1))
  fi
}
# A folder only its owner can read, as GnuPG wants (Git Bash cannot always set the mode)
private_dir() { mkdir -p "$1"; chmod 700 "$1" 2> /dev/null || true; }

echo "The key and the scripts"
KEY_FILE="${REPO_ROOT}/scripts/install/wp-cli/wp-cli-release-key.asc"
private_dir "${WORK}/show"
check "the key EngineScript keeps is WP-CLI's release key (63AF 7AA1 ... 26F0 BC06), and only that key" \
  "$(gpg --batch --quiet --homedir "${WORK}/show" --show-keys --with-colons "${KEY_FILE}" 2> /dev/null | awk -F: '$1 == "pub" { n++ } $1 == "fpr" && !f { f = $10 } END { print n ":" f }')" \
  "1:63AF7AA15067C05616FDDD88A3A2E8F226F0BC06"
VARIABLE_VER="$(sed -n 's/^WP_CLI_VER="\(.*\)"$/\1/p' "${REPO_ROOT}/enginescript-variables.txt")"
check "WP_CLI_VER is a release version, the same in the CI copy of the variables" \
  "$([[ "${VARIABLE_VER}" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ ]] && echo release):$(sed -n 's/^WP_CLI_VER="\(.*\)"$/\1/p' "${REPO_ROOT}/.github/ci-config/enginescript-variables-ci.txt")" \
  "release:${VARIABLE_VER}"
check "neither the install nor the update uses the nightly build" \
  "$(grep -cE 'nightly\.phar|cli update --nightly' "${REPO_ROOT}/scripts/install/wp-cli/wp-cli-install.sh" "${REPO_ROOT}/scripts/update/wp-cli-update.sh" | awk -F: '{ s += $2 } END { print s }')" "0"
check "both install the release with install_wp_cli_release" \
  "$(grep -lE '^[^#]*install_wp_cli_release' "${REPO_ROOT}/scripts/install/wp-cli/wp-cli-install.sh" "${REPO_ROOT}/scripts/update/wp-cli-update.sh" | wc -l | tr -d ' ')" "2"

# A throwaway signing key, and a stand-in phar that reports WP-CLI 9.9.9 when php runs it
private_dir "${GNUPG_TEST}"
gpg --batch --quiet --homedir "${GNUPG_TEST}" --passphrase '' --quick-gen-key 'EngineScript test <test@example.com>' ed25519 sign never 2> /dev/null
gpg --batch --quiet --homedir "${GNUPG_TEST}" --armor --export > "${WORK}/test-key.asc"
private_dir "${WORK}/other-gnupg"
gpg --batch --quiet --homedir "${WORK}/other-gnupg" --passphrase '' --quick-gen-key 'Someone else <other@example.com>' ed25519 sign never 2> /dev/null
mkdir -p "${WORK}/release"
# shellcheck disable=SC2016  # PHP code
printf '<?php if (($argv[1] ?? "") === "cli" && ($argv[2] ?? "") === "version") { echo "WP-CLI 9.9.9\\n"; }\n' > "${WORK}/release/wp-cli.phar"
sign() { gpg --batch --quiet --homedir "$1" --pinentry-mode loopback --passphrase '' --armor --detach-sign --yes -o "${WORK}/release/wp-cli.phar.asc" "${WORK}/release/wp-cli.phar" 2> /dev/null; }
sign "${GNUPG_TEST}"

# curl stand-in: serves the release folder, and records each address
CURL_FAIL=0
curl() {
  local out="" url="" arg
  while [[ $# -gt 0 ]]; do
    arg="$1"; shift
    case "${arg}" in
      -o) out="$1"; shift ;;
      https://*) url="${arg}" ;;
      *) ;;
    esac
  done
  echo "${url}" >> "${WORK}/urls"
  [[ "${CURL_FAIL}" == "0" ]] || return 22
  if [[ "${url}" == *.asc ]]; then cp "${WORK}/release/wp-cli.phar.asc" "${out}"; else cp "${WORK}/release/wp-cli.phar" "${out}"; fi
}
export ES_WP_CLI_KEY="${WORK}/test-key.asc"
BIN="${WORK}/bin/wp"
mkdir -p "${WORK}/bin"
old_wp() { printf 'the installed WP-CLI\n' > "${BIN}"; chmod 755 "${BIN}"; : > "${WORK}/urls"; }
# run "<WP_CLI_VER>": "<exit status>:<what /usr/local/bin/wp holds now>"
run() {
  local status=0
  WP_CLI_VER="$1" install_wp_cli_release "${BIN}" > /dev/null 2>&1 || status=$?
  echo "${status}:$(if grep -q 'WP-CLI 9.9.9' "${BIN}"; then echo new; else echo old; fi)"
}

echo "install_wp_cli_release"
old_wp
check "a good signature and the right version: installed" "$(run 9.9.9)" "0:new"
check "from the release's own addresses" "$(paste -sd' ' "${WORK}/urls")" \
  "https://github.com/wp-cli/wp-cli/releases/download/v9.9.9/wp-cli-9.9.9.phar https://github.com/wp-cli/wp-cli/releases/download/v9.9.9/wp-cli-9.9.9.phar.asc"
# Git Bash's Windows file system has no execute bit; WSL and CI check the mode
EXPECTED_MODE=755
[[ "$(uname -o 2> /dev/null)" == "Msys" ]] && EXPECTED_MODE="$(stat -c %a "${BIN}")"
check "executable, and no file is left beside it" "$(stat -c %a "${BIN}"):$(find "${WORK}/bin" -type f | wc -l | tr -d ' ')" "${EXPECTED_MODE}:1"

old_wp
printf '// changed\n' >> "${WORK}/release/wp-cli.phar"
check "a phar changed after it was signed is refused, and WP-CLI stays" "$(run 9.9.9)" "1:old"
sed -i '$d' "${WORK}/release/wp-cli.phar"
sign "${WORK}/other-gnupg"
check "a phar signed with another key is refused" "$(run 9.9.9)" "1:old"
sign "${GNUPG_TEST}"
check "a phar that reports another version is refused" "$(run 9.9.8)" "1:old"
CURL_FAIL=1
check "a failed download is refused" "$(run 9.9.9)" "1:old"
CURL_FAIL=0
: > "${WORK}/urls"
check "WP_CLI_VER that is not a release is refused, without a download" \
  "$(run nightly):$(wc -l < "${WORK}/urls" | tr -d ' '):$(run ''):$(wc -l < "${WORK}/urls" | tr -d ' ')" "1:old:0:1:old:0"
ES_WP_CLI_KEY="${WORK}/missing.asc"
check "a missing key file is refused" "$(run 9.9.9)" "1:old"
ES_WP_CLI_KEY="${WORK}/test-key.asc"
check "and the next good run installs it" "$(run 9.9.9):$(find "${WORK}/bin" -type f | wc -l | tr -d ' ')" "0:new:1"

echo ""
echo "Passed: ${TESTS_PASSED}, failed: ${TESTS_FAILED}"
[[ "${TESTS_FAILED}" -eq 0 ]]
