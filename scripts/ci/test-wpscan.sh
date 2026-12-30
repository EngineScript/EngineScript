#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript CI Test: WPScan Vulnerability Scan
#----------------------------------------------------------------------------------
# wpscan_site must give WPScan the names of the site's installed plugins and themes, keep the API
# token out of every command line, and say when the scan cannot show vulnerabilities: without a
# token, with no requests left today, or with too few for the whole scan. wpscan and curl are
# replaced with stand-ins that record what they were asked to do.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
export ES_SITES_DIR="${WORK}/sites"
export WPSCAN_LOG="${WORK}/wpscan.log" CURL_LOG="${WORK}/curl.log" API_ANSWERS="${WORK}/answers" LIST_FILES="${WORK}/list-files"

source "${REPO_ROOT}/scripts/functions/shared/enginescript-prompts.sh"
# shellcheck source=scripts/functions/shared/enginescript-wpscan.sh
source "${REPO_ROOT}/scripts/functions/shared/enginescript-wpscan.sh"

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

# Usage: check "<description>" "<actual>" "<expected>"
check() {
  local description="$1" actual="$2" expected="$3"
  if [[ "${actual}" == "${expected}" ]]; then
    pass "${description}"
  else
    fail "${description} (expected '${expected}', got '${actual}')"
  fi
}

mkdir -p "${WORK}/bin"
# wpscan stand-in: records its arguments, with the names in a list file in place of its path, and
# the token in its environment; its status is WPSCAN_STATUS
cat > "${WORK}/bin/wpscan" << 'EOF'
#!/usr/bin/env bash
line=""
for arg in "$@"; do
  if [[ -f "${arg}" ]]; then
    echo "${arg}" >> "${LIST_FILES}"
    arg="$(paste -sd, "${arg}")"
  fi
  line+="${arg} "
done
echo "${line}[token: ${WPSCAN_API_TOKEN:-none}]" >> "${WPSCAN_LOG}"
exit "${WPSCAN_STATUS:-0}"
EOF
# curl stand-in: records its arguments and stdin, and prints the next line of API_ANSWERS
cat > "${WORK}/bin/curl" << 'EOF'
#!/usr/bin/env bash
echo "$* [stdin: $(cat)]" >> "${CURL_LOG}"
head -n 1 "${API_ANSWERS}"
sed -i 1d "${API_ANSWERS}"
EOF
chmod +x "${WORK}/bin/wpscan" "${WORK}/bin/curl"
export PATH="${WORK}/bin:${PATH}"

CONTENT="${ES_SITES_DIR}/example.com/html/wp-content"
mkdir -p "${CONTENT}/plugins/"{akismet,contact-form-7,'two words','a,b',-url,.hidden} "${CONTENT}/themes/twentytwentyfive"
touch "${CONTENT}/plugins/index.php" "${CONTENT}/plugins/hello.php"
mkdir -p "${ES_SITES_DIR}/empty.com/html"
ALL_ARGS="--url https://example.com --enumerate ap,at,cb --plugins-list akismet,contact-form-7 --plugins-detection mixed --plugins-threshold 0 --themes-list twentytwentyfive --themes-detection mixed --themes-threshold 0"

# Usage: scan <site> <token> <answer to the question> [requests left before the scan, and after it]
# Sets OUT, STATUS, and CALLS (what wpscan was asked)
scan() {
  local site="$1" answer="$3"
  # shellcheck disable=SC2034 # read by wpscan_site
  WPSCANAPI="$2"
  shift 3
  : > "${WPSCAN_LOG}"
  : > "${CURL_LOG}"
  printf '%s\n' "$@" > "${API_ANSWERS}"
  STATUS=0
  OUT="$(wpscan_site "${site}" <<< "${answer}" 2>&1)" || STATUS=$?
  CALLS="$(cat "${WPSCAN_LOG}")"
}
left() { echo "{\"plan\":\"free\",\"requests_remaining\":$1}"; }
# Usage: says "<text>": yes or no
says() { grep -qF -- "$1" <<< "${OUT}" && echo yes || echo no; }

echo "The installed plugins and themes"
check "the plugins are the folders with a plain name" "$(wpscan_installed example.com plugins | tr '\n' ' ')" "akismet contact-form-7 "
check "a site without plugins has none" "$(wpscan_installed empty.com plugins || true)" ""

echo "Without a token"
for token in "" PLACEHOLDER; do
  scan example.com "${token}" ""
  check "'${token}': the scan runs, with the installed plugins and themes" "${STATUS}:${CALLS}" "0:${ALL_ARGS} [token: none]"
  check "'${token}': it says that it cannot show vulnerabilities" "$(says "WPSCANAPI is not set, so this scan cannot show known vulnerabilities")" "yes"
  check "'${token}': WPScan's API is not asked" "$(cat "${CURL_LOG}")" ""
done

echo "With a token"
scan example.com SECRET "" "$(left 25)" "$(left 21)"
check "the token is in wpscan's environment, not in its arguments" "${STATUS}:${CALLS}" "0:${ALL_ARGS} [token: SECRET]"
check "curl gets it on stdin" "$(grep -c 'stdin: header = "Authorization: Token token=SECRET"' "${CURL_LOG}"):$(sed 's/\[stdin.*//' "${CURL_LOG}" | grep -c SECRET || true)" "2:0"
check "it says how many requests the scan uses, and shows no warning" \
  "$(says "uses about 4 of your WPScan API token's daily requests (left today: 25)"):$(says WARNING)" "yes:no"
scan example.com SECRET "" "$(left 4)" "$(left 1)"
check "exactly enough requests: no question" "${STATUS}:$(grep -c . <<< "${CALLS}"):$(says WARNING)" "0:1:no"
scan example.com SECRET "" "$(left -1)" "$(left -1)"
check "a plan without a limit" "${STATUS}:$(says "left today: unlimited"):$(says WARNING)" "0:yes:no"
WPSCAN_STATUS=5 scan empty.com SECRET "" "$(left 25)" "$(left 24)"
check "a site without plugins or themes, and wpscan's own status" "${STATUS}:${CALLS}" "5:--url https://empty.com --enumerate ap,at,cb [token: SECRET]"

check "the list files are removed after each scan" \
  "$(sort -u "${LIST_FILES}" | wc -l | tr -d ' '):$(while read -r file; do [[ ! -e "${file}" ]] || echo "${file}"; done < "${LIST_FILES}")" "10:"

echo "The daily limit"
scan example.com SECRET "" "$(left 0)"
check "no requests left: it says so and does not scan" "${STATUS}:${CALLS}:$(says "There are none left")" "1::yes"
scan example.com SECRET "n" "$(left 3)"
check "too few: it warns, and 'n' does not scan" "${STATUS}:${CALLS}:$(says "not enough for the whole scan")" "1::yes"
scan example.com SECRET "" "$(left 3)"
check "Enter does not scan either" "${STATUS}:${CALLS}" "1:"
scan example.com SECRET "y" "$(left 3)" "$(left 0)"
check "'y' scans, and the end says that it may not be complete" "${STATUS}:$(grep -c . <<< "${CALLS}"):$(says "this scan may not be complete")" "0:1:yes"
scan example.com SECRET "" "" "$(left 0)"
check "requests that ran out unseen are reported too" "${STATUS}:$(says "left today: unknown"):$(says "this scan may not be complete")" "0:yes:yes"
scan example.com SECRET "" '{"status":"forbidden"}' '{"status":"forbidden"}'
check "a token WPScan refuses: WPScan gets to say so" "$(grep -c . <<< "${CALLS}"):$(says "left today: unknown"):$(says WARNING)" "1:yes:no"
scan example.com SECRET "" "<html>error</html>" "<html>error</html>"
check "an answer that is not JSON is 'unknown'" "$(grep -c . <<< "${CALLS}"):$(says "left today: unknown")" "1:yes"

echo ""
echo "======================================================="
echo "  RESULTS: ${TESTS_PASSED} passed, ${TESTS_FAILED} failed"
echo "======================================================="
[[ "${TESTS_FAILED}" -eq 0 ]]
