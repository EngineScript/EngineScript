# Threat model: EngineScript
<!-- threat-model-format: 1 -->

## System

EngineScript is a set of Bash scripts that turns a fresh Ubuntu 24.04 or 26.04 server into a WordPress host behind Cloudflare: Nginx compiled from source, PHP-FPM, MariaDB, and Redis. The server's owner runs `setup.sh` as root. It clones this repository to `/usr/local/bin/enginescript`, where `es.install` and `es.menu` do the rest.
Afterwards root's cron jobs run the maintenance, the backups, and the daily update from `master`. An admin site (`admin.<domain>`) serves a control panel (a PHP API and a React dashboard), phpMyAdmin, Tiny File Manager, phpSysInfo, phpinfo, and optionally Adminer.
The whole repository is cloned to the server, but `tests/`, `scripts/ci/`, `.github/`, `control-panel-src/`, and the lint configuration take no part in running it.

Deployment facts:

- The server is on the internet. What limits a site to Cloudflare's traffic is the client certificate that Nginx asks for (I1).
- One owner runs the server and all the sites on it. (assumed)
- Every site's PHP runs as `www-data`, which owns the site files. The menus, scripts, and cron jobs run as root.
- The sites run plugins and themes that EngineScript did not choose. (assumed)
- On by default: the admin subdomain, phpMyAdmin, local backups, the daily EngineScript update, and automatic Nginx updates. Off by default: Adminer, HTTP/3, and copies of the backups on Amazon S3.

## Principals

- P1 Visitor: any HTTP client, through Cloudflare or straight to the server's address. Controls: the TLS handshake, host name, URL, method, headers, cookies, and body. Trusted for: nothing.
- P2 Another website open in the admin's browser. Controls: cross-site requests that carry the admin's saved login. Trusted for: nothing.
- P3 Code running as `www-data`: a site's plugin or theme, or an attacker who broke into one. Controls: the site files (`wp-config.php`, `wp-cli.yml`, symbolic links in place of files or folders) and the site's database. Trusted for: nothing that runs as root.
- P4 Author of a site archive: the source site's administrator, or anyone who changed the archive. Controls: every byte of it, including the manifest, file names, links, and the database dump. Trusted for: the content of the one site that is imported.
- P5 Admin site user: holds the admin login. Controls: requests to the control panel API and the admin tools. Trusted for: every site's files and databases, and clearing the caches. Not trusted for: root. (assumed)
- P6 Upstream project or service: the apt repositories, nginx.org, GitHub releases, acme.sh, WP-CLI, WordPress.org, the Cloudflare and Uptime Robot APIs. Controls: what it sends. Trusted for: the content of its own releases, not for the path that they arrive on. (assumed)
- P7 GitHub contributor. Controls: pull requests from forks, branch names, issue and pull request text. Trusted for: nothing.
- P8 Server owner: root on the server. Controls: the options file, the menus, everything on the server. Trusted for: everything.
- P9 Maintainer. Controls: pushes to `master`, which servers with automatic updates run as root within a day. Trusted for: everything in the repository.

## Assets

- A1 Root on the server: every site, every secret, and the machine itself.
- A2 The Cloudflare Global API key and account email: control of every domain in that account.
- A3 Site files and databases: customer data, password hashes, and the salts and database password in `wp-config.php`.
- A4 The admin login, and through it the admin tools.
- A5 TLS private keys, and the certificate authority keys of sites with their own Cloudflare client certificate.
- A6 Backups, on the server and on S3. The configuration backup holds A2 and A5.
- A7 The `master` branch and `enginescript-variables.txt`: code that servers run as root.
- A8 Working sites: an update, import, or removal must not leave a site broken or delete another site's data.

## Wanted

- W1 (assumed) P3 gets root, or makes root read, write, or delete a file it chose: a root script or cron job follows a link, loads a site's code, or runs text from a file that `www-data` can write. Where: S4, S5. Why: A1.
- W2 (assumed) P1 reaches a site or the admin site without Cloudflare's client certificate, or makes Nginx believe a false client address. Where: S1, S2. Why: it skips Cloudflare's firewall.
- W3 (assumed) P1 or P2 reaches the control panel or an admin tool without the login, or P2 makes the panel change something. Where: S2. Why: A4.
- W4 (assumed) The origin serves what it must refuse: PHP in an uploads folder runs, a hidden file, backup copy, database dump, log, or `wp-config.php` is sent, or one visitor gets a page that was cached for another. Where: S1. Why: A3.
- W5 (assumed) A download, signing key, or update that is not the release EngineScript asked for is accepted and then runs as root. Where: S3. Why: A1.
- W6 (assumed) A site archive writes outside its folders, runs a command as root, or puts its own text into SQL, an Nginx configuration, or `wp-config.php`. Where: S4. Why: A1 and A3.
- W7 (assumed) A secret (A2 to A6) becomes readable by `www-data` or another local user, or is passed on a command line. Where: S4, S5, S6.
- W8 (assumed) A pull request or issue runs code with a write token or a secret, or text from outside reaches `master` without a person's review. Where: S7. Why: A7.

## Not wanted

- N1 Sites send `Referrer-Policy: unsafe-url`.
  Reason: intentional. Source: maintainer's decision; `config/etc/nginx/globals/response-headers.conf`.
- N2 Sites send no Content-Security-Policy.
  Reason: a policy that restricts scripts has to fit each site's theme and plugins, so it is set per site. Source: comment in `config/etc/nginx/globals/response-headers.conf`.
- N3 TLS 1.2 is accepted beside TLS 1.3.
  Reason: it is limited to four ECDHE AES-GCM cipher suites that Cloudflare offers to origins. Source: maintainer's decision; `config/etc/nginx/ssl/sslshared.conf`.
- N4 Cloudflare answers visitors' TLS early data (0-RTT).
  Reason: it ends at Cloudflare; Nginx refuses early data. Source: maintainer's decision; comment in `config/etc/nginx/nginx.conf`.
- N5 With Cloudflare's shared client certificate, the default, any Cloudflare account can send requests to the server.
  Reason: documented; a site can be given its own certificate. Source: README.md "Cloudflare Origin Certificate (Optional)".
- N6 PHP and MariaDB patch releases, security fixes included, are not installed automatically.
  Reason: documented; the owner installs them from the menu or with apt. Source: README.md "Automatic Updates".
- N7 `setup.sh` removes the Apache, Nginx, PHP, and MySQL of a server that already had them.
  Reason: documented; EngineScript is for a fresh server. Source: README.md "Minimum Requirements".
- N8 With `TEST_MODE=1`, the server follows the `update-software-versions` branch instead of `master`.
  Reason: an opt-in for testing, off by default. Source: comment in `config/home/enginescript-install-options.txt`.

## Validation

- V1 A finding names the principal, what that principal controls, and the path from there to the operation that does harm, with file and function.
- V2 A finding about Nginx shows the request, the location and maps that handle it, and what the visitor gets. Behaviour is taken from Nginx's documentation or source, or from a running server, not assumed.
- V3 A finding about a root job (P3) names the file or folder that `www-data` changes and the command that uses it as root. A race says which two steps it needs to fall between.
- V4 A finding that already needs root, or an edit of the options file, does not count. (assumed)
- V5 `setup.sh` and everything under `scripts/install/`, `scripts/update/`, and `scripts/functions/` change the machine they run on. Run them only in a throwaway container or virtual machine.
- V6 Check against the tests: `scripts/ci/test-root-file-safety.sh`, `test-site-archive.sh`, `test-sql-credentials.sh`, `test-origin-checks.sh`, `test-origin-pull.sh`, `test-nginx-unsafe-files.sh`, `test-cloudflare-api.sh`, `test-wp-cli-release.sh`, and `test-acme-sh-release.sh`; for the control panel, `composer check-all` and `npm test`.

## Surfaces

### S1 Public websites

- paths: `config/etc/nginx/nginx.conf`, `config/etc/nginx/globals/**`, `config/etc/nginx/sites-available/**`, `config/etc/nginx/ssl/**`, `config/etc/nginx/admin/admin.localhost.conf`, `config/etc/php/**`, `config/var/www/wordpress/**`, `scripts/install/nginx/nginx-cloudflare-ip-updater.sh`, `scripts/functions/shared/enginescript-origin-pull.sh`
- reached by: P1
- input: the whole HTTP request, the host name in the TLS handshake, and `CF-Connecting-IP`.
- invariants:
  - I1 Every HTTPS server block for a site or the admin site asks for a client certificate and checks it against an origin-pull certificate authority: Cloudflare's shared one or the site's own. Enforced: `config/etc/nginx/ssl/sslshared.conf` `ssl_verify_client`; `config/etc/nginx/sites-available/your-domain.conf` `ssl_client_certificate`.
  - I2 A TLS handshake for a host name that no site has is refused. Enforced: `config/etc/nginx/admin/admin.localhost.conf` `ssl_reject_handshake`.
  - I3 `CF-Connecting-IP` is believed only from Cloudflare's published ranges and private networks. A downloaded list with one line that is not an address range is refused whole, and a list that `nginx -t` rejects is put back. Enforced: `scripts/functions/shared/enginescript-cloudflare.sh` `cf_ip_ranges`; `scripts/install/nginx/nginx-cloudflare-ip-updater.sh` `CLOUDFLARE_NGINX_CONFIG_PREVIOUS`.
  - I4 On a site, PHP files under `wp-content/uploads`, hidden files and folders except `.well-known`, backup and editor copies, database dumps, logs, and `wp-config.php` get a 403. The rule reads the decoded path, so an encoded name or a query string does not avoid it. Enforced: `config/etc/nginx/globals/map-cache.conf` `$es_uploads_php`; `config/etc/nginx/globals/nginx-block.conf` `$es_uploads_php`.
  - I5 PHP gets only a script that exists, and never guesses one from the rest of the path. Enforced: `config/etc/nginx/globals/php-fpm.conf` `$es_php_script`; `config/etc/php/php.ini` `cgi.fix_pathinfo`.
  - I6 A request with a login, cart, or comment cookie, an `Authorization` header, a query string, or a method other than GET and HEAD neither reads nor fills the page cache. A response that sets a login or cart cookie is not stored, and cacheable responses lose their `Set-Cookie`. Enforced: `config/etc/nginx/globals/wp-cache.conf` `$skip_cache`; `config/etc/nginx/nginx.conf` `fastcgi_no_cache`; `config/etc/nginx/globals/php-fpm.conf` `more_clear_headers`.
  - I7 A new site's `wp-config.php` turns off the file editor and unfiltered HTML and uploads. Enforced: `config/var/www/wordpress/wp-config.php` `DISALLOW_FILE_EDIT`.
- sinks: PHP-FPM, the static file handler, the FastCGI cache.

### S2 Admin site: control panel and tools

- paths: `config/etc/nginx/admin/admin.your-domain.conf`, `config/etc/nginx/globals/php-fpm-admin.conf`, `config/var/www/admin/**`, `control-panel-src/**`, `scripts/install/nginx/nginx-admin-password.sh`, `scripts/install/tools/frontend/**`, `scripts/install/phpmyadmin/**`, `scripts/install/tools/mysql/adminer.sh`
- reached by: P1, P2, P5
- input: API paths, methods, headers, and bodies; requests to the tools; Uptime Robot's answers (P6); site names and WordPress versions read from the server (P3).
- invariants:
  - I8 The admin site asks for the login in its server block, and no location turns that off. It runs PHP only for `/api.php` and in the tools' folders; any other `.php` gets a 404. Enforced: `config/etc/nginx/admin/admin.your-domain.conf` `auth_basic`.
  - I9 An empty username or password, or the template's `PLACEHOLDER`, is never written as the admin login. Enforced: `scripts/functions/shared/enginescript-common.sh` `write_admin_login`.
  - I10 The API answers only a fixed list of endpoints, each with its own methods. A path with a character other than letters, digits, `/`, `_`, and `-` is refused, not cleaned up. Enforced: `config/var/www/admin/control-panel/classes/Router.php` `route`; `config/var/www/admin/control-panel/api.php` `preg_match`.
  - I11 Every method except GET, HEAD, and OPTIONS needs the session's CSRF token, compared in constant time, before the endpoint runs. The session cookie is `Secure`, `HttpOnly`, and `SameSite=Strict`, and without a session the API answers 503. Enforced: `config/var/www/admin/control-panel/classes/RequestGuard.php` `validateCsrfToken`; `config/var/www/admin/control-panel/api.php` `session.cookie_samesite`.
  - I12 The API starts programs only from a fixed list of absolute paths, with an argument array and no shell, and nothing from the request goes into the arguments. Enforced: `config/var/www/admin/control-panel/classes/SystemCommand.php` `BINARY_PATHS`, `execProc`; `config/var/www/admin/control-panel/controllers/CacheController.php` `VALID_CACHE_TYPES`.
  - I13 The API reads site files only after `realpath` shows that they are inside the expected folder. Enforced: `config/var/www/admin/control-panel/controllers/SiteController.php` `resolveInside`.
  - I14 The dashboard puts values from the API into the page as text. Enforced: React's escaping; `control-panel-src/` has no `dangerouslySetInnerHTML`.
  - I15 Tiny File Manager has its own login on top of the admin login, and answers 503 when none is set. Enforced: `config/var/www/admin/tools/tinyfilemanager/config.php` `$use_auth`.
  - I16 The folders that are copied to the admin site hold only files on an allowlist. Enforced: `.github/scripts/check-deployment-surface.py` `PANEL_FILES`.
- sinks: `proc_open`, deleting the FastCGI cache, flushing Redis, and the tools' own access to files and databases.

### S3 Setup, downloads, and updates

- paths: `setup.sh`, `enginescript-variables.txt`, `scripts/install/**`, `scripts/update/**`, `scripts/functions/auto-upgrade/**`, `scripts/functions/shared/enginescript-common.sh`, `scripts/functions/shared/enginescript-auto-update.sh`, `scripts/functions/shared/enginescript-upgrades.sh`
- reached by: P6, P9
- input: archives, signing keys, and packages; the fetched branch; the version numbers in `enginescript-variables.txt`.
- invariants:
  - I17 EngineScript's own downloads use HTTPS only, after redirects too. Enforced: `scripts/functions/shared/enginescript-common.sh` `download_file`.
  - I18 WP-CLI is installed only when its signature is good for the release key in this repository. Enforced: `scripts/functions/shared/enginescript-common.sh` `install_wp_cli_release`.
  - I19 acme.sh is installed only from a release tag signed with the key in this repository, and its own updater is off. Enforced: `scripts/functions/shared/enginescript-common.sh` `install_acme_sh_release`, `disable_acme_sh_auto_upgrade`.
  - I20 Redis's apt key is installed only when its fingerprint is the one in this repository. The Redis and PHP repositories each name their own keyring. Enforced: `scripts/functions/shared/enginescript-common.sh` `install_redis_apt_key`; `scripts/install/repositories/repositories-install.sh` `signed-by`.
  - I21 `es.update` runs only the branch it fetched from the repository's origin: `master`, unless the owner chose `TEST_MODE`. When the fetch fails, it changes nothing. Enforced: `scripts/update/enginescript-update.sh` `ENGINESCRIPT_BRANCH`.
  - I22 A Nginx update that fails its checks puts the previous build back. Enforced: `scripts/update/nginx-update.sh` `restore_previous_nginx`.
  - I23 The admin tools are built in a folder that only root can open, then moved into place. When that folder is on another filesystem, the script says so and builds beside the target. Enforced: `scripts/functions/shared/enginescript-common.sh` `private_staging_dir`, `install_beside`.
- sinks: compiling and running downloaded code as root, `apt`, replacing service configuration.

### S4 Creating, importing, copying, and removing sites

- paths: `scripts/functions/vhost/**`, `scripts/functions/shared/enginescript-shared-vhost.sh`, `scripts/functions/shared/enginescript-db-credentials.sh`, `scripts/functions/shared/enginescript-site-archive.sh`, `scripts/functions/shared/enginescript-compression.sh`, `scripts/functions/shared/site-archive-zip.py`, `scripts/functions/shared/enginescript-prompts.sh`
- reached by: P3, P4, P6, P8
- input: the site archive; the domain name; `wp-config.php` and the database of an existing site; WordPress's salts from `api.wordpress.org`.
- invariants:
  - I24 A domain name is lowercase letters, digits, dots, and hyphens before it goes into a path, an Nginx configuration, or the site list. Enforced: `scripts/functions/shared/enginescript-prompts.sh` `validate_site_domain`; `scripts/functions/shared/enginescript-common.sh` `es_site_add`.
  - I25 An archive with an absolute path, a `..` part, or a tar entry that is not a file, folder, or symbolic link is refused before anything is unpacked. Enforced: `scripts/functions/shared/enginescript-site-archive.sh` `site_archive_check_entries`.
  - I26 The archive's `wp-config.php` is never installed. The site gets a new one from EngineScript's template, with new salts and new database credentials. Enforced: `scripts/functions/vhost/vhost-import.sh` `new_wp_config_draft`.
  - I27 The table prefix, site address, and character set from an archive are used only when they match a strict pattern or a fixed list. Enforced: `scripts/functions/shared/enginescript-site-archive.sh` `site_archive_valid_table_prefix`, `site_address_is_url`; `scripts/functions/shared/enginescript-db-credentials.sh` `validate_import_credentials`.
  - I28 A database dump is loaded by WP-CLI as `www-data`, with the new site's own database user, whose rights end at its own database and reading `mysql.table_stats`. Enforced: `scripts/functions/shared/enginescript-shared-vhost.sh` `wp_site`; `scripts/functions/shared/enginescript-db-credentials.sh` `execute_import_sql`.
  - I29 Downloaded salts are used only when they are exactly WordPress's eight lines. Enforced: `scripts/functions/shared/enginescript-shared-vhost.sh` `valid_wp_salts`.
  - I30 A failed create or import removes the parts of the site that it made. Enforced: `scripts/functions/shared/enginescript-shared-vhost.sh` `site_rollback_on_exit`.
  - I31 A staging copy asks for the admin login, is not cached, and sends no email. Enforced: `scripts/functions/vhost/vhost-staging.sh` `create_staging_vhost`, `apply_staging_safety`.
- sinks: `unzip` and `tar` as root, SQL as MariaDB's root, `rm -rf` of site folders, writing Nginx configuration.

### S5 Root's jobs on files that sites control

- paths: `scripts/functions/cron/**`, `scripts/functions/backup/**`, `scripts/functions/security/**`, `scripts/functions/server-tools/**`, `scripts/functions/logs/**`, `scripts/functions/alias/**`, `scripts/functions/shared/enginescript-permissions.sh`, `scripts/menu/**`
- reached by: P3
- input: file names, links, and content under `/var/www`; the output of a site's code; logs that `www-data` writes.
- invariants:
  - I32 WP-CLI runs a site's code as `www-data` only, with a new environment that holds none of root's variables and none of root's lock files. Enforced: `scripts/functions/shared/enginescript-permissions.sh` `run_as_www_data`.
  - I33 Root reads, writes, and edits a site's files through `www-data`, so a link leads only where `www-data` could already go. Enforced: `scripts/functions/shared/enginescript-permissions.sh` `read_as_www_data`, `write_as_www_data`, `replace_as_www_data`, `sed_in_place`.
  - I34 Changing the owner of a site's files starts only in the real folder, never in one reached through a link. Enforced: `scripts/functions/shared/enginescript-permissions.sh` `set_www_data_tree`.
  - I35 `/etc/enginescript` belongs to root, and the install state in it is read as data, never run. Enforced: `scripts/functions/shared/enginescript-permissions.sh` `set_enginescript_etc_permissions`; `scripts/functions/shared/enginescript-common.sh` `load_install_state`.
  - I36 The files that root does run as shell code (the options file, the site list, the credentials files) are in `/home/EngineScript`, which only root can open. Enforced: `scripts/functions/shared/enginescript-permissions.sh` `set_enginescript_home_permissions`.
  - I37 Backups are written so that only root can read them. Enforced: `scripts/functions/backup/enginescript-backup.sh` `umask`.
- sinks: `chown`, `chmod`, `rm -rf`, `tar`, and every command that root's cron starts.

### S6 Secrets, services, and outside APIs

- paths: `config/home/**`, `config/etc/enginescript/**`, `config/etc/redis/**`, `config/etc/mysql/**`, `config/etc/systemd/**`, `config/etc/fail2ban/**`, `scripts/functions/shared/enginescript-cloudflare.sh`, `scripts/functions/shared/update-config-files.sh`, `scripts/functions/shared/enginescript-env.sh`
- reached by: P1, P3, P6, P8
- input: the options file; answers from Cloudflare, Pushbullet, and Uptime Robot; connections to Redis and MariaDB.
- invariants:
  - I38 Redis and MariaDB have no network listener. Enforced: `config/etc/redis/redis.conf` `port 0`; `config/etc/mysql/my.cnf` `skip-networking`.
  - I39 The Cloudflare key, the Pushbullet token, and the admin passwords reach other programs through standard input or the environment, not on a command line. Enforced: `scripts/functions/shared/enginescript-cloudflare.sh` `cloudflare_curl`; `scripts/functions/shared/enginescript-common.sh` `notify_admin`, `write_admin_login`; `scripts/functions/shared/update-config-files.sh` `update_filemanager_login`.
  - I40 A site's credentials file is readable by root only before a secret is written to it. Enforced: `scripts/functions/shared/enginescript-db-credentials.sh` `write_credentials_file`.
  - I41 TLS private keys are readable by root only. Enforced: `scripts/functions/shared/enginescript-permissions.sh` `secure_nginx_ssl_directory`.
  - I42 Generated passwords and names come from OpenSSL's random generator. Enforced: `scripts/functions/shared/enginescript-common.sh` `es_random`.
- sinks: requests that carry the Cloudflare key, SQL as MariaDB's root.

### S7 Repository and CI

- paths: `.github/**`, `scripts/ci/**`
- reached by: P6, P7, P9
- input: pull requests, issue text, and new versions that upstream projects publish.
- invariants:
  - I43 No workflow uses `pull_request_target`, so code from a fork gets GitHub's read-only token and no secrets. Enforced: the `on:` block of each file in `.github/workflows/`.
  - I44 A software update never goes straight to `master`: the version check opens a pull request, which a person merges. Enforced: `.github/workflows/software-version-check.yml` `create-pull-request`.
  - I45 Actions are pinned to a full commit hash, and jobs that run the repository's code check it out without keeping the token. Enforced: `.github/workflows/script-checks.yml` `persist-credentials`.
- sinks: pushes with `contents: write`, the versions that servers download.

## Global invariants

- G1 Root never runs, sources, or evaluates a file that `www-data` can write. Enforced: `scripts/functions/shared/enginescript-permissions.sh` `run_as_www_data`; `scripts/functions/shared/enginescript-common.sh` `load_install_state`.
- G2 Values that go into SQL are checked against a pattern or escaped first. Enforced: `scripts/functions/shared/enginescript-db-credentials.sh` `validate_db_identifier`, `validate_install_credentials`, `escape_sql_string_literal`.
- G3 Two EngineScript tasks do not change the same sites at once. Enforced: `scripts/functions/shared/enginescript-common.sh` `acquire_lock`.
