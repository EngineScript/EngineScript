#!/usr/bin/env bash
#----------------------------------------------------------------------------------
# EngineScript - A High-Performance WordPress Server Built on Ubuntu and Cloudflare
#----------------------------------------------------------------------------------
# Website:      https://EngineScript.com
# GitHub:       https://github.com/Enginescript/EngineScript
# License:      GPL v3.0
#----------------------------------------------------------------------------------

# EngineScript settings and shared functions
source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-env.sh || { echo "Error: Failed to source /usr/local/bin/enginescript/scripts/functions/shared/enginescript-env.sh" >&2; exit 1; }


#----------------------------------------------------------------------------------
# Start Main Script

# One certificate's expiry date and the days left
show_certificate() {
  local label="$1" cert="$2" end
  if ! end="$(openssl x509 -enddate -noout -in "${cert}" 2> /dev/null)"; then
    printf '  %-44s no certificate at %s\n' "${label}" "${cert}"
    return
  fi
  end="${end#notAfter=}"
  printf '  %-44s expires %s (%s days)\n' "${label}" "$(date -d "${end}" '+%Y-%m-%d')" \
    "$(( ($(date -d "${end}" +%s) - $(date +%s)) / 86400 ))"
}

# The key of a site's certificate and of the CA that issued it. Chrome stops trusting certificates
# from a CA with a P-256 key on 2027-03-15; the daily maintenance renews such a certificate early.
show_certificate_keys() {
  local keys
  keys="$(site_certificate_keys "$1")" || return 0
  printf '  %-44s %s\n' "" "${keys}"
}

# The certificate of every site, and the Cloudflare certificate that origin pulls are checked with
show_certificates() {
  local SITES=() site
  es_sites
  echo ""
  echo "Site certificates (acme.sh renews them on its own before they expire):"
  [[ "${#SITES[@]}" -eq 0 ]] && echo "  No sites yet."
  for site in "${SITES[@]}"; do
    show_certificate "${site}" "/etc/nginx/ssl/${site}/fullchain.pem"
    show_certificate_keys "/etc/nginx/ssl/${site}"
  done
  echo ""
  show_certificate "Cloudflare origin pull CA" /etc/nginx/ssl/cloudflare/origin-pull-ca.pem
}

# Get a new certificate for one site now, even if the current one is far from expiring.
# --renew reuses what acme.sh saved when the site was created: the domains (site, admin., and *.),
# the CA, the Cloudflare DNS check, the key type, the install paths, and the Nginx reload.
reissue_certificate() {
  local site="$1" end
  if [[ ! -f "/root/.acme.sh/${site}_ecc/${site}.conf" ]]; then
    echo "acme.sh has no certificate for ${site} (/root/.acme.sh/${site}_ecc/), so there is nothing to re-issue."
    return 1
  fi
  echo "Requesting a new certificate for ${site} (this takes a minute or two)..."
  if ! /root/.acme.sh/acme.sh --renew -d "${site}" --ecc --force; then
    echo ""
    echo "The certificate was not re-issued; the current one stays in place. See /root/.acme.sh/acme.sh.log"
    return 1
  fi
  secure_nginx_ssl_directory "/etc/nginx/ssl/${site}"
  end="$(openssl x509 -enddate -noout -in "/etc/nginx/ssl/${site}/fullchain.pem" 2> /dev/null)"
  echo ""
  echo "Done! The certificate for ${site} now expires $(date -d "${end#notAfter=}" '+%Y-%m-%d' 2> /dev/null)."
}

# Create a staging copy of one site at staging.<domain>, or refresh or delete the one it has
manage_staging_copy() {
  local site="$1" choice script=/usr/local/bin/enginescript/scripts/functions/vhost/vhost-staging.sh
  echo ""
  if [[ ! -f "/home/EngineScript/staging-credentials/staging.${site}.txt" && ! -d "/var/www/sites/staging.${site}" ]]; then
    echo "This copies ${site}'s files and database to https://staging.${site}. The copy asks for the"
    echo "admin control panel's username and password, sends no email, is hidden from search engines,"
    echo "and is skipped by backups and cron jobs."
    if prompt_yes_no "Create the staging copy?" "n"; then
      bash "${script}" create "${site}"
    fi
    return
  fi
  echo "${site} has a staging copy at https://staging.${site}."
  local PS3="What would you like to do? "
  select choice in "Refresh it from the live site" "Delete it" "Cancel"; do
    case "${choice}" in
      "Refresh it from the live site")
        echo "Refreshing replaces the staging copy's files and database: changes made there are lost."
        if prompt_yes_no "Refresh staging.${site}?" "n"; then
          bash "${script}" refresh "${site}"
        fi
        return
        ;;
      "Delete it")
        if prompt_yes_no "Delete staging.${site}, with its files and database?" "n"; then
          bash "${script}" delete "${site}"
        fi
        return
        ;;
      "Cancel")
        return
        ;;
      *) echo "Invalid option.";;
    esac
  done
}

# Switch a site's Cloudflare origin certificate between Cloudflare's shared one and the site's own
# ML-DSA-44 certificate (enginescript-origin-pull.sh)
manage_origin_certificate() {
  local site="$1" phase
  phase="$(origin_pull_get "${site}" PHASE)"
  echo ""
  echo "${site}: Cloudflare origin certificate"
  echo "Checking the site through Cloudflare..."
  origin_pull_report "${site}"
  echo ""
  case "${phase}" in
    "")
      if [[ "${ORIGIN_PULL_REFUSED:-0}" == "1" ]]; then
        echo "Cloudflare presents no client certificate the site accepts, so every request through"
        echo "Cloudflare is refused. Switching Authenticated Origin Pulls off and on usually brings"
        echo "Cloudflare's shared certificate back within seconds."
        if prompt_yes_no "Switch Authenticated Origin Pulls off and on for ${site}?" "y"; then
          echo ""
          origin_pull_retry_shared "${site}"
        fi
        return
      fi
      echo "Cloudflare proves to this server that a request comes from Cloudflare with a client"
      echo "certificate. By default it is one Cloudflare shares with all its customers, so any Cloudflare"
      echo "account can present it. With the site's own certificate, only ${site}'s Cloudflare zone can"
      echo "reach it, and the certificate is post-quantum (ML-DSA-44). Free on every Cloudflare plan."
      echo ""
      echo "This uploads a client certificate to the ${site} zone. Nginx accepts both certificates until"
      echo "the daily maintenance, at least 24 hours later, makes it accept only the site's own."
      if prompt_yes_no "Switch ${site} to its own certificate?" "n"; then
        echo ""
        origin_pull_enable "${site}"
      fi
      ;;
    transition | enforced)
      echo "Switching back deletes the site's certificate from its Cloudflare zone and switches"
      echo "Authenticated Origin Pulls off and on, so Cloudflare presents its shared certificate again."
      echo "The site refuses Cloudflare's requests (HTTP 400) for a minute or two meanwhile. A background"
      echo "check then watches the site for 30 minutes and switches again if it is refused."
      if prompt_yes_no "Switch ${site} back to Cloudflare's shared certificate?" "n"; then
        echo ""
        origin_pull_disable "${site}"
      fi
      ;;
    disabling)
      if [[ "${ORIGIN_PULL_REFUSED:-0}" == "1" ]]; then
        echo "Cloudflare presents no client certificate the site accepts. Switching Authenticated Origin"
        echo "Pulls off and on again usually brings Cloudflare's shared certificate back within seconds."
        if prompt_yes_no "Switch Authenticated Origin Pulls off and on again for ${site}?" "y"; then
          echo ""
          origin_pull_retry_shared "${site}"
        fi
      else
        echo "Nothing to do now: the switch back finishes on its own at the daily maintenance."
      fi
      ;;
  esac
}

# Main Menu
while true
  do
    clear
    echo -e "Domain Configuration Tools" | boxes -a c -d shell -p a1l2
    echo ""
    echo ""
    PS3='Please enter your choice: '
    secoptions=(
      "Create New Domain"
      "Import Domain"
      "Export Domain"
      "List Domains"
      "Re-issue a Domain's Certificate"
      "SSL Capabilities Test (Single Domain)"
      "SSL Certificate Expiry"
      "Staging Copy of a Domain (Create, Refresh, Delete)"
      "Cloudflare Origin Certificate (Own ML-DSA-44 or Shared)"
      "Remove Domain (DANGER)"
      "Exit Domain Configuration Tools"
    )
    select secopt in "${secoptions[@]}"
    do
      case $secopt in
        "Create New Domain")
          /usr/local/bin/enginescript/scripts/functions/vhost/vhost-install.sh
          break
          ;;
        "Import Domain")
          /usr/local/bin/enginescript/scripts/functions/vhost/vhost-import.sh
          break
          ;;
        "Export Domain")
          /usr/local/bin/enginescript/scripts/functions/vhost/vhost-export.sh
          break
          ;;
        "List Domains")
          /usr/local/bin/enginescript/scripts/functions/alias/alias-sites.sh
          pause
          break
          ;;
        "SSL Capabilities Test (Single Domain)")
          /usr/local/bin/enginescript/scripts/functions/server-tools/testssl.sh
          pause
          break
          ;;
        "SSL Certificate Expiry")
          show_certificates
          pause
          break
          ;;
        "Re-issue a Domain's Certificate")
          if select_site; then
            reissue_certificate "${SELECTED_SITE}"
          fi
          pause
          break
          ;;
        "Staging Copy of a Domain (Create, Refresh, Delete)")
          if select_site; then
            manage_staging_copy "${SELECTED_SITE}"
          fi
          pause
          break
          ;;
        "Cloudflare Origin Certificate (Own ML-DSA-44 or Shared)")
          if select_site; then
            manage_origin_certificate "${SELECTED_SITE}"
          fi
          pause
          break
          ;;
        "Remove Domain (DANGER)")
          /usr/local/bin/enginescript/scripts/functions/vhost/vhost-remove.sh
          break
          ;;
        "Exit Domain Configuration Tools")
          exit 0
          ;;
        *) echo "Invalid option.";;
      esac
    done
  done
