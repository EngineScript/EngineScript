#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript CI Test: Notices
#----------------------------------------------------------------------------------
# notices.txt is valid and matches the README's Current Notices, an invalid line changes nothing,
# and a notice leaves both files 60 days after its date.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
README_TOOL="${REPO_ROOT}/.github/scripts/update-readme-notices.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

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
yes_no() { if "$@" > /dev/null 2>&1; then echo yes; else echo no; fi; }

echo "The repository"
check "notices.txt is valid, and the README shows the same notices" "$(yes_no bash "${README_TOOL}" --check)" "yes"
check "the section is directly below Minimum Requirements" \
  "$(grep -E '^## |^<!-- notices:start' "${REPO_ROOT}/README.md" | grep -A1 '^## Minimum Requirements$' | tail -n 1 | cut -c1-18)" "<!-- notices:start"

# From here on, a repository of its own, on a fixed day
export ES_README_ROOT="${WORK}"
export ES_NOTICES_TODAY="2026-12-10"
README="${WORK}/README.md"
NOTICES="${WORK}/notices.txt"
MARKERS=("<!-- notices:start (written by .github/scripts/update-readme-notices.sh) -->" "<!-- notices:end -->")
printf '%s\n' "# Title" "" "${MARKERS[@]}" "" "## Next" > "${WORK}/empty.md"
new_readme() { cp "${WORK}/empty.md" "${README}"; }
# How many notices the README shows
shown() { grep -c '^- \*\*' "${README}" || true; }

echo "Valid and invalid lines"
# line_is_valid "<line>": yes or no, or "changed" when an invalid line changed a file
line_is_valid() {
  local result
  new_readme
  printf '%s\n' "# Comment" "" "WARNING|2026-12-01|A good notice." "$1" > "${NOTICES}"
  cp "${NOTICES}" "${WORK}/before.txt"
  result="$(yes_no bash "${README_TOOL}")"
  if [[ "${result}" == "no" ]] && ! { cmp -s "${README}" "${WORK}/empty.md" && cmp -s "${NOTICES}" "${WORK}/before.txt"; }; then
    result="changed"
  fi
  echo "${result}"
}
ESCAPE=$'ACTION|2026-12-01|\e[31mText'
ACCENT=$'ACTION|2026-12-01|caf\xc3\xa9'
LINE_END=$'ACTION|2026-12-01|Text.\r'
LONGEST="$(printf 'x%.0s' {1..300})"
check "ACTION, WARNING, and AVAILABLE are levels" \
  "$(line_is_valid "ACTION|2026-12-01|Text.") $(line_is_valid "WARNING|2026-12-01|Text.") $(line_is_valid "AVAILABLE|2026-12-01|Text.")" "yes yes yes"
check "other levels are refused" "$(line_is_valid "TEST|2026-12-01|Text.") $(line_is_valid "|2026-12-01|Text.")" "no no"
check "a date that does not exist is refused" "$(line_is_valid "ACTION|2026-13-45|Text.") $(line_is_valid "ACTION|soon|Text.")" "no no"
check "a menu path in the message is fine" "$(line_is_valid "ACTION|2026-12-01|Use \`es.menu\` > Update Software.")" "yes"
check "HTML in the message is refused" \
  "$(line_is_valid "ACTION|2026-12-01|<b>Text</b>") $(line_is_valid "ACTION|2026-12-01|<!-- notices:end -->")" "no no"
check "another field, or no message, is refused" \
  "$(line_is_valid "ACTION|2026-12-01|all|Text.") $(line_is_valid "ACTION|2026-12-01|") $(line_is_valid "ACTION")" "no no no"
check "control characters and characters other than ASCII are refused" \
  "$(line_is_valid "${ESCAPE}") $(line_is_valid "${ACCENT}") $(line_is_valid "${LINE_END}")" "no no no"
check "a message has 300 characters at most" \
  "$(line_is_valid "ACTION|2026-12-01|${LONGEST}") $(line_is_valid "ACTION|2026-12-01|${LONGEST}x")" "yes no"

echo "The README"
new_readme
printf '%s\n' "# Comment" "" "WARNING|2026-12-20|Dated later." "ACTION|2026-10-12|On its 60th day." "ACTION|2026-10-11|On its 61st." > "${NOTICES}"
check "a missing notice fails the check" "$(yes_no bash "${README_TOOL}" --check)" "no"
check "and the check changes nothing" "$(yes_no cmp "${WORK}/empty.md" "${README}")" "yes"
bash "${README_TOOL}" > /dev/null
check "the README gets the notices that have not ended, in order" \
  "$(sed -n 's/^- \*\*\(.*\)/\1/p' "${README}" | paste -sd' ' -)" \
  "WARNING** (2026-12-20): Dated later. ACTION** (2026-10-12): On its 60th day."
check "under one heading, and the rest of the README stays" \
  "$(grep -c '^## Current Notices$' "${README}") $(head -n 1 "${README}") $(tail -n 1 "${README}")" "1 # Title ## Next"
check "the one that ended leaves notices.txt, and its comments stay" \
  "$(cut -d'|' -f1,2 "${NOTICES}" | paste -sd' ' -)" "# Comment  WARNING|2026-12-20 ACTION|2026-10-12"
check "then the check passes" "$(yes_no bash "${README_TOOL}" --check)" "yes"
cp "${README}" "${WORK}/written.md"
bash "${README_TOOL}" > /dev/null
check "running it again changes nothing" "$(yes_no cmp "${WORK}/written.md" "${README}")" "yes"
check "the check does not start to fail when a notice ends" "$(ES_NOTICES_TODAY=2027-06-01 yes_no bash "${README_TOOL}" --check)" "yes"
sed -i 's/Dated later/Edited by hand/' "${README}"
check "a notice edited only in the README fails the check" "$(yes_no bash "${README_TOOL}" --check)" "no"
ES_NOTICES_TODAY=2027-06-01 bash "${README_TOOL}" > /dev/null
check "without notices, the section is gone" "$(shown) $(yes_no cmp "${WORK}/empty.md" "${README}")" "0 yes"

echo "The README's markers"
printf '%s\n' "# Title" "${MARKERS[@]}" "${MARKERS[1]}" > "${README}"
check "a second end marker is refused" "$(yes_no bash "${README_TOOL}")" "no"
printf '%s\n' "# Title" "${MARKERS[1]}" "${MARKERS[0]}" "## Next" > "${README}"
check "an end marker above the start marker is refused" "$(yes_no bash "${README_TOOL}") $(tail -n 1 "${README}")" "no ## Next"

echo ""
echo "Passed: ${TESTS_PASSED}, failed: ${TESTS_FAILED}"
[[ "${TESTS_FAILED}" -eq 0 ]]
