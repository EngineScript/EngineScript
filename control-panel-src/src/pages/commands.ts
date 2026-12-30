/** The es.* commands (scripts/functions/alias/) with what each does. */
export const COMMANDS = [
  ["es.backup", "Back up every site's database and files, and EngineScript's settings (also to S3 when enabled)"],
  ["es.cache", "Clear FastCGI cache, OPcache, and Redis (server-wide)"],
  ["es.cloudflare-cache", "Clear Cloudflare's cache for one site or all sites"],
  ["es.config", "Open the configuration file in Nano"],
  ["es.debug", "Display debug information for EngineScript"],
  ["es.debugmode", "Turn debug mode on or off, which pauses after each install and update step (on, off, or status)"],
  ["es.help", "Display EngineScript commands and locations"],
  ["es.images", "Compress images in WordPress uploads directory (server-wide)"],
  ["es.info", "Display server information"],
  ["es.install", "Run the main EngineScript install script"],
  ["es.menu", "Open EngineScript interactive menu"],
  ["es.permissions", "Reset file permissions in WordPress directories (server-wide)"],
  ["es.restart", "Restart Nginx and PHP-FPM (and start Redis if it is down)"],
  ["es.sites", "List the WordPress sites on the server"],
  ["es.update", "Update EngineScript to latest version"],
  ["es.variables", "Open variables file in Nano (resets on update)"]
] as const;
