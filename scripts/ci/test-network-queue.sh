#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript CI Test: Network Queue
#----------------------------------------------------------------------------------
# scripts/functions/network-queue.sh gives net.core.default_qdisc to the network cards that
# started before it was set, and to nothing else; the install and the update both install its
# service; and the kernel settings file asks for fq and loose reverse path filtering.
# tc and sysctl are stand-ins that read and record text.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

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

mkdir -p "${WORK}/bin" "${WORK}/tc"
# tc qdisc show dev <card>: prints ${WORK}/tc/<card>. Anything else: recorded, fails for "broken"
cat > "${WORK}/bin/tc" << 'STUB'
#!/usr/bin/env bash
if [[ "$2" == "show" ]]; then cat "${WORK}/tc/$4"; exit; fi
echo "$*" >> "${WORK}/calls"
[[ "$4" != "broken" ]]
STUB
cat > "${WORK}/bin/sysctl" << 'STUB'
#!/usr/bin/env bash
[[ -n "${QUEUE}" ]] && echo "${QUEUE}"
STUB
chmod +x "${WORK}/bin/tc" "${WORK}/bin/sysctl"
export WORK

# card <name> <hardware queues, 0 = not a real card>: its folder; tc's text comes from stdin
card() {
  local i
  mkdir -p "${WORK}/net/$1/queues"
  for ((i = 0; i < $2; i++)); do mkdir -p "${WORK}/net/$1/device" "${WORK}/net/$1/queues/tx-${i}"; done
  cat > "${WORK}/tc/$1"
}
# run <default queue>: the tc changes made, joined by ";", then the exit code
run() {
  local code=0
  : > "${WORK}/calls"
  QUEUE="$1" ES_SYS_NET="${WORK}/net" PATH="${WORK}/bin:${PATH}" bash "${REPO_ROOT}/scripts/functions/network-queue.sh" > "${WORK}/out" 2>&1 || code=$?
  echo "$(paste -sd';' "${WORK}/calls"):${code}"
}
reset() { rm -rf "${WORK:?}/net" "${WORK:?}/tc"; mkdir -p "${WORK}/net" "${WORK}/tc"; }

echo "One hardware queue"
reset
card eth0 1 <<< "qdisc pfifo_fast 0: root refcnt 2 bands 3 priomap 1 2 2 2 1 2 0 0 1 1 1 1 1 1 1 1"
check "a card that started too early gets fq" "$(run fq)" "qdisc replace dev eth0 root fq:0"
check "the default queue is the one in the kernel settings, not always fq" "$(run fq_codel)" "qdisc replace dev eth0 root fq_codel:0"
check "without the setting (a container), nothing changes" "$(run "")" ":0"
card eth0 1 <<< "qdisc fq 0: root refcnt 2 limit 10000p flow_limit 100p"
check "a card that has fq from the kernel is left alone" "$(run fq)" ":0"
card eth0 1 <<< "qdisc fq 8001: root refcnt 2 limit 10000p flow_limit 100p"
check "a second run changes nothing" "$(run fq)" ":0"
card eth0 1 <<< "qdisc cake 8002: root refcnt 2 bandwidth 100Mbit"
check "a queue the owner set is left alone" "$(run fq)" ":0"
card eth0 1 <<< "qdisc noop 0: root refcnt 2"
check "a card that has not started is left alone" "$(run fq)" ":0"
printf '%s\n' "qdisc pfifo_fast 0: root refcnt 2 bands 3" "qdisc ingress ffff: parent ffff:fff1 ----------------" | card eth0 1
check "an ingress queue beside it does not matter" "$(run fq)" "qdisc replace dev eth0 root fq:0"

echo "Several hardware queues"
reset
{ echo "qdisc mq 0: root"; for i in 1 2 3; do echo "qdisc pfifo_fast 0: parent :${i} bands 3"; done; } | card ens3 3
check "each hardware queue gets fq" "$(run fq)" \
  "qdisc replace dev ens3 root handle 1: mq;qdisc replace dev ens3 parent 1:1 fq;qdisc replace dev ens3 parent 1:2 fq;qdisc replace dev ens3 parent 1:3 fq:0"
{ echo "qdisc mq 0: root"; for i in 1 2 3; do echo "qdisc fq 0: parent :${i} limit 10000p"; done; } | card ens3 3
check "a card that has fq on each is left alone" "$(run fq)" ":0"
reset
{ echo "qdisc mq 0: root"; echo "qdisc pfifo_fast 0: parent :1 bands 3"; } | card ens3 17
run fq > /dev/null
check "tc's queue numbers are hexadecimal" "$(tail -n 2 "${WORK}/calls" | paste -sd';')" "qdisc replace dev ens3 parent 1:10 fq;qdisc replace dev ens3 parent 1:11 fq"

echo "Several cards"
reset
card lo 0 <<< "qdisc noqueue 0: root refcnt 2"
card wg0 0 <<< "qdisc pfifo_fast 0: root refcnt 2"
card broken 1 <<< "qdisc pfifo_fast 0: root refcnt 2"
card eth1 1 <<< "qdisc pfifo_fast 0: root refcnt 2"
check "only real cards are changed; one that refuses does not stop the next, and is reported" "$(run fq)" \
  "qdisc replace dev broken root fq;qdisc replace dev eth1 root fq:1"

echo "The service and the kernel settings"
UNIT="${REPO_ROOT}/config/etc/systemd/system/network-queue.service"
script="$(sed -n 's#^ExecStart=/bin/bash /usr/local/bin/enginescript/##p' "${UNIT}")"
check "the service runs the script" "$(test -f "${REPO_ROOT}/${script}" && echo "${script}")" "scripts/functions/network-queue.sh"
check "it starts after the kernel settings" "$(grep -c '^After=.*systemd-sysctl.service' "${UNIT}")" "1"
for file in scripts/install/kernel/kernel-tweaks-install.sh scripts/functions/auto-upgrade/sync-server-config.sh; do
  check "${file##*/} installs it after the kernel settings" \
    "$(grep -oE '^install_enginescript_(sysctl|network_queue)' "${REPO_ROOT}/${file}" | paste -sd' ')" "install_enginescript_sysctl install_enginescript_network_queue"
done
SYSCTL="${REPO_ROOT}/config/etc/sysctl.d/60-enginescript.conf"
check "the kernel settings ask for BBR and fq" "$(grep -cxE 'net\.ipv4\.tcp_congestion_control = bbr|net\.core\.default_qdisc = fq' "${SYSCTL}")" "2"
check "reverse path filtering is loose, and nothing sets it strict" "$(grep -E '^[^#]*rp_filter' "${SYSCTL}" | paste -sd';')" \
  "net.ipv4.conf.all.rp_filter = 2;net.ipv4.conf.default.rp_filter = 2"

echo ""
echo "Passed: ${TESTS_PASSED}, failed: ${TESTS_FAILED}"
[[ "${TESTS_FAILED}" -eq 0 ]]
