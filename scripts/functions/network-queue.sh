#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript - A High-Performance WordPress Server Built on Ubuntu and Cloudflare
#----------------------------------------------------------------------------------
# Website:      https://EngineScript.com
# GitHub:       https://github.com/Enginescript/EngineScript
# License:      GPL v3.0
#----------------------------------------------------------------------------------

# Run by network-queue.service at each start, so it needs nothing but iproute2 and /sys.
#
# The kernel gives a network card its queue when the card starts. Ubuntu 26.04 starts the card
# before /etc/sysctl.d is read, so it keeps the kernel's built-in queue instead of
# net.core.default_qdisc (fq, in 60-enginescript.conf). This gives such cards the default queue.
#
# Only real cards are changed (not lo, VPNs, or Docker's networks), and only a queue the kernel
# chose itself: tc shows those with the number 0:, and one set by a person or a program with
# another number. ES_SYS_NET overrides /sys/class/net (for tests).

SYS_NET="${ES_SYS_NET:-/sys/class/net}"

queue="$(sysctl -n net.core.default_qdisc 2> /dev/null)"
if [[ -z "${queue}" ]]; then
  echo "This system has no net.core.default_qdisc: nothing to do."
  exit 0
fi

failed=0
for path in "${SYS_NET}"/*; do
  [[ -e "${path}/device" ]] || continue
  card="${path##*/}"
  current="$(tc qdisc show dev "${card}" 2> /dev/null)"
  root="$(awk '$1 == "qdisc" && $3 == "0:" && $4 == "root" { print $2; exit }' <<< "${current}")"

  case "${root}" in
    # Set by someone else, already right, or a card that has not started (the kernel gives it the
    # default queue when it does)
    "" | "${queue}" | noop | noqueue) continue ;;
    # A card with several hardware queues: mq holds one queue for each
    mq)
      awk -v queue="${queue}" '$1 == "qdisc" && $3 == "0:" && $4 == "parent" && $2 != queue { found = 1 } END { exit !found }' <<< "${current}" || continue
      if tc qdisc replace dev "${card}" root handle 1: mq; then
        number=0
        for _ in "${path}"/queues/tx-*; do
          number=$((number + 1))
          tc qdisc replace dev "${card}" parent "1:$(printf '%x' "${number}")" "${queue}" || failed=1
        done
        echo "${card}: ${queue} on ${number} hardware queues."
      else
        failed=1
      fi
      ;;
    *)
      if tc qdisc replace dev "${card}" root "${queue}"; then
        echo "${card}: ${queue} instead of ${root}."
      else
        failed=1
      fi
      ;;
  esac
done
exit "${failed}"
