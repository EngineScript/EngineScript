#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript - A High-Performance WordPress Server Built on Ubuntu and Cloudflare
#----------------------------------------------------------------------------------
# Website:      https://EngineScript.com
# GitHub:       https://github.com/Enginescript/EngineScript
# License:      GPL v3.0
#----------------------------------------------------------------------------------

# Cloudflare origin certificate (optional, per domain, from Domain Configuration Tools)
#
# Cloudflare proves it is Cloudflare to this server with a client certificate (Authenticated
# Origin Pulls). By default that is a certificate Cloudflare shares across all its customers, so
# any Cloudflare account can present it. With this switched on, the domain's zone presents its own
# ML-DSA-44 (post-quantum) client certificate, signed by a CA that only this server has, and the
# domain's vhosts trust only that CA.
#
# Phases, in /etc/enginescript/origin-pull/<domain>/state:
#   transition  the client certificate is uploaded; the vhosts trust both the domain's CA and
#               Cloudflare's shared CA while Cloudflare rolls it out to its machines
#   enforced    24 hours later, the daily maintenance makes the vhosts trust only the domain's CA
#               (after Cloudflare reports the certificate active and the site still answers)
#   disabling   switched off: the vhosts trust both CAs again, the certificate is deleted from the
#               zone, and Cloudflare is switched back to its shared certificate once the delete has
#               taken effect (origin_pull_restore_shared); a background watch checks the site for
#               30 minutes (origin_pull_watch); 24 hours later, if the site still answers through
#               Cloudflare, the vhosts trust only Cloudflare's shared CA and the files go
#
# Files: the CA key and certificate in /etc/enginescript/origin-pull/<domain>/ (root only, in the
# daily configuration backup); the client key is deleted once Cloudflare has it. Nginx reads only
# the CA files in /etc/nginx/ssl/<domain>/: origin-pull-ca.pem (the domain's CA) and
# origin-pull-transition.pem (the domain's CA and Cloudflare's shared CA).
#
# The vhosts of a zone are the domain's own, its admin subdomain's, and any *.<domain> vhost (a
# staging copy): zone-level certificates apply to every hostname in the zone.
#
# ES_ORIGIN_PULL_DIR, ES_NGINX_DIR, and ES_ORIGIN_PULL_NOW (epoch seconds) override the folders and
# the time for tests. ES_ORIGIN_PULL_OPENSSL names the OpenSSL to use, and ES_ORIGIN_PULL_KEY_ALG=EC
# makes P-256 keys instead of ML-DSA-44, for tests on systems whose OpenSSL is older than 3.5.

ORIGIN_PULL_WAIT_SECONDS=86400
ORIGIN_PULL_RENEW_DAYS=60
ORIGIN_PULL_CA_DAYS=10950
ORIGIN_PULL_CLIENT_DAYS=1825
ORIGIN_PULL_CA_NAME="EngineScript Origin Pull CA"
# Seconds to wait before each try at switching Cloudflare back to its shared certificate: after
# a delete, and when the menu retries later (no wait first, the delete is long done)
ORIGIN_PULL_RESTORE_WAITS="${ORIGIN_PULL_RESTORE_WAITS:-30 60 90 120}"
ORIGIN_PULL_RETRY_WAITS="${ORIGIN_PULL_RETRY_WAITS:-0 60 90 120}"
# The background watch after a switch back: a check through Cloudflare every minute for 30
# minutes, and at most 5 switches of Authenticated Origin Pulls when the site is refused
ORIGIN_PULL_WATCH_CHECKS="${ORIGIN_PULL_WATCH_CHECKS:-30}"
ORIGIN_PULL_WATCH_SECONDS="${ORIGIN_PULL_WATCH_SECONDS:-60}"
ORIGIN_PULL_WATCH_TOGGLES=5

origin_pull_dir() { printf '%s/%s\n' "${ES_ORIGIN_PULL_DIR:-/etc/enginescript/origin-pull}" "$1"; }
origin_pull_log() { printf '%s/origin-pull-%s.log\n' "${ES_ORIGIN_PULL_LOG_DIR:-/var/log/EngineScript}" "$1"; }
origin_pull_ssl_dir() { printf '%s/ssl/%s\n' "${ES_NGINX_DIR:-/etc/nginx}" "$1"; }
origin_pull_shared_ca() { printf '%s/ssl/cloudflare/origin-pull-ca.pem\n' "${ES_NGINX_DIR:-/etc/nginx}"; }
origin_pull_now() { printf '%s\n' "${ES_ORIGIN_PULL_NOW:-$(date +%s)}"; }

# One value from a domain's state file (nothing when unset)
# Usage: origin_pull_get <domain> <key>
function origin_pull_get() {
    sed -n "s/^$2=//p" "$(origin_pull_dir "$1")/state" 2> /dev/null | tail -n 1
}

# Set (or, with no value, remove) one value in a domain's state file
# Usage: origin_pull_set <domain> <key> [value]
function origin_pull_set() {
    local file
    file="$(origin_pull_dir "$1")/state"
    [[ -f "${file}" ]] || { ( umask 077; : > "${file}" ) || return 1; }
    sed -i "/^$2=/d" "${file}"
    if [[ -n "${3:-}" ]]; then
        printf '%s=%s\n' "$2" "$3" >> "${file}"
    fi
}


# ----------------------------------------------------------------
# Keys and certificates

# Make a private key: ML-DSA-44 in the seed-only form Cloudflare requires
# Usage: origin_pull_genkey <openssl> <output file>
function origin_pull_genkey() {
    if [[ "${ES_ORIGIN_PULL_KEY_ALG:-mldsa44}" == "EC" ]]; then
        "$1" genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$2"
    else
        "$1" genpkey -algorithm mldsa44 -provparam ml-dsa.output_formats=seed-only -out "$2"
    fi
}

# Find an OpenSSL that makes the keys and set ORIGIN_PULL_OPENSSL: the one Nginx was built with,
# then any other EngineScript build, then the system's (Ubuntu 24.04's OpenSSL 3.0 has no ML-DSA)
function origin_pull_find_openssl() {
    local candidate
    for candidate in "${ES_ORIGIN_PULL_OPENSSL:-}" "/usr/src/openssl-${OPENSSL_VER:-none}/.openssl/bin/openssl" \
        $(ls -1d /usr/src/openssl-*/.openssl/bin/openssl 2> /dev/null | sort -rV) /usr/bin/openssl; do
        [[ -n "${candidate}" && -x "${candidate}" ]] || continue
        if origin_pull_genkey "${candidate}" /dev/null > /dev/null 2>&1; then
            ORIGIN_PULL_OPENSSL="${candidate}"
            return 0
        fi
    done
    return 1
}

# True when Nginx was built with OpenSSL 3.5 or later, which it needs to check an ML-DSA certificate
function origin_pull_nginx_supported() {
    local version
    [[ "${ES_ORIGIN_PULL_KEY_ALG:-mldsa44}" == "EC" ]] && return 0
    version="$(nginx -V 2>&1 | sed -n 's/.*built with OpenSSL \([0-9]*\.[0-9]*\).*/\1/p' | head -n 1)"
    [[ -n "${version}" ]] && awk -v v="${version}" 'BEGIN { split(v, p, "."); exit !(p[1] > 3 || (p[1] == 3 && p[2] >= 5)) }'
}

# The minimal configuration "openssl req" needs: the OpenSSL EngineScript builds has no openssl.cnf
function origin_pull_req_config() {
    local file
    file="$(origin_pull_dir "$1")/openssl.cnf"
    [[ -f "${file}" ]] || printf '%s\n' '[req]' 'distinguished_name = dn' '[dn]' > "${file}"
    printf '%s\n' "${file}"
}

# Make the domain's CA, unless it has one. The CA extensions are explicit: without openssl.cnf,
# "openssl req -x509" adds none, and OpenSSL then rejects the CA.
# Usage: origin_pull_make_ca <domain>
function origin_pull_make_ca() {
    local dir config
    dir="$(origin_pull_dir "$1")"
    [[ -s "${dir}/ca.key" && -s "${dir}/ca.crt" ]] && return 0
    mkdir -p "${dir}" && chmod 700 "${dir}" || return 1
    config="$(origin_pull_req_config "$1")"
    (
        umask 077
        origin_pull_genkey "${ORIGIN_PULL_OPENSSL}" "${dir}/ca.key" \
            && "${ORIGIN_PULL_OPENSSL}" req -config "${config}" -new -x509 -key "${dir}/ca.key" -out "${dir}/ca.crt" \
                -days "${ORIGIN_PULL_CA_DAYS}" -subj "/CN=${ORIGIN_PULL_CA_NAME} $1" \
                -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign \
                -addext subjectKeyIdentifier=hash
    ) >> "${dir}/openssl.log" 2>&1 || { rm -f "${dir}/ca.key" "${dir}/ca.crt"; return 1; }
}

# Make a client certificate for the zone, signed by the domain's CA: client.key and client.crt in
# <folder>, checked against the CA for client authentication
# Usage: origin_pull_make_client <domain> <folder>
function origin_pull_make_client() {
    local dir out="$2" config
    dir="$(origin_pull_dir "$1")"
    config="$(origin_pull_req_config "$1")"
    (
        umask 077
        origin_pull_genkey "${ORIGIN_PULL_OPENSSL}" "${out}/client.key" \
            && "${ORIGIN_PULL_OPENSSL}" req -config "${config}" -new -key "${out}/client.key" -out "${out}/client.csr" \
                -subj "/CN=$1" -addext basicConstraints=CA:FALSE -addext keyUsage=digitalSignature \
                -addext extendedKeyUsage=clientAuth -addext "subjectAltName=DNS:$1,DNS:*.$1" \
            && "${ORIGIN_PULL_OPENSSL}" x509 -req -in "${out}/client.csr" -CA "${dir}/ca.crt" -CAkey "${dir}/ca.key" \
                -CAserial "${dir}/ca.srl" -CAcreateserial -out "${out}/client.crt" -days "${ORIGIN_PULL_CLIENT_DAYS}" \
                -copy_extensions copy \
            && "${ORIGIN_PULL_OPENSSL}" verify -CAfile "${dir}/ca.crt" -purpose sslclient "${out}/client.crt"
    ) >> "${dir}/openssl.log" 2>&1
}

# A certificate's expiry date (YYYY-MM-DD)
function origin_pull_cert_expiry() {
    date -u -d "$("${ORIGIN_PULL_OPENSSL:-openssl}" x509 -noout -enddate -in "$1" 2> /dev/null | cut -d= -f2)" +%F 2> /dev/null
}


# ----------------------------------------------------------------
# Nginx

# The vhost files of a domain's zone that check Cloudflare's client certificate
# Usage: origin_pull_vhosts <domain>
function origin_pull_vhosts() {
    local nginx_dir="${ES_NGINX_DIR:-/etc/nginx}" file
    for file in "${nginx_dir}/sites-enabled/$1.conf" "${nginx_dir}/admin/admin.$1.conf" \
        "${nginx_dir}"/sites-enabled/*."$1".conf "${nginx_dir}"/admin/admin.*."$1".conf; do
        if [[ -f "${file}" ]] && grep -q '^[[:space:]]*ssl_client_certificate[[:space:]]' "${file}"; then
            printf '%s\n' "${file}"
        fi
    done
}

# The CA file a domain's vhosts name in its current phase
# Usage: origin_pull_trust_file <domain>
function origin_pull_trust_file() {
    case "$(origin_pull_get "$1" PHASE)" in
        transition | disabling) printf '%s/origin-pull-transition.pem\n' "$(origin_pull_ssl_dir "$1")" ;;
        enforced) printf '%s/origin-pull-ca.pem\n' "$(origin_pull_ssl_dir "$1")" ;;
        *) origin_pull_shared_ca ;;
    esac
}

# Point every vhost of the zone at a CA file, test, and reload Nginx. When nginx -t fails, the
# vhosts are put back and Nginx keeps running as it was.
# Usage: origin_pull_set_trust <domain> <CA file>
function origin_pull_set_trust() {
    local domain="$1" ca="$2" backup file files=()
    mapfile -t files < <(origin_pull_vhosts "${domain}")
    if [[ "${#files[@]}" -eq 0 ]]; then
        echo "Error: ${domain} has no vhost that checks Cloudflare's certificate." >&2
        return 1
    fi
    backup="$(mktemp -d)" || return 1
    for file in "${files[@]}"; do
        cp -p "${file}" "${backup}/${file//\//_}"
        sed -i "s|^\([[:space:]]*\)ssl_client_certificate[[:space:]].*;|\1ssl_client_certificate ${ca};|" "${file}"
    done
    if nginx -t > /dev/null 2>&1 && { ! systemctl is-active --quiet nginx || systemctl reload nginx; }; then
        rm -rf "${backup}"
        return 0
    fi
    for file in "${files[@]}"; do
        cp -p "${backup}/${file//\//_}" "${file}"
    done
    rm -rf "${backup}"
    if nginx -t > /dev/null 2>&1 && systemctl is-active --quiet nginx; then
        systemctl reload nginx
    fi
    echo "Error: nginx -t failed with ${ca}; the vhosts of ${domain} are back as they were. Check with: nginx -t" >&2
    return 1
}

# For a vhost written from the template (a staging copy): name the CA file its domain uses now.
# Nothing to do when the domain uses Cloudflare's shared certificate. The caller reloads Nginx.
# Usage: origin_pull_apply_to_vhost <domain> <vhost file>
function origin_pull_apply_to_vhost() {
    [[ -n "$(origin_pull_get "$1" PHASE)" ]] || return 0
    sed -i "s|^\([[:space:]]*\)ssl_client_certificate[[:space:]].*;|\1ssl_client_certificate $(origin_pull_trust_file "$1");|" "$2"
}

# True when requests to the domain through Cloudflare are answered: the origin answers 400 when
# it refuses the client certificate Cloudflare presents
# Usage: origin_pull_live_check <domain>
function origin_pull_live_check() {
    local i code
    for i in 1 2 3 4 5; do
        code="$(origin_pull_site_code "$1")"
        if [[ "${code}" == 400 || "${code}" == 000 ]]; then
            echo "  request ${i} through Cloudflare: HTTP ${code}" >&2
            return 1
        fi
        sleep 2
    done
}

# One request to the domain through Cloudflare; prints the HTTP status (000: no answer)
# Usage: origin_pull_site_code <domain>
function origin_pull_site_code() {
    curl -s -o /dev/null --max-time 20 -w '%{http_code}' "https://$1/?es-origin-pull-check=${RANDOM}${RANDOM}"
}

# True when 3 requests in a row through Cloudflare are answered, within a minute: used while
# Cloudflare switches back to its shared certificate, when some requests can still be refused
# Usage: origin_pull_answers <domain>
function origin_pull_answers() {
    local i code streak=0
    for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
        code="$(origin_pull_site_code "$1")"
        if [[ "${code}" == 400 || "${code}" == 000 ]]; then streak=0; else streak=$((streak + 1)); fi
        [[ "${streak}" -ge 3 ]] && return 0
        sleep 5
    done
    return 1
}

# The menu's check: 3 requests through Cloudflare, described in one line. Returns 0 when the site
# answers, 1 when Cloudflare's requests are refused (HTTP 400: no client certificate the site
# accepts), 2 when no request completed from this server.
# Usage: origin_pull_site_check <domain>
function origin_pull_site_check() {
    local i code refused=0 none=0 answered=""
    for i in 1 2 3; do
        code="$(origin_pull_site_code "$1")"
        case "${code}" in
            400) refused=$((refused + 1)) ;;
            000) none=$((none + 1)) ;;
            *) answered="${code}" ;;
        esac
    done
    if [[ "${refused}" -gt 0 ]]; then
        echo "REFUSED: ${refused} of 3 requests through Cloudflare got HTTP 400 (Cloudflare presents no client certificate the site accepts)"
        return 1
    fi
    if [[ -z "${answered}" ]]; then
        echo "no answer: none of 3 requests through Cloudflare completed from this server"
        return 2
    fi
    echo "the site answers through Cloudflare (HTTP ${answered})"
}


# ----------------------------------------------------------------
# Cloudflare

# The IDs of the zone's zone-level client certificates, one per line. Returns 1 when Cloudflare
# did not answer.
# Usage: origin_pull_zone_certs <zone ID>
function origin_pull_zone_certs() {
    local answer
    answer="$(cf_request GET "/zones/$1/origin_tls_client_auth")"
    cf_succeeded "${answer}" || return 1
    jq -r '.result[]?.id // empty' <<< "${answer}"
}

# Upload a client certificate and its key to the zone and print the certificate's ID. The key
# goes in a file, not on curl's command line, which every user can read.
# Usage: origin_pull_upload <zone ID> <certificate> <key>
function origin_pull_upload() {
    local body answer id
    body="$(umask 077; mktemp)" || return 1
    if ! jq -n --rawfile c "$2" --rawfile k "$3" '{certificate: $c, private_key: $k}' > "${body}"; then
        rm -f "${body}"
        return 1
    fi
    answer="$(cloudflare_curl -s --max-time 60 -X POST "${CF_API_BASE}/zones/$1/origin_tls_client_auth" \
        -H "Content-Type: application/json" --data-binary "@${body}")"
    rm -f "${body}"
    id="$(jq -r 'select(.success == true) | .result.id // empty' <<< "${answer}" 2> /dev/null)"
    if [[ -z "${id}" ]]; then
        echo "Error: Cloudflare did not accept the certificate: $(cf_error_message "${answer}")" >&2
        return 1
    fi
    printf '%s\n' "${id}"
}

# Make a client certificate signed by the domain's CA and upload it to the zone. Prints
# "<certificate ID> <expiry date>". The client key is not kept.
# Usage: origin_pull_new_client <domain> <zone ID>
function origin_pull_new_client() {
    local domain="$1" zone="$2" work expires id
    origin_pull_find_openssl || { echo "Error: no OpenSSL on this server can make ML-DSA keys (it needs OpenSSL 3.5 or later)." >&2; return 1; }
    work="$(mktemp -d "$(origin_pull_dir "${domain}")/new.XXXXXX")" || return 1
    if ! origin_pull_make_client "${domain}" "${work}"; then
        rm -rf "${work}"
        echo "Error: making the client certificate for ${domain} failed ($(origin_pull_dir "${domain}")/openssl.log)." >&2
        return 1
    fi
    expires="$(origin_pull_cert_expiry "${work}/client.crt")"
    id="$(origin_pull_upload "${zone}" "${work}/client.crt" "${work}/client.key")"
    rm -rf "${work}"
    [[ -n "${id}" ]] || return 1
    printf '%s %s\n' "${id}" "${expires}"
}

# Delete a zone-level client certificate
# Usage: origin_pull_delete_cert <zone ID> <certificate ID>
function origin_pull_delete_cert() {
    cf_succeeded "$(cf_request DELETE "/zones/$1/origin_tls_client_auth/$2")"
}

# Zone-level AOP on, and the account-wide AOP setting (tls_client_auth) off and on again. Retries
# the switch back on, since the zone would otherwise stay without any client certificate.
# Usage: origin_pull_toggle_aop <zone ID>
function origin_pull_toggle_aop() {
    local zone="$1" try
    cf_succeeded "$(cf_request PUT "/zones/${zone}/origin_tls_client_auth/settings" '{"enabled": true}')" || return 1
    cf_succeeded "$(cf_request PATCH "/zones/${zone}/settings/tls_client_auth" '{"value":"off"}')" || return 1
    for try in 1 2 3; do
        sleep "${ORIGIN_PULL_TOGGLE_SECONDS:-5}"
        cf_succeeded "$(cf_request PATCH "/zones/${zone}/settings/tls_client_auth" '{"value":"on"}')" && return 0
        echo "Warning: switching Authenticated Origin Pulls back on failed (try ${try} of 3)." >&2
    done
    return 1
}

# Make Cloudflare present its shared certificate again, after the zone's own was deleted. Found on
# a real zone: once its own certificate is deleted, Cloudflare presents no client certificate at
# all until the account-wide AOP setting is switched off and on again, and only once Cloudflare
# has finished deleting the certificate: switched a second after the delete, nothing changed.
# Zone-level AOP must stay on: switched with it off, the shared certificate came back for 13
# minutes and was then gone again; with it on, it stayed (8 hours and counting). So each try waits
# first (ORIGIN_PULL_RESTORE_WAITS, or the waits given) and then calls origin_pull_toggle_aop. With
# a domain given, the switch is repeated until requests to it through Cloudflare are answered.
# Without one (a site not reachable yet, or removed), it is made after every wait, so the last one
# comes late enough; switching again once Cloudflare presents the shared certificate does no harm.
# Usage: origin_pull_restore_shared <zone ID> [domain] [waits]
function origin_pull_restore_shared() {
    local zone="$1" domain="${2:-}" waits="${3:-${ORIGIN_PULL_RESTORE_WAITS}}" wait try=0 tries switched=0
    tries="$(wc -w <<< "${waits}" | tr -d ' ')"
    for wait in ${waits}; do
        try=$((try + 1))
        if [[ "${wait}" -gt 0 ]]; then
            echo "  Waiting ${wait} seconds for Cloudflare to finish deleting the certificate..."
            sleep "${wait}"
        fi
        echo "  Switching Authenticated Origin Pulls off and on in Cloudflare (try ${try} of ${tries})..."
        if ! origin_pull_toggle_aop "${zone}"; then
            echo "  Cloudflare did not take the switch."
            switched=0
            continue
        fi
        switched=1
        [[ -z "${domain}" ]] && continue
        echo "  Checking ${domain} through Cloudflare (up to a minute)..."
        if origin_pull_answers "${domain}"; then
            echo "  The site answers through Cloudflare."
            return 0
        fi
        echo "  The site still refuses Cloudflare's requests (HTTP 400: no client certificate)."
    done
    [[ -z "${domain}" && "${switched}" -eq 1 ]]
}

# A domain whose certificate is gone from its zone: switch Cloudflare back to the shared
# certificate, or note that it still has to be done (the daily maintenance retries)
# Usage: origin_pull_after_delete <domain> <zone ID>
function origin_pull_after_delete() {
    if origin_pull_restore_shared "$2" "$1"; then
        origin_pull_set "$1" RESTORE_PENDING
        origin_pull_start_watch "$1"
        return 0
    fi
    origin_pull_set "$1" RESTORE_PENDING 1
    echo "Error: Cloudflare presents no client certificate to $1 until Authenticated Origin Pulls is switched off and on again (SSL/TLS >> Origin Server in Cloudflare); the daily maintenance tries again." >&2
    return 1
}


# ----------------------------------------------------------------
# The background watch after a switch back

# Watch a domain that is switching back: a request through Cloudflare every minute for 30
# minutes (ORIGIN_PULL_WATCH_CHECKS, ORIGIN_PULL_WATCH_SECONDS). Two refused requests in a row
# (HTTP 400) mean Cloudflare presents no client certificate again, so Authenticated Origin Pulls
# is switched off and on, at most 5 times. Each check goes in the domain's log
# (/var/log/EngineScript/origin-pull-<domain>.log), and the outcome in WATCH_RESULT. The watch
# stops early when the domain leaves the disabling phase.
# Usage: origin_pull_watch <domain>
function origin_pull_watch() {
    local domain="$1" zone log i code streak=0 refusals=0 toggles=0 result
    zone="$(origin_pull_get "${domain}" ZONE_ID)"
    log="$(origin_pull_log "${domain}")"
    mkdir -p "$(dirname "${log}")" || return 1
    origin_pull_watch_log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "${log}"; }
    origin_pull_watch_log "Watch started: ${ORIGIN_PULL_WATCH_CHECKS} checks through Cloudflare, ${ORIGIN_PULL_WATCH_SECONDS} seconds apart."
    for ((i = 1; i <= ORIGIN_PULL_WATCH_CHECKS; i++)); do
        sleep "${ORIGIN_PULL_WATCH_SECONDS}"
        if [[ "$(origin_pull_get "${domain}" PHASE)" != "disabling" ]]; then
            origin_pull_watch_log "Stopped: ${domain} is no longer switching back."
            return 0
        fi
        code="$(origin_pull_site_code "${domain}")"
        origin_pull_watch_log "Check ${i}: HTTP ${code}"
        if [[ "${code}" == 400 ]]; then
            streak=$((streak + 1))
            refusals=$((refusals + 1))
        else
            streak=0
        fi
        [[ "${streak}" -ge 2 ]] || continue
        streak=0
        if [[ "${toggles}" -ge "${ORIGIN_PULL_WATCH_TOGGLES}" ]]; then
            origin_pull_watch_log "Still refused after ${toggles} switches; the daily maintenance tries again."
            break
        fi
        toggles=$((toggles + 1))
        origin_pull_watch_log "Refused twice in a row: switching Authenticated Origin Pulls off and on (${toggles} of ${ORIGIN_PULL_WATCH_TOGGLES})."
        origin_pull_toggle_aop "${zone}" >> "${log}" 2>&1 || origin_pull_watch_log "Cloudflare did not take the switch."
    done
    if [[ "${code:-}" == 400 ]]; then
        origin_pull_set "${domain}" RESTORE_PENDING 1
        result="the site was still refused at the end (${refusals} refused checks, ${toggles} switches); the daily maintenance tries again"
    elif [[ "${refusals}" -gt 0 ]]; then
        origin_pull_set "${domain}" RESTORE_PENDING
        result="${refusals} refused checks; answered again after ${toggles} switch(es) of Authenticated Origin Pulls"
    else
        result="no refused checks"
    fi
    origin_pull_set "${domain}" WATCH_RESULT "${result}"
    origin_pull_watch_log "Watch finished: ${result}."
}

# Start origin_pull_watch in the background, as a systemd unit of its own so it keeps running
# after the menu closes or the SSH session ends. A watch already running for the domain is
# replaced.
# Usage: origin_pull_start_watch <domain>
function origin_pull_start_watch() {
    local domain="$1" unit="es-origin-pull-watch-$1"
    # shellcheck disable=SC2016 # expanded by the background shell, which gets the domain as $1
    local cmd='source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-env.sh > /dev/null 2>&1 && origin_pull_watch "$1"'
    origin_pull_set "${domain}" WATCH_UNTIL "$(( $(origin_pull_now) + ORIGIN_PULL_WATCH_CHECKS * ORIGIN_PULL_WATCH_SECONDS ))"
    origin_pull_set "${domain}" WATCH_RESULT running
    if command -v systemd-run > /dev/null 2>&1; then
        systemctl stop "${unit}.service" > /dev/null 2>&1
        systemd-run --quiet --collect --unit "${unit}" bash -c "${cmd}" _ "${domain}" && return 0
    fi
    setsid bash -c "${cmd}" _ "${domain}" > /dev/null 2>&1 < /dev/null &
}

# The watch, in one line for the menu (nothing when the domain has none)
# Usage: origin_pull_watch_status <domain>
function origin_pull_watch_status() {
    local until result
    until="$(origin_pull_get "$1" WATCH_UNTIL)"
    result="$(origin_pull_get "$1" WATCH_RESULT)"
    [[ -n "${until}" ]] || return 0
    if [[ "${result}" == "running" && "${until}" -gt "$(origin_pull_now)" ]]; then
        echo "running until $(date -d "@${until}" '+%H:%M' 2> /dev/null), checking the site every minute ($(origin_pull_log "$1"))"
    elif [[ "${result}" == "running" ]]; then
        echo "stopped before it finished (was the server restarted?) ($(origin_pull_log "$1"))"
    else
        echo "finished at $(date -d "@${until}" '+%H:%M' 2> /dev/null): ${result} ($(origin_pull_log "$1"))"
    fi
}

# The menu's retry when Cloudflare's requests are refused, for a domain switching back or one on
# Cloudflare's shared certificate (a zone left presenting no client certificate): Authenticated
# Origin Pulls off and on now, checked through Cloudflare, retried with waits. A domain switching
# back then gets the background watch.
# Usage: origin_pull_retry_shared <domain>
function origin_pull_retry_shared() {
    local domain="$1" phase zone
    phase="$(origin_pull_get "${domain}" PHASE)"
    case "${phase}" in
        "" | disabling) ;;
        *) echo "✗ NOT RETRIED: ${domain} uses its own certificate; switch it back first."; return 1 ;;
    esac
    cf_enabled || { echo "✗ NOT RETRIED: the options file has no Cloudflare email and Global API key."; return 1; }
    if [[ -z "${phase}" ]]; then
        zone="$(cf_zone_id "${domain}")"
        [[ -n "${zone}" ]] || { echo "✗ NOT RETRIED: no active Cloudflare zone named ${domain} for these credentials."; return 1; }
        if origin_pull_restore_shared "${zone}" "${domain}" "${ORIGIN_PULL_RETRY_WAITS}"; then
            echo ""
            echo "✓ CLOUDFLARE PRESENTS ITS SHARED CERTIFICATE AGAIN: ${domain} answers through Cloudflare."
            return 0
        fi
        echo ""
        echo "✗ STILL REFUSED: Cloudflare presents no client certificate to ${domain} after $(wc -w <<< "${ORIGIN_PULL_RETRY_WAITS}" | tr -d ' ') tries."
        echo "  In Cloudflare, check SSL/TLS >> Origin Server >> Authenticated Origin Pulls, and any"
        echo "  zone-level certificate listed there."
        return 1
    fi
    zone="$(origin_pull_get "${domain}" ZONE_ID)"
    if origin_pull_restore_shared "${zone}" "${domain}" "${ORIGIN_PULL_RETRY_WAITS}"; then
        origin_pull_set "${domain}" RESTORE_PENDING
        origin_pull_start_watch "${domain}"
        echo ""
        echo "✓ CLOUDFLARE PRESENTS ITS SHARED CERTIFICATE AGAIN: ${domain} answers through Cloudflare."
        echo "  Background check: $(origin_pull_watch_status "${domain}")"
        return 0
    fi
    origin_pull_set "${domain}" RESTORE_PENDING 1
    origin_pull_start_watch "${domain}"
    echo ""
    echo "✗ STILL REFUSED: Cloudflare presents no client certificate to ${domain} after $(wc -w <<< "${ORIGIN_PULL_RETRY_WAITS}" | tr -d ' ') tries."
    echo "  The background check keeps switching Authenticated Origin Pulls off and on while the site is"
    echo "  refused, and the daily maintenance tries again. In Cloudflare, the same switch is"
    echo "  SSL/TLS >> Origin Server >> Authenticated Origin Pulls (off, then on)."
    echo "  Background check: $(origin_pull_watch_status "${domain}")"
    return 1
}


# ----------------------------------------------------------------
# Switching on and off (Domain Configuration Tools)

# Switch the domain to its own ML-DSA-44 client certificate (the transition phase), ending with a
# line that says whether it did
# Usage: origin_pull_enable <domain>
function origin_pull_enable() {
    if [[ -n "$(origin_pull_get "$1" PHASE)" ]]; then
        echo "✗ NOT SWITCHED: $1 already uses its own origin certificate ($(origin_pull_status "$1"))."
        return 1
    fi
    origin_pull_switch_on "$1" && return 0
    echo ""
    echo "✗ NOT SWITCHED: $1 still uses Cloudflare's shared certificate; nothing was changed."
    return 1
}

# The steps of origin_pull_enable. Every failure leaves the domain as it was.
# Usage: origin_pull_switch_on <domain>
function origin_pull_switch_on() {
    local domain="$1" dir ssl_dir zone existing new id expires answer
    dir="$(origin_pull_dir "${domain}")"
    ssl_dir="$(origin_pull_ssl_dir "${domain}")"
    cf_enabled || { echo "Error: the options file has no Cloudflare email and Global API key." >&2; return 1; }
    origin_pull_nginx_supported || { echo "Error: Nginx must be built with OpenSSL 3.5 or later to check an ML-DSA certificate. Update Nginx first." >&2; return 1; }
    origin_pull_find_openssl || { echo "Error: no OpenSSL on this server can make ML-DSA keys (it needs OpenSSL 3.5 or later)." >&2; return 1; }
    [[ -f "$(origin_pull_shared_ca)" ]] || { echo "Error: $(origin_pull_shared_ca) is missing." >&2; return 1; }
    [[ -d "${ssl_dir}" && -n "$(origin_pull_vhosts "${domain}")" ]] || { echo "Error: ${domain} has no vhost or SSL folder on this server." >&2; return 1; }
    zone="$(cf_zone_id "${domain}")"
    [[ -n "${zone}" ]] || { echo "Error: no active Cloudflare zone named ${domain} for these credentials." >&2; return 1; }
    if ! existing="$(origin_pull_zone_certs "${zone}")"; then
        echo "Error: Cloudflare did not answer; nothing was changed." >&2
        return 1
    fi
    if [[ -n "${existing}" ]]; then
        echo "Error: the ${domain} zone already has a zone-level client certificate. Remove it in Cloudflare (SSL/TLS >> Origin Server) first; nothing was changed." >&2
        return 1
    fi

    echo "Making the CA and client certificate for ${domain} (ML-DSA-44)..."
    origin_pull_make_ca "${domain}" || { echo "Error: making the CA failed (${dir}/openssl.log)." >&2; return 1; }
    cp -f "${dir}/ca.crt" "${ssl_dir}/origin-pull-ca.pem"
    cat "${dir}/ca.crt" "$(origin_pull_shared_ca)" > "${ssl_dir}/origin-pull-transition.pem"
    chmod 644 "${ssl_dir}/origin-pull-ca.pem" "${ssl_dir}/origin-pull-transition.pem"

    echo "Nginx: trusting both the domain's CA and Cloudflare's shared CA while Cloudflare switches..."
    origin_pull_set_trust "${domain}" "${ssl_dir}/origin-pull-transition.pem" || return 1
    echo "Uploading the client certificate to the ${domain} zone..."
    new="$(origin_pull_new_client "${domain}" "${zone}")"
    if [[ -z "${new}" ]]; then
        origin_pull_set_trust "${domain}" "$(origin_pull_shared_ca)"
        echo "Nginx is back as it was." >&2
        return 1
    fi
    id="${new% *}"
    expires="${new#* }"
    origin_pull_set "${domain}" PHASE transition
    origin_pull_set "${domain}" SINCE "$(origin_pull_now)"
    origin_pull_set "${domain}" ZONE_ID "${zone}"
    origin_pull_set "${domain}" CERT_ID "${id}"
    origin_pull_set "${domain}" CERT_EXPIRES "${expires}"
    answer="$(cf_request GET "/zones/${zone}/origin_tls_client_auth/settings")"
    if ! grep -Eq '"enabled"[[:space:]]*:[[:space:]]*true' <<< "${answer}"; then
        cf_succeeded "$(cf_request PUT "/zones/${zone}/origin_tls_client_auth/settings" '{"enabled": true}')" \
            || echo "Warning: zone-level Authenticated Origin Pulls could not be switched on; turn it on in Cloudflare (SSL/TLS >> Origin Server)." >&2
    fi
    echo ""
    echo "✓ SWITCHED TO THE SITE'S OWN CERTIFICATE: ${domain}'s Cloudflare zone now presents its own"
    echo "  ML-DSA-44 client certificate (expires ${expires})."
    echo "  Cloudflare rolls it out over about 5 minutes. Nginx accepts both certificates until the daily"
    echo "  maintenance after $(origin_pull_until "${domain}"), then only ${domain}'s own."
}

# Switch the domain back to Cloudflare's shared certificate (the disabling phase)
# Usage: origin_pull_disable <domain>
function origin_pull_disable() {
    local domain="$1" phase zone id
    phase="$(origin_pull_get "${domain}" PHASE)"
    case "${phase}" in
        "") echo "✗ NOT SWITCHED BACK: ${domain} already uses Cloudflare's shared certificate."; return 1 ;;
        disabling) echo "✗ NOT SWITCHED BACK: ${domain} is already switching back ($(origin_pull_status "${domain}"))."; return 1 ;;
    esac
    cf_enabled || { echo "✗ NOT SWITCHED BACK: the options file has no Cloudflare email and Global API key; nothing was changed."; return 1; }
    zone="$(origin_pull_get "${domain}" ZONE_ID)"
    echo "Nginx: accepting both certificates while Cloudflare switches back..."
    if ! origin_pull_set_trust "${domain}" "$(origin_pull_ssl_dir "${domain}")/origin-pull-transition.pem"; then
        echo "✗ NOT SWITCHED BACK: ${domain} still uses its own certificate; nothing was changed."
        return 1
    fi
    echo "Deleting ${domain}'s certificate from its Cloudflare zone..."
    for id in $(origin_pull_get "${domain}" CERT_ID) $(origin_pull_get "${domain}" OLD_CERT_ID); do
        if ! origin_pull_delete_cert "${zone}" "${id}"; then
            origin_pull_set_trust "${domain}" "$(origin_pull_trust_file "${domain}")"
            echo ""
            echo "✗ NOT SWITCHED BACK: Cloudflare did not delete the certificate (${id}). ${domain} still uses"
            echo "  its own certificate; nothing was changed. Try again later."
            return 1
        fi
    done
    origin_pull_set "${domain}" CERT_ID
    origin_pull_set "${domain}" OLD_CERT_ID
    origin_pull_set "${domain}" PHASE disabling
    origin_pull_set "${domain}" SINCE "$(origin_pull_now)"
    echo "Switching Cloudflare back to its shared certificate. Until it has, usually within one to two"
    echo "minutes, Cloudflare presents no client certificate and ${domain} refuses its requests (HTTP 400)."
    if origin_pull_restore_shared "${zone}" "${domain}"; then
        origin_pull_start_watch "${domain}"
        echo ""
        echo "✓ SWITCHED BACK TO CLOUDFLARE'S SHARED CERTIFICATE: ${domain}'s own certificate is deleted from"
        echo "  Cloudflare, and the site answers through Cloudflare."
        echo "  Background check: $(origin_pull_watch_status "${domain}")."
        echo "  It switches Authenticated Origin Pulls off and on again if the site is refused."
        echo "  Nginx accepts both certificates until the daily maintenance after $(origin_pull_until "${domain}"), then only"
        echo "  Cloudflare's shared one."
        return 0
    fi
    echo "Cloudflare did not switch back to its shared certificate: uploading ${domain}'s own certificate again..."
    if origin_pull_reupload "${domain}" "${zone}"; then
        echo ""
        echo "✗ NOT SWITCHED BACK: Cloudflare presented no client certificate after $(wc -w <<< "${ORIGIN_PULL_RESTORE_WAITS}" | tr -d ' ') tries, so switching"
        echo "  back did not take. ${domain} uses its own certificate again; the site answers once Cloudflare"
        echo "  rolls it out (about 5 minutes). Try switching back later."
        return 1
    fi
    origin_pull_set "${domain}" RESTORE_PENDING 1
    origin_pull_start_watch "${domain}"
    echo ""
    echo "✗ NOT SWITCHED BACK, AND THE SITE IS REFUSED: Cloudflare presents no client certificate to ${domain},"
    echo "  and uploading the site's own certificate again failed too."
    echo "  The background check keeps switching Authenticated Origin Pulls off and on while the site is"
    echo "  refused, and the daily maintenance tries again. In Cloudflare, the same switch is"
    echo "  SSL/TLS >> Origin Server >> Authenticated Origin Pulls (off, then on)."
    echo "  Background check: $(origin_pull_watch_status "${domain}")"
    return 1
}

# The way back when Cloudflare does not switch to its shared certificate: a new client certificate
# signed by the domain's CA, uploaded with zone-level AOP on, and the domain in transition again.
# The vhosts trust both CAs, so the site answers once Cloudflare rolls it out.
# Usage: origin_pull_reupload <domain> <zone ID>
function origin_pull_reupload() {
    local domain="$1" zone="$2" new
    new="$(origin_pull_new_client "${domain}" "${zone}")"
    [[ -n "${new}" ]] || return 1
    origin_pull_set "${domain}" PHASE transition
    origin_pull_set "${domain}" SINCE "$(origin_pull_now)"
    origin_pull_set "${domain}" CERT_ID "${new% *}"
    origin_pull_set "${domain}" CERT_EXPIRES "${new#* }"
    origin_pull_set "${domain}" RESTORE_PENDING
    if ! cf_succeeded "$(cf_request PATCH "/zones/${zone}/settings/tls_client_auth" '{"value":"on"}')" \
        || ! cf_succeeded "$(cf_request PUT "/zones/${zone}/origin_tls_client_auth/settings" '{"enabled": true}')"; then
        echo "Warning: Authenticated Origin Pulls could not be switched on; turn it on in Cloudflare (SSL/TLS >> Origin Server)." >&2
    fi
    return 0
}

# When the current phase's 24 hours end (YYYY-MM-DD HH:MM)
# Usage: origin_pull_until <domain>
function origin_pull_until() {
    local since
    since="$(origin_pull_get "$1" SINCE)"
    date -d "@$(( ${since:-0} + ORIGIN_PULL_WAIT_SECONDS ))" '+%Y-%m-%d %H:%M' 2> /dev/null
}

# Which daily maintenance acts next: "the daily maintenance after <time>", or once the 24 hours
# are over, "the next daily maintenance (the 24 hours ended <time>)"
# Usage: origin_pull_when <domain>
function origin_pull_when() {
    local since
    since="$(origin_pull_get "$1" SINCE)"
    if [[ "$(origin_pull_now)" -lt "$(( ${since:-0} + ORIGIN_PULL_WAIT_SECONDS ))" ]]; then
        echo "the daily maintenance after $(origin_pull_until "$1")"
    else
        echo "the next daily maintenance (the 24 hours ended $(origin_pull_until "$1"))"
    fi
}

# A domain's status in one line (es.debug)
# Usage: origin_pull_status <domain>
function origin_pull_status() {
    case "$(origin_pull_get "$1" PHASE)" in
        transition) echo "own ML-DSA-44 certificate, rolling out: both certificates accepted until the daily maintenance after $(origin_pull_until "$1")" ;;
        enforced) echo "own ML-DSA-44 certificate only (client certificate expires $(origin_pull_get "$1" CERT_EXPIRES))" ;;
        disabling)
            if [[ -n "$(origin_pull_get "$1" RESTORE_PENDING)" ]]; then
                echo "switching back, but Cloudflare presents no client certificate yet: the daily maintenance retries (or switch Authenticated Origin Pulls off and on in Cloudflare)"
            else
                echo "switching back to Cloudflare's shared certificate: both certificates accepted until the daily maintenance after $(origin_pull_until "$1")"
            fi
            ;;
        *) echo "Cloudflare's shared certificate" ;;
    esac
}

# The menu's view of a domain: where it stands, a check through Cloudflare, the background watch,
# and what happens next. Sets ORIGIN_PULL_REFUSED=1 when Cloudflare's requests are refused.
# Usage: origin_pull_report <domain>
function origin_pull_report() {
    local domain="$1" phase since now check rc=0 watch next=""
    phase="$(origin_pull_get "${domain}" PHASE)"
    since="$(origin_pull_get "${domain}" SINCE)"
    case "${phase}" in
        transition)
            now="the site's own ML-DSA-44 certificate, rolling out (switched on $(date -d "@${since:-0}" '+%Y-%m-%d %H:%M' 2> /dev/null))"
            next="$(origin_pull_when "${domain}") makes Nginx accept only the site's own certificate"
            ;;
        enforced)
            now="the site's own ML-DSA-44 certificate, enforced (client certificate expires $(origin_pull_get "${domain}" CERT_EXPIRES))"
            next="the daily maintenance renews the client certificate 60 days before it expires"
            ;;
        disabling)
            now="switching back to Cloudflare's shared certificate (started $(date -d "@${since:-0}" '+%Y-%m-%d %H:%M' 2> /dev/null))"
            if [[ -n "$(origin_pull_get "${domain}" RESTORE_PENDING)" ]]; then
                next="Cloudflare presented no client certificate at the last try; the daily maintenance switches Authenticated Origin Pulls off and on again"
            else
                next="$(origin_pull_when "${domain}") makes Nginx accept only Cloudflare's shared certificate"
            fi
            ;;
        *) now="Cloudflare's shared certificate (the same one for every Cloudflare customer)" ;;
    esac
    # shellcheck disable=SC2034 # read by the Domain Configuration Tools menu
    ORIGIN_PULL_REFUSED=0
    check="$(origin_pull_site_check "${domain}")" || rc=$?
    # shellcheck disable=SC2034
    [[ "${rc}" -eq 1 ]] && ORIGIN_PULL_REFUSED=1
    printf '  %-8s%s\n' "Now:" "${now}" "Check:" "${check}"
    if [[ "${phase}" == "disabling" ]]; then
        watch="$(origin_pull_watch_status "${domain}")"
        [[ -n "${watch}" ]] && printf '  %-8s%s\n' "Watch:" "${watch}"
    fi
    [[ -n "${next}" ]] && printf '  %-8s%s\n' "Next:" "${next}"
    return 0
}


# ----------------------------------------------------------------
# The daily maintenance (functions/cron/origin-pull-check.sh)

# A domain in transition for 24 hours: once Cloudflare reports the certificate active, the vhosts
# trust only the domain's CA, if the site still answers through Cloudflare
function origin_pull_enforce() {
    local domain="$1" zone id status
    zone="$(origin_pull_get "${domain}" ZONE_ID)"
    id="$(origin_pull_get "${domain}" CERT_ID)"
    status="$(cf_field "$(cf_request GET "/zones/${zone}/origin_tls_client_auth/${id}")" status)"
    if [[ "${status}" != "active" ]]; then
        echo "${domain}: Cloudflare reports the certificate as '${status:-no answer}'; trying again tomorrow."
        return 0
    fi
    origin_pull_set_trust "${domain}" "$(origin_pull_ssl_dir "${domain}")/origin-pull-ca.pem" || return 1
    if ! origin_pull_live_check "${domain}"; then
        origin_pull_set_trust "${domain}" "$(origin_pull_ssl_dir "${domain}")/origin-pull-transition.pem"
        echo "Error: ${domain} did not answer through Cloudflare with only its own CA trusted; both are trusted again. Trying again tomorrow." >&2
        return 1
    fi
    origin_pull_set "${domain}" PHASE enforced
    origin_pull_set "${domain}" SINCE "$(origin_pull_now)"
    echo "${domain}: Nginx now accepts only the domain's own certificate."
}

# An enforced domain: if its certificate is gone from the zone (deleted in the dashboard),
# Cloudflare presents the shared one again, so the vhosts trust both and the domain switches
# back. Otherwise the client certificate is renewed when it expires within 60 days.
function origin_pull_check_enforced() {
    local domain="$1" zone id certs expires left new old
    zone="$(origin_pull_get "${domain}" ZONE_ID)"
    id="$(origin_pull_get "${domain}" CERT_ID)"
    certs="$(origin_pull_zone_certs "${zone}")" || { echo "${domain}: no answer from Cloudflare; checking again tomorrow."; return 0; }
    old="$(origin_pull_get "${domain}" OLD_CERT_ID)"
    if [[ -n "${old}" ]] && origin_pull_delete_cert "${zone}" "${old}"; then
        origin_pull_set "${domain}" OLD_CERT_ID
    fi
    if ! grep -qx "${id}" <<< "${certs}"; then
        origin_pull_set_trust "${domain}" "$(origin_pull_ssl_dir "${domain}")/origin-pull-transition.pem" || return 1
        origin_pull_set "${domain}" CERT_ID
        origin_pull_set "${domain}" PHASE disabling
        origin_pull_set "${domain}" SINCE "$(origin_pull_now)"
        echo "Warning: ${domain}'s certificate is no longer in its Cloudflare zone, so Cloudflare presents no client certificate: switching it back to the shared one, which Nginx accepts again. Switch ${domain} on again in Domain Configuration Tools." >&2
        origin_pull_after_delete "${domain}" "${zone}"
        return 1
    fi
    expires="$(origin_pull_get "${domain}" CERT_EXPIRES)"
    left=$(( ($(date -u -d "${expires:-1970-01-01}" +%s) - $(origin_pull_now)) / 86400 ))
    [[ "${left}" -lt "${ORIGIN_PULL_RENEW_DAYS}" ]] || return 0
    echo "${domain}: the client certificate expires in ${left} days; renewing it..."
    new="$(origin_pull_new_client "${domain}" "${zone}")"
    [[ -n "${new}" ]] || return 1
    expires="${new#* }"
    # Both certificates are signed by the domain's CA, so Nginx accepts either while Cloudflare
    # switches; the old one is deleted now, or tomorrow if Cloudflare does not answer
    origin_pull_set "${domain}" CERT_ID "${new% *}"
    origin_pull_set "${domain}" CERT_EXPIRES "${expires}"
    if ! origin_pull_delete_cert "${zone}" "${id}"; then
        origin_pull_set "${domain}" OLD_CERT_ID "${id}"
    fi
    echo "${domain}: new client certificate uploaded (expires ${expires})."
}

# A domain switching back for 24 hours: the vhosts trust only Cloudflare's shared CA, and the
# domain's files are removed
function origin_pull_finish_disable() {
    local domain="$1" ssl_dir
    ssl_dir="$(origin_pull_ssl_dir "${domain}")"
    origin_pull_set_trust "${domain}" "$(origin_pull_shared_ca)" || return 1
    rm -f "${ssl_dir}/origin-pull-ca.pem" "${ssl_dir}/origin-pull-transition.pem"
    rm -rf "$(origin_pull_dir "${domain}")"
    echo "${domain}: back to Cloudflare's shared certificate."
}

# Every domain with an origin certificate, in its phase. Returns 1 when one failed.
function origin_pull_daily() {
    local base="${ES_ORIGIN_PULL_DIR:-/etc/enginescript/origin-pull}" dir domain phase since now failures=0
    [[ -d "${base}" ]] || return 0
    now="$(origin_pull_now)"
    for dir in "${base}"/*/; do
        [[ -f "${dir}state" ]] || continue
        domain="$(basename "${dir}")"
        phase="$(origin_pull_get "${domain}" PHASE)"
        since="$(origin_pull_get "${domain}" SINCE)"
        if { [[ "${phase}" != "disabling" ]] || [[ -n "$(origin_pull_get "${domain}" RESTORE_PENDING)" ]]; } && ! cf_enabled; then
            echo "${domain}: no Cloudflare credentials in the options file; skipped."
            continue
        fi
        # A switch back to the shared certificate that Cloudflare did not take yet
        if [[ -n "$(origin_pull_get "${domain}" RESTORE_PENDING)" ]]; then
            echo "${domain}: switching Cloudflare back to its shared certificate again..."
            origin_pull_after_delete "${domain}" "$(origin_pull_get "${domain}" ZONE_ID)" || { failures=1; continue; }
            origin_pull_set "${domain}" SINCE "$(origin_pull_now)"
            continue
        fi
        case "${phase}" in
            transition)
                if (( now - ${since:-now} >= ORIGIN_PULL_WAIT_SECONDS )); then
                    origin_pull_enforce "${domain}" || failures=1
                fi
                ;;
            enforced) origin_pull_check_enforced "${domain}" || failures=1 ;;
            disabling)
                (( now - ${since:-now} >= ORIGIN_PULL_WAIT_SECONDS )) || continue
                # Nginx still accepts both certificates, so a refused request means Cloudflare
                # presents none: switch Cloudflare back again, and finish after another 24 hours
                if ! origin_pull_live_check "${domain}"; then
                    echo "${domain}: Cloudflare's requests are refused (no client certificate); switching Authenticated Origin Pulls off and on again before finishing the switch back..."
                    origin_pull_after_delete "${domain}" "$(origin_pull_get "${domain}" ZONE_ID)" || { failures=1; continue; }
                    origin_pull_set "${domain}" SINCE "$(origin_pull_now)"
                    continue
                fi
                origin_pull_finish_disable "${domain}" || failures=1
                ;;
        esac
    done
    return "${failures}"
}


# ----------------------------------------------------------------
# Create, Import, and Remove Domain

# Create and Import Domain: a zone can still hold an EngineScript origin certificate from another
# server (an imported site) or an earlier install. This server's new vhosts trust Cloudflare's
# shared CA, so Cloudflare must present the shared certificate again: EngineScript's certificates
# are deleted from the zone and Cloudflare is switched back (origin_pull_restore_shared). Cloudflare
# machines that still present the old certificate for a few minutes are refused meanwhile. Any
# other zone-level certificate is left alone, with a warning.
# Usage: origin_pull_reset_zone <domain> <zone ID>
function origin_pull_reset_zone() {
    local domain="$1" zone="$2" answer count i id issuer removed=0
    [[ -z "$(origin_pull_get "${domain}" PHASE)" ]] || return 0
    answer="$(cf_request GET "/zones/${zone}/origin_tls_client_auth")"
    cf_succeeded "${answer}" || return 0
    count="$(jq -r '[.result[]?] | length' <<< "${answer}" 2> /dev/null)"
    for ((i = 0; i < ${count:-0}; i++)); do
        id="$(jq -r ".result[${i}].id" <<< "${answer}")"
        issuer="$(jq -r ".result[${i}].issuer // empty" <<< "${answer}")"
        if [[ "${issuer}" == *"${ORIGIN_PULL_CA_NAME}"* ]]; then
            if origin_pull_delete_cert "${zone}" "${id}"; then
                removed=1
                echo "  ✓ Removed an EngineScript origin certificate from another server (${issuer}); switch it on again in Domain Configuration Tools"
            else
                echo "  ✗ Could not remove the EngineScript origin certificate ${id}: until it is gone (SSL/TLS >> Origin Server), Cloudflare's requests may be refused"
            fi
        else
            echo "  ! The zone has another zone-level client certificate (${issuer:-unknown issuer}); this server only accepts Cloudflare's shared one, so remove it in SSL/TLS >> Origin Server"
        fi
    done
    [[ "${removed}" -eq 1 ]] || return 0
    echo "  Switching Cloudflare back to its shared certificate (a few minutes: a switch after each wait)..."
    if origin_pull_restore_shared "${zone}" > /dev/null; then
        echo "  ✓ Cloudflare switched back to its shared certificate (for a few minutes, some requests may still be refused)"
    else
        echo "  ✗ Switching Cloudflare back to its shared certificate failed: switch Authenticated Origin Pulls off and on in SSL/TLS >> Origin Server, or Cloudflare's requests are refused"
    fi
}

# Remove Domain: delete the domain's certificate from its zone, switch the zone back to Cloudflare's
# shared certificate (so a server that adds the domain later is not left without one), and remove
# the domain's files
# Usage: origin_pull_forget <domain>
function origin_pull_forget() {
    local domain="$1" zone id deleted=0
    [[ -n "$(origin_pull_get "${domain}" PHASE)" ]] || return 0
    zone="$(origin_pull_get "${domain}" ZONE_ID)"
    if cf_enabled; then
        for id in $(origin_pull_get "${domain}" CERT_ID) $(origin_pull_get "${domain}" OLD_CERT_ID); do
            if origin_pull_delete_cert "${zone}" "${id}"; then
                deleted=1
            else
                echo "Warning: the origin certificate ${id} could not be deleted from the ${domain} zone; remove it in SSL/TLS >> Origin Server." >&2
            fi
        done
        if [[ "${deleted}" -eq 1 || -n "$(origin_pull_get "${domain}" RESTORE_PENDING)" ]] && ! origin_pull_restore_shared "${zone}"; then
            echo "Warning: the ${domain} zone presents no client certificate until Authenticated Origin Pulls is switched off and on again in SSL/TLS >> Origin Server." >&2
        fi
    fi
    rm -rf "$(origin_pull_dir "${domain}")"
}
