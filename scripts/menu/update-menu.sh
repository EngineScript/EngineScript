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

# Package updates waiting, a pending reboot, and services still running replaced libraries
show_pending_updates() {
  local stamp=/var/lib/apt/periodic/update-success-stamp waiting
  [[ -f "${stamp}" ]] || stamp=/var/cache/apt/pkgcache.bin
  echo ""
  echo "Package updates waiting (as of the last package list refresh, $(date -r "${stamp}" '+%Y-%m-%d %H:%M' 2> /dev/null)):"
  waiting="$(apt list --upgradable 2> /dev/null | tail -n +2)"
  print_or_none "${waiting}"
  if [[ -n "${waiting}" ]]; then
    echo ""
    echo "Install them with Update Ubuntu Software in this menu. PHP and MariaDB updates, security"
    echo "fixes included, are not installed automatically."
  fi
  echo ""
  if [[ -f /var/run/reboot-required ]]; then
    echo "A reboot is needed, for:"
    print_or_none "$(cat /var/run/reboot-required.pkgs 2> /dev/null)"
  else
    echo "No reboot is needed."
  fi
  if command -v needrestart > /dev/null 2>&1; then
    echo ""
    echo "Services still running replaced libraries (restart them to load the update):"
    print_or_none "$(needrestart -b -r l 2> /dev/null | sed -n 's/^NEEDRESTART-SVC: //p')"
  fi
  pause
}

# Main Menu
while true
  do
    clear
    echo -e "Update Software" | boxes -a c -d shell -p a1l2
    echo ""
    echo ""

    PS3='Please enter your choice: '
    options=(
      "Pending Updates and Reboot Check"
      "Update EngineScript"
      "Update Kernel (experimental)"
      "Update MariaDB"
      "Update Nginx"
      "Switch PHP Version"
      "Update Server Tools"
      "Update Ubuntu Distribution (apt-get dist-upgrade)"
      "Update Ubuntu Software, PHP, MariaDB, and Redis (apt-get upgrade)"
      "Exit Update Software Menu"
    )
    select opt in "${options[@]}"
    do
      case $opt in
        "Pending Updates and Reboot Check")
          show_pending_updates
          break
          ;;
        "Update EngineScript")
          /usr/local/bin/enginescript/scripts/update/enginescript-update.sh
          break
          ;;
        "Update Kernel (experimental)")
          /usr/local/bin/enginescript/scripts/install/kernel/kernel-update.sh
          break
          ;;
        "Update MariaDB")
          /usr/local/bin/enginescript/scripts/update/mariadb-update.sh
          break
          ;;
        "Update Nginx")
          /usr/local/bin/enginescript/scripts/update/nginx-update.sh
          break
          ;;
        "Switch PHP Version")
          echo ""
          echo "Switch PHP Version"
          echo "=================="
          echo ""
          # Detect the installed PHP-FPM version (any version, including unsupported ones)
          CURRENT_PHP="$(get_installed_php_version)"
          if [[ -n "${CURRENT_PHP}" ]]; then
              echo "Currently installed: PHP ${CURRENT_PHP}"
              if ! printf '%s\n' "${SUPPORTED_PHP_VERSIONS[@]}" | grep -qxF "${CURRENT_PHP}"; then
                  echo "PHP ${CURRENT_PHP} is no longer supported by EngineScript. Please switch to a supported version."
              fi
          else
              echo "No PHP-FPM installation detected."
          fi
          echo ""
          echo "Select the PHP version to switch to:"
          PS3='Choose a version: '
          
          # Build dynamic options in reverse order (newest first)
          php_options=()
          for (( idx=${#SUPPORTED_PHP_VERSIONS[@]}-1 ; idx>=0 ; idx-- )) ; do
              php_options+=(
                "PHP ${SUPPORTED_PHP_VERSIONS[idx]}"
              )
          done
          php_options+=(
            "Cancel"
          )
          
          select php_choice in "${php_options[@]}"; do
              if [[ "$php_choice" == "Cancel" ]]; then
                  TARGET_VER=""
                  break
              elif [[ "$php_choice" == PHP\ * ]]; then
                  TARGET_VER="${php_choice#PHP }"
                  break
              else
                  echo "Invalid option."
              fi
          done
          if [[ -n "${TARGET_VER}" ]]; then
              # With a second version left over from an interrupted switch, the script removes it
              if [[ "${TARGET_VER}" == "${CURRENT_PHP}" && "$(get_installed_php_versions | wc -l)" -le 1 ]]; then
                  echo ""
                  echo "PHP ${TARGET_VER} is already installed. Its patch releases come with Update Ubuntu Software in this menu."
                  pause
              else
                  /usr/local/bin/enginescript/scripts/update/php-update.sh "${TARGET_VER}"
              fi
          fi
          break
          ;;
        "Update Server Tools")
          /usr/local/bin/enginescript/scripts/update/software-update.sh
          break
          ;;
        "Update Ubuntu Distribution (apt-get dist-upgrade)")
          # Keep EngineScript's configuration files (see enginescript-apt-update.sh)
          UCF_FORCE_CONFFOLD=1 apt-get dist-upgrade -o Dpkg::Options::=--force-confold
          break
          ;;
        "Update Ubuntu Software, PHP, MariaDB, and Redis (apt-get upgrade)")
          /usr/local/bin/enginescript/scripts/functions/enginescript-apt-update.sh
          break
          ;;
        "Exit Update Software Menu")
          exit
          ;;
        *) echo "Invalid option.";;
      esac
    done
  done
