#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript - A High-Performance WordPress Server Built on Ubuntu and Cloudflare
#----------------------------------------------------------------------------------
# Website:      https://EngineScript.com
# GitHub:       https://github.com/Enginescript/EngineScript
# License:      GPL v3.0
#----------------------------------------------------------------------------------
# Write the README's Current Notices section from notices.txt, and remove the notices that have
# ended from both. The section is empty when there are none. The daily version check runs this.
#
# --check changes nothing: it fails when notices.txt has an invalid line, when a notice that has
# not ended is missing from the README, or when the README has one that notices.txt does not. A
# notice that has ended may still be in both, so a check never starts failing by itself.
#
# Usage: update-readme-notices.sh [--check]
# scripts/ci/test-notices.sh tests it. ES_README_ROOT and ES_NOTICES_TODAY (YYYY-MM-DD) override
# the repository and the date for it.

set -euo pipefail

# Days a notice is shown, from its date
NOTICE_DAYS=60
MAX_LENGTH=300

ROOT="${ES_README_ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
TODAY="${ES_NOTICES_TODAY:-$(date -u +%F)}"
README="${ROOT}/README.md"
NOTICES="${ROOT}/notices.txt"
START="<!-- notices:start (written by .github/scripts/update-readme-notices.sh) -->"
END="<!-- notices:end -->"

if [[ "$(grep -cxF -e "${START}" "${README}")" != "1" || "$(grep -cxF -e "${END}" "${README}")" != "1" ]] \
  || ! awk -v start="${START}" -v end="${END}" '$0 == start { s = NR } $0 == end { e = NR } END { exit !(s < e) }' "${README}"; then
  echo "Error: README.md needs one notices:start line, and one notices:end line after it." >&2
  exit 1
fi

# Print how many days ago a day was (negative for a later day). Returns 1 when it is not a date.
days_since() {
  local day="$1" seconds
  [[ "${day}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1
  seconds="$(date -u -d "${day}" +%s 2> /dev/null)" || return 1
  echo $(( ($(date -u -d "${TODAY}" +%s) - seconds) / 86400 ))
}

# Printable ASCII without "|", "<", and ">" (so no HTML), except " > " as in a menu path
message_is_valid() {
  local message="$1" text
  text="${message// > / }"
  [[ -n "${message}" && "${#message}" -le "${MAX_LENGTH}" && "${text}" != *[\|\<\>]* ]] || return 1
  [[ -z "$(printf '%s' "${message}" | LC_ALL=C tr -d '\40-\176')" ]]
}

# ALL: every notice in notices.txt, as the README shows it. SHOWN: those that have not ended.
# KEPT: notices.txt without those that have.
ALL=""
SHOWN=""
KEPT=""
ENDED=""
number=0
status=0
while IFS= read -r line || [[ -n "${line}" ]]; do
  number=$((number + 1))
  if [[ -z "${line}" || "${line}" == "#"* ]]; then
    KEPT+="${line}"$'\n'
    continue
  fi
  IFS='|' read -r level day message <<< "${line}"
  if [[ ! "${level}" =~ ^(ACTION|WARNING|AVAILABLE)$ ]] || ! age="$(days_since "${day}")" \
    || ! message_is_valid "${message}"; then
    echo "Error: line ${number} of notices.txt is not valid." >&2
    status=1
    continue
  fi
  entry="- **${level}** (${day}): ${message}"$'\n'
  ALL+="${entry}"
  if (( age < NOTICE_DAYS )); then
    SHOWN+="${entry}"
    KEPT+="${line}"$'\n'
  else
    ENDED+="${line}"$'\n'
  fi
done < "${NOTICES}"
if [[ "${status}" -ne 0 ]]; then
  exit 1
fi

if [[ "${1:-}" == "--check" ]]; then
  IN_README="$(awk -v start="${START}" -v end="${END}" '$0 == end { on = 0 } on && /^- / { print } $0 == start { on = 1 }' "${README}")"
  while IFS= read -r line; do
    if [[ -n "${line}" ]] && ! grep -qxF -e "${line}" <<< "${IN_README}"; then
      echo "Missing from README.md: ${line}" >&2
      status=1
    fi
  done <<< "${SHOWN}"
  while IFS= read -r line; do
    if [[ -n "${line}" ]] && ! grep -qxF -e "${line}" <<< "${ALL}"; then
      echo "In README.md but not in notices.txt: ${line}" >&2
      status=1
    fi
  done <<< "${IN_README}"
  if [[ "${status}" -ne 0 ]]; then
    echo "Run: bash .github/scripts/update-readme-notices.sh" >&2
  fi
  exit "${status}"
fi

SECTION="$(mktemp)"
NEW="$(mktemp)"
trap 'rm -f "${SECTION}" "${NEW}"' EXIT

if [[ -n "${SHOWN}" ]]; then
  printf '\n## Current Notices\n\n%s\n----------\n\n' "${SHOWN}" > "${SECTION}"
fi
awk -v start="${START}" -v end="${END}" -v section="${SECTION}" '
  $0 == end { on = 0 }
  !on { print }
  $0 == start { on = 1; while ((getline line < section) > 0) print line }
' "${README}" > "${NEW}"
cat "${NEW}" > "${README}"

if [[ -n "${ENDED}" ]]; then
  printf '%s' "${KEPT}" > "${NOTICES}"
  printf 'Removed the notices that have ended:\n%s' "${ENDED}"
fi
