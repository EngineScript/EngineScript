# EngineScript

[![Codacy Badge](https://app.codacy.com/project/badge/Grade/b8b03bc4beba44a7aee2f879029b2e95)](https://app.codacy.com/gh/EngineScript/EngineScript/dashboard?utm_source=gh&utm_medium=referral&utm_content=&utm_campaign=Badge_grade)
[![GPL License](https://img.shields.io/badge/License-GPL%20v3-blue.svg)](https://www.gnu.org/licenses/gpl-3.0)
[![Ubuntu](https://img.shields.io/badge/Ubuntu-24.04%20%7C%2026.04-E95420?logo=ubuntu&logoColor=white)](https://ubuntu.com/)
[![Nginx Mainline](https://img.shields.io/badge/Nginx-Mainline-009639?logo=nginx&logoColor=white)](https://nginx.org/)
[![PHP](https://img.shields.io/badge/PHP-8.5-777BB4?logo=php&logoColor=white)](https://www.php.net/)
[![MariaDB](https://img.shields.io/badge/MariaDB-12.3-003545?logo=mariadb&logoColor=white)](https://mariadb.org/)
[![Redis](https://img.shields.io/badge/Redis-DC382D?logo=redis&logoColor=white)](https://redis.io/)
[![DigitalOcean](https://img.shields.io/badge/DigitalOcean-0080FF?logo=digitalocean&logoColor=white)](https://m.do.co/c/e57cc8492285)
[![Cloudflare](https://img.shields.io/badge/Cloudflare-F38020?logo=cloudflare&logoColor=white)](https://cloudflare.com/)
[![WordPress](https://img.shields.io/badge/WordPress-21759B?logo=wordpress&logoColor=white)](https://wordpress.org/)
[![WP-CLI](https://img.shields.io/badge/WP--CLI-21759B?logo=wordpress&logoColor=white)](https://wp-cli.org/)
[![ACME.sh](https://img.shields.io/badge/ACME.sh-41BDF5?logo=letsencrypt&logoColor=white)](https://github.com/acmesh-official/acme.sh)
[![phpMyAdmin](https://img.shields.io/badge/phpMyAdmin-6C78AF?logo=phpmyadmin&logoColor=white)](https://www.phpmyadmin.net/)
[![AWS CLI](https://img.shields.io/badge/AWS_CLI-232F3E?logo=amazonwebservices&logoColor=white)](https://aws.amazon.com/cli/)

## A High-Performance WordPress Server Built on Ubuntu and Cloudflare

EngineScript automates the process of building a high-performance LEMP server. We built EngineScript with WordPress users in mind, so the install process takes you from a bare server to a working WordPress installation with Nginx FastCGI cache enabled in about 30 minutes.

EngineScript Release Stage: **Beta**

### Post-Quantum Ready

Every site's HTTPS connections use hybrid post-quantum key exchange by default. Nginx is built with a current OpenSSL and prefers X25519MLKEM768, which combines ML-KEM (NIST's post-quantum standard, FIPS 203) with the classical X25519. A connection stays private as long as either one holds, so traffic recorded today cannot be decrypted later by a quantum computer or by a break in elliptic-curve cryptography.

Visitors reach your sites through Cloudflare, which uses post-quantum key exchange with current browsers. EngineScript covers the other connection, from Cloudflare to your server. A connection that cannot use the hybrid exchange gets P-384, or X25519 only when it supports nothing better. Since 2026-12-08 your server no longer accepts P-256, and every site certificate gets a P-384 key at its next renewal. Cloudflare offers a server only the key exchange it found there before, so a domain moved from a server that accepted only P-256 can get Cloudflare's 525 error until Cloudflare checks your server again. `es.debug` shows what your server negotiates and counts which key exchange Cloudflare used for recent requests to the admin site.

On 2026-12-02 the [NSA advised](https://www.nsa.gov/Press-Room/Press-Releases-Statements/Press-Release-View/Article/4662430/nsa-advises-immediate-transition-to-post-quantum-cryptography-to-protect-nation/) an immediate move to post-quantum cryptography, and Amazon, Anthropic, Apple, Cloudflare, Google, Microsoft, OpenAI, and Oracle backed the guidance. Its advisory flags elliptic curves other than P-384 and P-521, and Chrome will stop trusting certificate authorities with P-256 keys on 2027-03-15. Certificates and signatures are still classical: post-quantum certificates are not yet issued for public websites. The connection from Cloudflare can already use a post-quantum client certificate; see [Cloudflare Origin Certificate (Optional)](#cloudflare-origin-certificate-optional).

## Minimum Requirements

Run EngineScript as the root user on a fresh VPS. Setup removes existing Apache, Nginx, PHP, and MySQL installations. Existing services **will** break if you run this script on a VPS that already has software configured.

- **A Newly Created VPS** *([DigitalOcean](https://m.do.co/c/e57cc8492285) droplet recommended)*
- **Ubuntu 24.04 or 26.04 LTS (64-bit)** *(choose either when you create the server)*
- **1 GB RAM minimum, 2 GB or more recommended**
- **Cloudflare** *(Free or Paid)*

----------

<!-- notices:start (written by .github/scripts/update-readme-notices.sh) -->

## Current Notices

- **ACTION** (2026-12-01): PHP and MariaDB patch releases, including security fixes, are no longer installed automatically. Install them regularly with `es.menu` > Update Software > Update Ubuntu Software, or with `apt update` and `apt upgrade`.
- **WARNING** (2026-12-08): Your server no longer accepts P-256 for key exchange, and prefers P-384 after hybrid post-quantum X25519MLKEM768, following the NSA's advice of 2026-12-02. If `ENGINESCRIPT_AUTO_UPDATE` is off, run `es.update`. `es.debug` shows the key exchange in use. See Post-Quantum Ready.

----------

<!-- notices:end -->

## Install EngineScript

### Step 1 - Initial Install

Run the following command:

```shell
bash <(curl -s https://raw.githubusercontent.com/EngineScript/EngineScript/master/setup.sh)
```

### Step 2 - Edit Options File

After the initial setup script runs, update the install options file. Replace every `PLACEHOLDER` value before continuing.

Run the following command:

```shell
es.config
```

### Step 3 - Main Install Process

Once you've filled out the configuration file with your personal settings, continue with the main installation process.

Run the following command:

```shell
es.install
```

----------

## Domain Creation

### EngineScript Menu

After EngineScript is fully installed, type `es.menu` at the console to open the EngineScript menu. Choose **1) Domain Configuration Tools**, then select **1) Create New Domain** or **2) Import Domain** to add your first site to the server. If you're moving an existing site into EngineScript, the Import Domain function helps simplify the process.

### Cloudflare

Before your site is ready to use, add it to Cloudflare. The scripts that add or import a domain automatically add or update Cloudflare DNS records to point to your server, issue SSL certificates, and apply several performance-related Cloudflare settings.

For reference, see the settings EngineScript automatically applies in the [Cloudflare Settings Guide](https://github.com/EngineScript/EngineScript/wiki/Cloudflare-Settings).

### Cloudflare Origin Certificate (Optional)

Your server only accepts connections that present Cloudflare's client certificate (Authenticated Origin Pulls). By default that certificate is shared by every Cloudflare customer, so any Cloudflare account could reach your server. You can give a site its own certificate instead: in `es.menu`, choose **Domain Configuration Tools**, then **Cloudflare Origin Certificate**, and pick the site.

- **What it does:**
  - EngineScript makes a certificate authority for the site and a client certificate signed by it, both ML-DSA-44 (post-quantum).
  - It uploads the client certificate to the site's Cloudflare zone.
  - The site then accepts only Cloudflare connections that present that certificate.
  - Other sites keep the shared certificate until you switch them too.
- **When it takes effect:** Cloudflare rolls the certificate out over a few minutes. Until the daily maintenance at least 24 hours later, the site accepts both certificates. After that it accepts only its own.
- **Renewal:** the client certificate is valid for five years. The daily maintenance renews it 60 days before it expires.
- **Where the keys are:**
  - The CA key stays on the server, readable by root only, in `/etc/enginescript/origin-pull/<domain>/`. The daily configuration backup includes it.
  - The client key is deleted once Cloudflare has it.
- **What the menu shows:** where the site stands (shared certificate, its own, or switching back), a check of the site through Cloudflare, and what happens next. Every switch ends with a line that says whether it worked.
- **Switching back:** from the same menu.
  - EngineScript deletes the certificate from the zone. Once Cloudflare has finished deleting it, EngineScript switches Authenticated Origin Pulls off and on, with the zone's own Authenticated Origin Pulls setting left on, so Cloudflare presents its shared certificate again. Without that, Cloudflare would present no certificate at all.
  - Until Cloudflare has switched back, usually one to two minutes, the site refuses Cloudflare's requests (HTTP 400). EngineScript checks the site through Cloudflare and switches again if it is still refused.
  - After that, a background check requests the site through Cloudflare every minute for 30 minutes and switches Authenticated Origin Pulls off and on again if the site is refused. It logs each check to `/var/log/EngineScript/origin-pull-<domain>.log`.
  - If Cloudflare still has not switched back after about ten minutes, EngineScript uploads the site's own certificate again, so the site answers. You can try switching back later.
  - The site accepts both certificates until the next daily maintenance at least 24 hours later. That maintenance checks the site through Cloudflare first; if it is refused, it switches Cloudflare back again and waits another day before accepting only the shared certificate.
- **If the site is refused later:** the menu's check shows it, and the menu offers to switch Authenticated Origin Pulls off and on again. This also works for a site on the shared certificate.
- **Requirements:** free on every Cloudflare plan. Nginx must be built with OpenSSL 3.5 or later, as current EngineScript builds are.

### Manual Cloudflare Settings

Although we do our best to automate this process, there are a few settings that we do not currently change through the Cloudflare API. We recommend enabling the following settings manually in Cloudflare:

1. Speed Tab: **Cloudflare Fonts**: **On**
2. Caching Tab: **Crawler Hints**: **On**
3. Network Tab: **HTTP Strict Transport Security (HSTS)**: **On**

#### Brotli and Gzip from Origin

Cloudflare passes the server's Brotli or Gzip responses on to visitors as they are, unless a feature changes the page on the way; Cloudflare then compresses that page again itself. These features change pages:

- Email Obfuscation
- Rocket Loader
- Automatic HTTPS Rewrites

For more information, see [This is Brotli from Origin](https://blog.cloudflare.com/this-is-brotli-from-origin/).

### WordPress Plugins

#### Nginx Helper

1. In WordPress, go to Settings >> Nginx Helper
2. Check Enable Purge.
3. Select "nginx FastCGI cache" for Caching Method
4. Select "Using a GET request to PURGE/url (Default option)" for Purging Method.
5. Check every box under Purging Conditions.
6. Save Changes.

#### Other Plugins

EngineScript installs plugins when a domain is added to the server. These plugins are optional, but they may add useful functionality to your site. Required plugins are enabled automatically, so review the installed plugins to see if there is anything else you'd like to enable.

We also developed a basic plugin that disables some bloat from the default WordPress experience, such as TinyMCE emojis, Jetpack advertisements, and legacy CSS from widgets and classic themes. These tweaks are safe for most users, but there may be edge cases where they affect something specific to your site.

----------

## Sponsors

EngineScript development is supported by:

Want to support EngineScript? [Sponsor this project](https://github.com/sponsors/EngineScript).

----------

## EngineScript Information Reference

### EngineScript Locations

|Location|Usage|
|-|-|
|**/etc/mysql**|MySQL (MariaDB) config|
|**/etc/nginx**|Nginx config|
|**/etc/php**|PHP config|
|**/etc/redis**|Redis config|
|**/home/EngineScript**|EngineScript user directories|
|**/usr/local/bin/enginescript**|EngineScript source|
|**/var/lib/mysql**|MySQL database|
|**/var/log**|Server logs|
|**/var/www/admin/control-panel**|EngineScript Admin Dashboard|
|**/var/www/admin/tools**|Admin tools (phpMyAdmin, TinyFileManager, phpSysInfo, phpinfo, and Adminer when installed)|
|**/var/www/sites/*YOURDOMAIN*/html**|Root directory for your WordPress installation|

### Automatic Updates

An EngineScript update also brings a server installed by an earlier version up to the current setup, with one-time upgrades such as a new Nginx security rule. The end of the update's output lists the ones it applied, and any that did not finish, which the next update tries again. When the daily update below applies some, you get a note listing them if you have set a Pushbullet token.

With `ENGINESCRIPT_AUTO_UPDATE=1`, a daily job updates EngineScript. The option below it in `es.config` also installs new Nginx releases after EngineScript has tested them. Nginx is compiled on the server, so apt cannot update it. The option is on by default, and `0` switches it off:

|Option|What it updates|
|-|-|
|**`AUTO_UPDATE_NGINX`**|Rebuilds Nginx when Nginx, OpenSSL, PCRE2, or zlib has a new release (sites keep serving throughout)|

A new release waits a day on each server before it is installed. The update checks that the sites still work, and puts the previous Nginx back when they do not. With a Pushbullet token, you get a note after each automatic update, after one that failed, and when a newer PHP version or MariaDB series is supported. A failed update is not tried again automatically; run it from `es.menu` > Update Software. `es.debug` shows the last automatic update.

PHP and MariaDB patch releases (8.5.x and 12.3.x, for example) are not installed automatically. They include security fixes, so install them regularly. They come with the server's other packages: choose Update Ubuntu Software under Update Software in `es.menu`, which keeps EngineScript's configuration files. You can also run `apt update` and `apt upgrade`; if it asks about a changed configuration file, keep the version that is installed. PHP and MariaDB restart when their packages are updated, so sites can be unavailable for a few seconds.

With EngineScript's repositories, apt never moves a server to another PHP version (8.5 to 8.6) or MariaDB series (11.8 to 12.3). Those are separate steps in the same menu: Switch PHP Version and Update MariaDB. Update MariaDB backs up every database first.

### EngineScript Commands

|Command|Function|
|-|-|
|**`es.backup`**|Backs up every site's database and files and the EngineScript configuration now, locally and *optionally* to Amazon S3|
|**`es.cache`**|Clears FastCGI cache, OPcache, and Redis *(server-wide)*|
|**`es.config`**|Opens the configuration file in Nano|
|**`es.debug`**|Displays debug information for EngineScript|
|**`es.help`**|Displays EngineScript commands and locations|
|**`es.images`**|Losslessly compress all images in the WordPress /uploads directory *(server-wide)*|
|**`es.info`**|Displays server information|
|**`es.install`**|Runs the main EngineScript install script|
|**`es.menu`**|EngineScript menu|
|**`es.permissions`**|Resets the permissions of all files in the WordPress directory *(server-wide)*|
|**`es.restart`**|Restarts Nginx and PHP-FPM, and starts Redis if it is down|
|**`es.sites`**|Lists all WordPress sites installed on the server with status information|
|**`es.update`**|Updates EngineScript|
|**`es.variables`**|Opens the variable file in Nano. This file resets when EngineScript is updated|

### Shell Prompt

On Ubuntu 26.04, systemd adds terminal codes (OSC 3008) to every shell prompt and command, for terminals that show which host, user, or command each line belongs to. Many SSH clients don't recognize these codes and print them as text before every prompt, so EngineScript turns them off. Nothing on the server uses them. To turn them back on, run `rm /etc/tmpfiles.d/20-systemd-osc-context.conf && systemd-tmpfiles --create`, then log in again.

### Admin Control Panel Features

EngineScript includes a web-based admin control panel at `https://admin.yourdomain.com`, behind a password. The control panel provides:

- The status and versions of Nginx, PHP, MariaDB, and Redis, and the server's operating system and kernel
- A list of the WordPress sites with their WordPress version and SSL status
- Your UptimeRobot monitors, when an UptimeRobot API key is set in the install options
- The state of the Redis, FastCGI, and OPcache caches, with buttons to clear them
- Links to phpMyAdmin, Adminer (when installed), phpinfo, phpSysInfo, and Tiny File Manager for web-based file management

### Software EngineScript Utilizes

|Software|Version|Source|
|-|-|-|
|**Certificate Management**|||
|ACME.sh|3.1.7|<https://github.com/acmesh-official/acme.sh>|
|**Web Server**|||
|NGINX MAINLINE|1.31.10|<https://nginx.org/en/download.html>|
|NGINX CACHE PURGE|4.0.2|<https://github.com/nginx-modules/ngx_cache_purge>|
|NGINX HEADERS MORE|0.42|<https://github.com/openresty/headers-more-nginx-module>|
|NGINX BROTLI|Latest|<https://github.com/google/ngx_brotli>|
|OPENSSL|4.1.1|<https://www.openssl.org/source/>|
|PCRE2|10.49|<https://github.com/PCRE2Project/pcre2/releases>|
|ZLIB|1.4|<https://github.com/madler/zlib>|
|**Application Server**|||
|PHP|8.5|<https://packages.sury.org/php/>|
|**Database Server**|||
|MARIADB|12.3.4|<https://mariadb.org/download/>|
|MARIADB PREVIOUS SERIES|11.8.10|<https://mariadb.org/download/>|
|**Object Cache**|||
|REDIS||<https://redis.io/>|
|**Admin Control Panel**|||
|Font Awesome|7.3.1|<https://github.com/FortAwesome/Font-Awesome>|
|TinyFileManager|2.6|<https://github.com/prasathmani/tinyfilemanager>|
|**Database Management**|||
|ADMINER|||
|PHPMYADMIN|5.2.3|<https://www.phpmyadmin.net/downloads/>|
|**Content Management System (CMS)**|||
|WORDPRESS|Latest|<https://wordpress.org>|
|PLUGIN: Action Scheduler *(optional)*||<https://wordpress.org/plugins/action-scheduler/>|
|PLUGIN: EngineScript Site Exporter *(optional)*|2.1.3|[https://github.com/EngineScript/enginescript-site-exporter](https://github.com/EngineScript/enginescript-site-exporter)|
|PLUGIN: EngineScript Site Optimizer *(optional)*|2.3.0|[https://github.com/EngineScript/enginescript-site-optimizer](https://github.com/EngineScript/enginescript-site-optimizer)|
|PLUGIN: MariaDB Health Checks *(highly recommended)*||<https://wordpress.org/plugins/mariadb-health-checks/>|
|PLUGIN: Nginx Helper *(required)*||<https://wordpress.org/plugins/nginx-helper/>|
|PLUGIN: Performance Lab *(optional)*||<https://wordpress.org/plugins/performance-lab/>|
|PLUGIN: PHP Compatibility Checker *(optional)*||<https://wordpress.org/plugins/php-compatibility-checker/>|
|PLUGIN: Redis Object Cache *(supported and recommended)*||<https://wordpress.org/plugins/redis-cache/>|
|PLUGIN: The SEO Framework *(recommended)*||<https://wordpress.org/plugins/autodescription/>|
|PLUGIN: Theme Check *(optional)*||<https://wordpress.org/plugins/theme-check/>|
|PLUGIN: WP Crontrol *(optional)*||<https://wordpress.org/plugins/wp-crontrol/>|
|PLUGIN: WP Mail SMTP *(optional)*||<https://wordpress.org/plugins/wp-mail-smtp/>|
|PLUGIN: WP OPcache *(recommended)*||<https://wordpress.org/plugins/flush-opcache/>|
|WP-CLI|3.0.1|<https://github.com/wp-cli/wp-cli>|
|WP-CLI: doctor-command||<https://github.com/wp-cli/doctor-command>|
|WP-CLI: WP Launch Check||<https://github.com/pantheon-systems/wp_launch_check>|
|**Security**|||
|UNCOMPLICATED FIREWALL (UFW)||Bundled with Ubuntu|
|WORDFENCE CLI||<https://github.com/wordfence/wordfence-cli/releases>|
|WPSCAN||<https://wpscan.com/>|
|**Development Tools**|||
|PNGOUT|20200115|<http://www.jonof.id.au/kenutils.html>|
|ZIMAGEOPTIMIZER||<https://github.com/zevilz/zImageOptimizer>|
|**Backup Software**|||
|LOCAL BACKUPS||Bash Scripts|
|AMAZON AWS CLI||<https://aws.amazon.com/cli/>|
|**Misc Supplemental Software**|||
|MYSQLTUNER||<https://github.com/major/MySQLTuner-perl>|

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=EngineScript/EngineScript&type=Date)](https://www.star-history.com/#EngineScript/EngineScript&Date)
