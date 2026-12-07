#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript CI Test: Origin Checks
#----------------------------------------------------------------------------------
# Every HTTPS server block in the Nginx templates requires Cloudflare's client certificate (it
# includes sslshared.conf and names the CA file), except the default server, which refuses the
# handshake; the only port 80 server redirects to HTTPS; and nothing turns ssl_verify_client off.
# Also covers the file reader behind those checks (nginx_server_blocks) and es.debug's origin
# checks (origin_checks) against a stand-in /etc/nginx.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
source "${REPO_ROOT}/scripts/functions/shared/enginescript-common.sh"
# Git Bash would turn openssl's "/CN=..." subjects into Windows paths
export MSYS2_ARG_CONV_EXCL="/CN="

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

NGINX_CONF="${REPO_ROOT}/config/etc/nginx"
TEMPLATES=("${NGINX_CONF}/admin/admin.localhost.conf" "${NGINX_CONF}/admin/admin.your-domain.conf" "${NGINX_CONF}/sites-available/your-domain.conf")
field() { nginx_server_block_field "$@"; }

# What is wrong with the server blocks of these files, one line per problem; nothing when all is
# well. sslshared.conf must turn ssl_verify_client on.
# Usage: tls_problems <sslshared.conf> <file>...
tls_problems() {
  local shared="$1" block where
  shift
  if [[ "$(grep -E '^[[:space:]]*ssl_verify_client[[:space:]]' "${shared}" | sed 's/^[[:space:]]*//')" != "ssl_verify_client on;" ]]; then
    echo "sslshared.conf: needs exactly one line, ssl_verify_client on;"
  fi
  while IFS= read -r block; do
    where="${block%%$'\t'*}"
    where="${where##*/}"
    if [[ "$(field "${block}" plain)" != "-" ]]; then
      [[ "$(field "${block}" redirect)" == "yes" && "$(field "${block}" tls)" == "no" ]] \
        || echo "${where}: listens without TLS and does not only redirect to HTTPS"
    fi
    [[ "$(field "${block}" tls)" == "yes" ]] || continue
    if [[ "$(field "${block}" default)" == "yes" ]]; then
      [[ "$(field "${block}" reject)" == "on" ]] || echo "${where}: default server without ssl_reject_handshake on"
      continue
    fi
    [[ "$(field "${block}" sslshared)" == "yes" ]] || echo "${where}: does not include sslshared.conf"
    [[ "$(field "${block}" client_ca)" != "-" ]] || echo "${where}: no ssl_client_certificate"
    [[ "$(field "${block}" verify)" == "-" || "$(field "${block}" verify)" == "on" ]] \
      || echo "${where}: ssl_verify_client $(field "${block}" verify)"
  done < <(nginx_server_blocks "$@")
}

echo "The templates"
check "only the three templates hold server blocks" \
  "$(grep -rlE '^[[:space:]]*server[[:space:]]*\{' "${NGINX_CONF}" | sed "s#${NGINX_CONF}/##" | sort | paste -sd' ' -)" \
  "admin/admin.localhost.conf admin/admin.your-domain.conf sites-available/your-domain.conf"
check "no script writes a server block of its own (vhosts are copies of the templates)" \
  "$(grep -rlE '^[[:space:]]*server[[:space:]]*\{' "${REPO_ROOT}/scripts" --include='*.sh' | grep -v '/scripts/ci/' || true)" ""
check "the reader finds four server blocks, three of them HTTPS" \
  "$(nginx_server_blocks "${TEMPLATES[@]}" | wc -l | tr -d ' '):$(nginx_server_blocks "${TEMPLATES[@]}" | grep -c $'\ttls=yes\t')" "4:3"
check "every HTTPS block requires the client certificate or refuses the handshake" \
  "$(tls_problems "${NGINX_CONF}/ssl/sslshared.conf" "${TEMPLATES[@]}")" ""
check "no Nginx file sets ssl_verify_client to anything but on" \
  "$(grep -rhE '^[[:space:]]*ssl_verify_client[[:space:]]' "${NGINX_CONF}" | sed 's/^[[:space:]]*//' | sort -u)" "ssl_verify_client on;"

echo "The reader (nginx_server_blocks)"
DEFAULT_TLS="$(nginx_server_blocks "${NGINX_CONF}/admin/admin.localhost.conf" | sed -n 2p)"
SITE="$(nginx_server_blocks "${NGINX_CONF}/sites-available/your-domain.conf")"
check "the port 80 server" \
  "$(nginx_server_blocks "${NGINX_CONF}/admin/admin.localhost.conf" | head -n 1 | cut -f2-)" \
  "$(printf 'tls=no\tquic=no\tplain=80\tdefault=no\tsslshared=no\tclient_ca=-\tverify=-\treject=-\tredirect=yes')"
check "the default HTTPS server: commented QUIC listeners, the handshake refused" \
  "$(field "${DEFAULT_TLS}" tls):$(field "${DEFAULT_TLS}" quic):$(field "${DEFAULT_TLS}" default):$(field "${DEFAULT_TLS}" reject)" "yes:commented:yes:on"
check "the site template" \
  "$(field "${SITE}" tls):$(field "${SITE}" sslshared):$(field "${SITE}" client_ca):$(field "${SITE}" verify)" \
  "yes:yes:/etc/nginx/ssl/cloudflare/origin-pull-ca.pem:-"
check "the line it starts on" "${SITE%%$'\t'*}" "${NGINX_CONF}/sites-available/your-domain.conf:4"
cat > "${WORK}/blocks.conf" << 'EOF'
# server { listen 8080; }
server {
  listen 443 quic reuseport;   # a comment
  listen [::]:8443 ssl;
  listen 80;
  listen [::]:80;
  location / {
    ssl_verify_client off;
  }
  ssl_verify_client optional_no_ca;
}
server {
  #listen 443 ssl;
  listen 127.0.0.1:81;
}
EOF
check "a QUIC listener, other ports, a location, and a commented line" \
  "$(nginx_server_blocks "${WORK}/blocks.conf" | cut -f2-5,8 | paste -sd'|' -)" \
  "$(printf 'tls=yes\tquic=yes\tplain=80\tdefault=no\tverify=optional_no_ca|tls=no\tquic=no\tplain=81\tdefault=no\tverify=-')"

echo "Broken templates are caught"
broken() {
  local name="$1" expr="$2" file
  mkdir -p "${WORK}/broken"
  file="${WORK}/broken/${name}.conf"
  sed -E "${expr}" "${NGINX_CONF}/sites-available/your-domain.conf" > "${file}"
  tls_problems "${NGINX_CONF}/ssl/sslshared.conf" "${file}"
}
check "a site without sslshared.conf" "$(broken no-shared '/include \/etc\/nginx\/ssl\/sslshared.conf;/d')" "no-shared.conf:4: does not include sslshared.conf"
check "a site without a CA file" "$(broken no-ca '/ssl_client_certificate /d')" "no-ca.conf:4: no ssl_client_certificate"
check "a site that makes the certificate optional" \
  "$(broken optional 's/^(  ssl_client_certificate .*)$/\1\n  ssl_verify_client optional;/')" "optional.conf:4: ssl_verify_client optional"
check "a commented QUIC listener counts: a QUIC-only server without sslshared.conf" \
  "$(broken quic-only '/listen (\[::\]:)?443 ssl;/d; /include \/etc\/nginx\/ssl\/sslshared.conf;/d')" "quic-only.conf:4: does not include sslshared.conf"
check "a site that also serves port 80" "$(broken port80 's/^(  listen 443 ssl;)$/\1\n  listen 80;/')" "port80.conf:4: listens without TLS and does not only redirect to HTTPS"
sed 's/ssl_reject_handshake on;/ssl_reject_handshake off;/' "${NGINX_CONF}/admin/admin.localhost.conf" > "${WORK}/broken/default.conf"
check "a default server that completes unknown handshakes" \
  "$(tls_problems "${NGINX_CONF}/ssl/sslshared.conf" "${WORK}/broken/default.conf")" "default.conf:23: default server without ssl_reject_handshake on"
sed 's/^ssl_verify_client on;/ssl_verify_client off;/' "${NGINX_CONF}/ssl/sslshared.conf" > "${WORK}/broken/sslshared.conf"
check "sslshared.conf with the check off" \
  "$(tls_problems "${WORK}/broken/sslshared.conf" "${TEMPLATES[@]}")" "sslshared.conf: needs exactly one line, ssl_verify_client on;"

echo "es.debug's origin checks (origin_checks)"
N="${WORK}/nginx"
mkdir -p "${N}/sites-enabled" "${N}/admin" "${N}/ssl/cloudflare" "${N}/ssl/example.com" "${N}/globals"
cp "${NGINX_CONF}/ssl/sslshared.conf" "${N}/ssl/"
cp "${NGINX_CONF}/ssl/cloudflare/origin-pull-ca.pem" "${N}/ssl/cloudflare/"
cp "${NGINX_CONF}/admin/admin.localhost.conf" "${N}/admin/"
sed "s#/etc/nginx/#${N}/#g" "${NGINX_CONF}/sites-available/your-domain.conf" > "${N}/sites-enabled/example.com.conf"
sed "s#/etc/nginx/#${N}/#g" "${NGINX_CONF}/admin/admin.your-domain.conf" > "${N}/admin/admin.example.com.conf"
{ echo "# Cloudflare IP addresses"; for i in $(seq 1 15); do echo "set_real_ip_from 192.0.2.${i}/32;"; done
  for i in $(seq 1 7); do echo "set_real_ip_from 2001:db8:${i}::/48;"; done; echo "real_ip_header CF-Connecting-IP;"; } > "${N}/globals/cloudflare.conf"
touch -d "2026-12-01 05:50:00 UTC" "${N}/globals/cloudflare.conf"
# A P-384 site certificate from a P-384 CA, as acme.sh installs them (cert.pem and ca.pem)
make_ca() { openssl req -x509 -newkey ec -pkeyopt "ec_paramgen_curve:$2" -nodes -days 30 -subj "/CN=$3" -keyout "$1.key" -out "$1.pem" > /dev/null 2>&1; }
make_ca "${WORK}/ca384" P-384 "es-test CA"
make_ca "${WORK}/ca256" P-256 "es-test old CA"
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-384 -nodes -subj "/CN=example.com" -keyout "${WORK}/site.key" -out "${WORK}/site.csr" > /dev/null 2>&1
openssl x509 -req -in "${WORK}/site.csr" -CA "${WORK}/ca384.pem" -CAkey "${WORK}/ca384.key" -CAcreateserial -days 30 -out "${N}/ssl/example.com/cert.pem" > /dev/null 2>&1
cp "${WORK}/ca384.pem" "${N}/ssl/example.com/ca.pem"
printf '# The server sites\nSITES=(\n"example.com"\n)\n' > "${WORK}/sites.sh"
export ES_NGINX_DIR="${N}" ES_SITES_LIST="${WORK}/sites.sh" ES_TODAY=2026-12-04 ES_ORIGIN_PULL_DIR="${WORK}/origin-pull"
UFW_STATUS='Status: active

To                         Action      From
--                         ------      ----
22                         ALLOW       Anywhere                   # SSH
80                         ALLOW       Anywhere                   # HTTP
443                        ALLOW       Anywhere                   # HTTPS
Anywhere                   ALLOW       173.245.48.0/20            # Cloudflare IP (TCP)
22 (v6)                    ALLOW       Anywhere (v6)              # SSH
80 (v6)                    ALLOW       Anywhere (v6)              # HTTP
443 (v6)                   ALLOW       Anywhere (v6)              # HTTPS'
ufw() { [[ "$1" == "status" ]] && printf '%s\n' "${UFW_STATUS}"; }
row() { origin_checks | awk -F'\t' -v k="$1" '$1 == k { print $2 }'; }

SHARED="client certificate required; Cloudflare's shared origin pull CA (any Cloudflare zone pointed at this server passes)"
check "the rows, in order" "$(origin_checks | cut -f1 | paste -sd'|' -)" \
  "Cloudflare ranges trusted for visitor addresses|Firewall|HTTP/3 (QUIC) listener|example.com|admin.example.com|example.com certificate|example.com Cloudflare origin certificate"
check "the Cloudflare ranges, with the day they were refreshed" "$(row "Cloudflare ranges trusted for visitor addresses")" "22 ranges, refreshed 2026-12-01"
check "a list not refreshed for over 45 days says so" \
  "$(ES_TODAY=2027-01-20 row "Cloudflare ranges trusted for visitor addresses")" \
  "22 ranges, refreshed 2026-12-01 (50 days ago: the list is refreshed on the 1st of each month, so check root's crontab)"
check "ports 80 and 443 open to everyone (EngineScript's UFW rules)" "$(row Firewall)" \
  "ports 80 and 443 open to every address: the client certificate (below) is what keeps everyone but Cloudflare out"
UFW_STATUS="$(grep -vE '^(80|443)( \(v6\))? ' <<< "${UFW_STATUS}")"
check "ports 80 and 443 limited to Cloudflare's ranges" "$(row Firewall)" "ports 80 and 443 open only to the addresses UFW lists"
UFW_STATUS="${UFW_STATUS}"$'\n''80,443/tcp (v6)            ALLOW IN    Anywhere (v6)'
check "a combined rule in verbose form counts as well" "$(row Firewall)" \
  "ports 80 and 443 open to every address: the client certificate (below) is what keeps everyone but Cloudflare out"
UFW_STATUS="$(printf 'Status: active\n\nTo   Action  From\n80/tcp   ALLOW   Anywhere\n')"
check "only port 80 open to everyone" "$(row Firewall)" "port 80 open to every address (it only redirects to HTTPS); 443 only to the addresses UFW lists"
UFW_STATUS="Status: inactive"
check "UFW off" "$(row Firewall)" "UFW is off: every port is open to every address"
ufw() { return 1; }
check "ufw failing (not root)" "$(row Firewall)" "unknown (ufw status failed)"
check "HTTP/3 off" "$(row "HTTP/3 (QUIC) listener")" "off"
check "the site requires Cloudflare's certificate, from the shared CA" "$(row example.com)" "${SHARED}"
check "and so does its admin subdomain" "$(row admin.example.com)" "${SHARED}"
check "the site certificate's key and its CA's key" "$(row "example.com certificate")" "key P-384, issuing CA key P-384"
check "the site uses Cloudflare's shared origin certificate" "$(row "example.com Cloudflare origin certificate")" "Cloudflare's shared certificate"

sed -i -E 's/^  #(listen .*443 default_server quic )/  \1/' "${N}/admin/admin.localhost.conf"
check "HTTP/3 on" "$(row "HTTP/3 (QUIC) listener")" \
  "on (UDP port 443). Cloudflare connects to origins over TCP, so only direct connections use it"
sed -i "s#ssl_client_certificate .*;#ssl_client_certificate ${WORK}/ca384.pem;#" "${N}/sites-enabled/example.com.conf"
check "a site with its own CA" "$(row example.com)" "client certificate required; own CA (es-test CA)"
sed -i "s#ssl_client_certificate .*;#ssl_client_certificate ${WORK}/missing.pem;#" "${N}/sites-enabled/example.com.conf"
check "a CA file that is missing" "$(row example.com)" "client certificate required; CA unknown (${WORK}/missing.pem is missing or not a certificate)"
sed -i 's/^ssl_verify_client on;/ssl_verify_client off;/' "${N}/ssl/sslshared.conf"
check "the check turned off in sslshared.conf" "$(row admin.example.com)" \
  "client certificate NOT required (ssl_verify_client off): anyone can connect directly; Cloudflare's shared origin pull CA (any Cloudflare zone pointed at this server passes)"
rm "${N}/ssl/sslshared.conf"
check "sslshared.conf missing" "$(row admin.example.com)" \
  "client certificate unknown (sslshared.conf is missing or does not set ssl_verify_client); Cloudflare's shared origin pull CA (any Cloudflare zone pointed at this server passes)"
rm "${N}/admin/admin.example.com.conf"
check "a vhost file that is missing" "$(row admin.example.com)" "unknown (${N}/admin/admin.example.com.conf is missing)"
cp "${WORK}/ca256.pem" "${N}/ssl/example.com/ca.pem"
check "a CA with a P-256 key gets the note" "$(row "example.com certificate")" \
  "key P-384, issuing CA key P-256 (renewed early: Chrome stops trusting it on 2027-03-15)"
rm -r "${N}/ssl/example.com" "${N}/globals/cloudflare.conf" "${N}/admin/admin.localhost.conf"
check "no certificate" "$(row "example.com certificate")" "unknown (no certificate in ${N}/ssl/example.com)"
check "no Cloudflare list" "$(row "Cloudflare ranges trusted for visitor addresses")" "unknown (${N}/globals/cloudflare.conf is missing)"
check "no default server" "$(row "HTTP/3 (QUIC) listener")" "unknown (${N}/admin/admin.localhost.conf is missing)"
printf '# The server sites\nSITES=(\n)\n' > "${WORK}/sites.sh"
check "no sites yet" "$(row Sites)" "none yet"

echo ""
echo "Passed: ${TESTS_PASSED}, failed: ${TESTS_FAILED}"
[[ "${TESTS_FAILED}" -eq 0 ]]
