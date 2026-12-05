#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript CI Test: acme.sh Release and Certificate Keys
#----------------------------------------------------------------------------------
# install_acme_sh_release installs exactly ACME_SH_VER from its git tag, and only when the tag is
# signed with the acme.sh release key EngineScript keeps, the files are the tag's, and the script
# reports that version; it turns acme.sh's self-upgrade off. A failed download or check leaves
# acme.sh as it was. update_acme_sh_release leaves a server on the pinned version alone.
# renew_p256_ca_certificates renews early only certificates whose chain has a CA with a P-256 key.
# New sites get a P-384 key, new at each renewal. The repository is a local stand-in whose tags
# are signed with throwaway SSH keys. Needs git (2.34 or newer), ssh-keygen, and openssl.

set -euo pipefail
# Git Bash would turn openssl's -subj "/CN=..." into a Windows path (other paths still convert)
export MSYS2_ARG_CONV_EXCL="/CN="

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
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

echo "The key, the version, and the scripts"
SIGNERS="${REPO_ROOT}/scripts/install/acme/acme-sh-allowed-signers"
grep -v '^#' "${SIGNERS}" | awk '{ print $3 " " $4 }' > "${WORK}/release-key.pub"
check "the key EngineScript keeps is the acme.sh release key, for git tags, and only that key" \
  "$(grep -vc '^#' "${SIGNERS}"):$(grep -v '^#' "${SIGNERS}" | awk '{ print $1 " " $2 }'):$(ssh-keygen -lf "${WORK}/release-key.pub" | awk '{ print $2 }')" \
  '1:github@neilpang.com namespaces="git":SHA256:M60qVafm/NUywQHXAkoQcj2v6KgkfrdSXv6mPejUUeE'
VARIABLE_VER="$(sed -n 's/^ACME_SH_VER="\(.*\)"$/\1/p' "${REPO_ROOT}/enginescript-variables.txt")"
check "ACME_SH_VER is a release version, the same in the CI copy of the variables" \
  "$([[ "${VARIABLE_VER}" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ ]] && echo release):$(sed -n 's/^ACME_SH_VER="\(.*\)"$/\1/p' "${REPO_ROOT}/.github/ci-config/enginescript-variables-ci.txt")" \
  "release:${VARIABLE_VER}"
check "the install uses the pinned release, not get.acme.sh or acme.sh's self-upgrade" \
  "$(grep -c '^[^#]*install_acme_sh_release' "${REPO_ROOT}/scripts/install/acme/acme-install.sh"):$(grep -cE '^[^#]*(get\.acme\.sh|--auto-upgrade)' "${REPO_ROOT}/scripts/install/acme/acme-install.sh" || true)" "1:0"
check "the daily maintenance and Update Server Tools update acme.sh, and the daily maintenance checks the chains" \
  "$(grep -c 'update/acme-update.sh' "${REPO_ROOT}/scripts/functions/cron/daily-maintenance.sh" "${REPO_ROOT}/scripts/update/software-update.sh" | cut -d: -f2 | paste -sd' ' -):$(grep -c 'certificate-chain-check.sh' "${REPO_ROOT}/scripts/functions/cron/daily-maintenance.sh")" "1 1:1"
check "new sites get a P-384 key, new at each renewal, and HIGH_SECURITY_SSL is gone" \
  "$(grep -c -- '-k ec-384 --always-force-new-domain-key' "${REPO_ROOT}/scripts/functions/shared/enginescript-shared-vhost.sh"):$(grep -rl 'HIGH_SECURITY_SSL' "${REPO_ROOT}/scripts/functions/shared/enginescript-shared-vhost.sh" "${REPO_ROOT}/config/home/enginescript-install-options.txt" | wc -l | tr -d ' ')" "1:0"

# A stand-in acme.sh repository. Its acme.sh reports the VER it was committed with; its --install
# copies it into --home and records the arguments, as acme.sh's own --install does with the script.
REPO="${WORK}/repo"
ssh-keygen -q -t ed25519 -N '' -C release -f "${WORK}/release-key"
ssh-keygen -q -t ed25519 -N '' -C other -f "${WORK}/other-key"
printf 'release@example.com namespaces="git" %s\n' "$(cut -d' ' -f1,2 "${WORK}/release-key.pub")" > "${WORK}/allowed_signers"
git init -q "${REPO}"
git -C "${REPO}" config user.name "Release"
git -C "${REPO}" config user.email "release@example.com"
git -C "${REPO}" config gpg.format ssh
git -C "${REPO}" config user.signingkey "${WORK}/release-key"
git -C "${REPO}" config commit.gpgsign false
git -C "${REPO}" config tag.gpgsign false
# commit_release <VER in the script>: a commit whose acme.sh reports that version
commit_release() {
  cat > "${REPO}/acme.sh" << EOF
#!/usr/bin/env bash
VER=$1
home="" args="\$*"
while [[ \$# -gt 0 ]]; do
  case "\$1" in --home) home="\$2"; shift ;; esac
  shift
done
[[ -n "\${home}" && ! -e "\${home}/fail-install" ]] || exit 1
mkdir -p "\${home}" && cp "\$0" "\${home}/acme.sh" && chmod 755 "\${home}/acme.sh"
printf '%s\n' "\${args}" >> "\${home}/install-calls"
EOF
  chmod 755 "${REPO}/acme.sh"
  git -C "${REPO}" add acme.sh
  git -C "${REPO}" commit -q -m "acme.sh $1"
}
commit_release 9.9.9
git -C "${REPO}" tag -s 9.9.9 -m "9.9.9"
commit_release 9.9.8
git -C "${REPO}" tag 9.9.8
commit_release 9.9.7
git -C "${REPO}" -c user.signingkey="${WORK}/other-key" tag -s 9.9.7 -m "9.9.7"
commit_release 1.0.0
git -C "${REPO}" tag -s 9.9.6 -m "9.9.6"

export ES_ACME_SH_REPO="${REPO}" ES_ACME_SH_SIGNERS="${WORK}/allowed_signers"
HOME_DIR="${WORK}/acme-home"
# run "<ACME_SH_VER>": "<exit status>:<the VER in the installed acme.sh, or none>"
run() {
  local status=0
  ACME_SH_VER="$1" install_acme_sh_release "${HOME_DIR}" > "${WORK}/run.log" 2>&1 || status=$?
  echo "${status}:$(acme_sh_installed_version "${HOME_DIR}" || true)"
}
installed() { acme_sh_installed_version "${HOME_DIR}"; }

echo "install_acme_sh_release"
check "a tag signed with the release key is installed" "$(run 9.9.9)" "0:9.9.9"
check "a first install sets up acme.sh's cron job and alias (no --nocron)" "$(cat "${HOME_DIR}/install-calls")" "--install --home ${HOME_DIR}"
check "acme.sh's self-upgrade is off, in one line" "$(grep -c '^AUTO_UPGRADE=' "${HOME_DIR}/account.conf"):$(grep -c "^AUTO_UPGRADE='0'$" "${HOME_DIR}/account.conf")" "1:1"
printf "ACCOUNT_EMAIL='admin@example.com'\nAUTO_UPGRADE='1'\n" > "${HOME_DIR}/account.conf"
check "an existing install is updated in place" "$(run 9.9.9)" "0:9.9.9"
check "and keeps its own cron job and alias" "$(tail -n 1 "${HOME_DIR}/install-calls")" "--install --home ${HOME_DIR} --nocron --noprofile"
check "and the self-upgrade it had on is turned off, the other settings kept" \
  "$(grep -c '^AUTO_UPGRADE=' "${HOME_DIR}/account.conf"):$(grep -c "^AUTO_UPGRADE='0'$" "${HOME_DIR}/account.conf"):$(grep -c '^ACCOUNT_EMAIL=' "${HOME_DIR}/account.conf")" "1:1:1"
check "an unsigned (lightweight) tag is refused, and acme.sh stays as it was" "$(run 9.9.8)" "1:9.9.9"
check "with the error naming the signature" "$(grep -c 'is not signed with the acme.sh release key' "${WORK}/run.log")" "1"
check "a tag signed with another key is refused" "$(run 9.9.7)" "1:9.9.9"
check "a signed tag whose acme.sh reports another version is refused" "$(run 9.9.6)" "1:9.9.9"
check "a tag that does not exist is refused" "$(run 9.9.5):$(grep -c 'could not be downloaded' "${WORK}/run.log")" "1:9.9.9:1"
check "ACME_SH_VER that is not a release is refused, before any download" \
  "$(run master):$(grep -c 'is not an acme.sh release version' "${WORK}/run.log"):$(run ''):$(grep -c 'could not be downloaded' "${WORK}/run.log" || true)" "1:9.9.9:1:1:9.9.9:0"
check "a missing key file is refused" "$(ES_ACME_SH_SIGNERS="${WORK}/missing" run 9.9.9)" "1:9.9.9"
touch "${HOME_DIR}/fail-install"
check "a failed --install is reported" "$(run 9.9.9):$(grep -c 'could not be installed' "${WORK}/run.log")" "1:9.9.9:1"
rm -f "${HOME_DIR}/fail-install"
ES_ACME_SH_SIGNERS="${WORK}/allowed_signers"

echo "update_acme_sh_release"
# update "<ACME_SH_VER>" "<acme.sh folder>": "<exit status>:<install calls so far>"
update() {
  local status=0
  ACME_SH_VER="$1" update_acme_sh_release "$2" > "${WORK}/run.log" 2>&1 || status=$?
  echo "${status}:$({ wc -l < "$2/install-calls"; } 2> /dev/null | tr -d ' ' || echo 0)"
}
calls="$(wc -l < "${HOME_DIR}/install-calls" | tr -d ' ')"
printf "AUTO_UPGRADE='1'\n" > "${HOME_DIR}/account.conf"
check "a server on the pinned version is left alone" "$(update 9.9.9 "${HOME_DIR}")" "0:${calls}"
check "but its self-upgrade is turned off" "$(cat "${HOME_DIR}/account.conf")" "AUTO_UPGRADE='0'"
sed -i 's/^VER=.*/VER=3.1.8/' "${HOME_DIR}/acme.sh"
check "a server on another version (acme.sh's master) gets the pinned release" "$(update 9.9.9 "${HOME_DIR}"):$(installed)" "0:$((calls + 1)):9.9.9"
check "a server without acme.sh is left alone" "$(update 9.9.9 "${WORK}/no-acme"):$([[ -e "${WORK}/no-acme" ]] && echo created || echo absent)" "0:0:absent"

echo "certificate_chain_ca_keys and renew_p256_ca_certificates"
PKI="${WORK}/pki"
mkdir -p "${PKI}"
# ca <name> <openssl key options>: a self-signed CA
ca() {
  openssl req -x509 -newkey "$2" "${@:3}" -nodes -days 30 -subj "/CN=$1" -keyout "${PKI}/$1.key" -out "${PKI}/$1.pem" 2> /dev/null
}
ca ca256 ec -pkeyopt ec_paramgen_curve:prime256v1
ca ca384 ec -pkeyopt ec_paramgen_curve:secp384r1
ca carsa rsa:2048
check "the key types of chains" \
  "$(certificate_chain_ca_keys "${PKI}/ca256.pem") $(certificate_chain_ca_keys "${PKI}/ca384.pem") $(certificate_chain_ca_keys "${PKI}/carsa.pem") $(cat "${PKI}/ca384.pem" "${PKI}/ca256.pem" > "${PKI}/mixed.pem"; certificate_chain_ca_keys "${PKI}/mixed.pem" | paste -sd+ -)" \
  "P-256 P-384 RSA P-384+P-256"
ACME_HOME="${WORK}/renew-acme"
SSL_DIR="${WORK}/renew-ssl"
mkdir -p "${ACME_HOME}"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/renew-calls"\n[[ "$3" != fail.test ]]\n' "${ACME_HOME}" > "${ACME_HOME}/acme.sh"
chmod 755 "${ACME_HOME}/acme.sh"
# site <domain> <CA chain file>: an acme.sh site, and its certificate (issued now) and chain
site() {
  mkdir -p "${ACME_HOME}/$1_ecc" "${SSL_DIR}/$1"
  printf "Le_Domain='%s'\n" "$1" > "${ACME_HOME}/$1_ecc/$1.conf"
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:secp384r1 -nodes -subj "/CN=$1" -keyout "${PKI}/$1.key" -out "${PKI}/$1.csr" 2> /dev/null
  openssl x509 -req -in "${PKI}/$1.csr" -CA "${PKI}/ca384.pem" -CAkey "${PKI}/ca384.key" -CAcreateserial -days 30 -out "${SSL_DIR}/$1/cert.pem" 2> /dev/null
  cp "$2" "${SSL_DIR}/$1/ca.pem"
}
site p256.test "${PKI}/ca256.pem"
site p384.test "${PKI}/ca384.pem"
site rsa.test "${PKI}/carsa.pem"
site mixed.test "${PKI}/mixed.pem"
site fail.test "${PKI}/ca256.pem"
mkdir -p "${ACME_HOME}/nocert.test_ecc"
printf "Le_Domain='nocert.test'\n" > "${ACME_HOME}/nocert.test_ecc/nocert.test.conf"
printf "[req]\n" > "${ACME_HOME}/p256.test_ecc/p256.test.csr.conf"
# renew_on <YYYY-MM-DD> [start date]: "<exit status>:<the domains renewed, in order>"
renew_on() {
  local status=0
  rm -f "${ACME_HOME}/renew-calls"
  ES_ACME_HOME="${ACME_HOME}" ES_NGINX_SSL_DIR="${SSL_DIR}" ES_TODAY="$1" ES_P256_RENEW_FROM="${2:-2000-01-01}" \
    renew_p256_ca_certificates > "${WORK}/run.log" 2>&1 || status=$?
  echo "${status}:$(awk '{ print $3 }' "${ACME_HOME}/renew-calls" 2> /dev/null | paste -sd' ' -)"
}
IN_10_DAYS="$(date -u -d '+10 days' +%F)"
check "certificates at least 7 days old that chain to a P-256 CA are renewed, also in a mixed chain; a failed renewal is reported" \
  "$(renew_on "${IN_10_DAYS}")" "1:fail.test mixed.test p256.test"
check "with acme.sh's --renew --ecc --force (the saved settings, so the P-384 key)" "$(grep -c -- '^--renew -d p256.test --ecc --force$' "${ACME_HOME}/renew-calls")" "1"
check "a certificate younger than 7 days is left alone" "$(renew_on "$(date -u -d '+3 days' +%F)")" "0:"
check "nothing is renewed before the start date" "$(renew_on "${IN_10_DAYS}" 2999-01-01)" "0:"
check "the default start date is after ZeroSSL's move to P-384 CAs" \
  "$(sed -n 's/.*ES_P256_RENEW_FROM:-\([0-9-]*\)}.*/\1/p' "${REPO_ROOT}/scripts/functions/shared/enginescript-common.sh")" "2026-12-21"

echo ""
echo "Passed: ${TESTS_PASSED}, failed: ${TESTS_FAILED}"
[[ "${TESTS_FAILED}" -eq 0 ]]
