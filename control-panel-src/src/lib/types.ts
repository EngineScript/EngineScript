// The API's paths and the fields of its responses that the dashboard reads (docs/api.md).
// Everything from the API is checked or given a fallback where it is shown.

export type ApiPath =
  | "/api/cache/clear"
  | "/api/cache/status"
  | "/api/csrf-token"
  | "/api/monitoring/uptime/monitors"
  | "/api/services/status"
  | "/api/sites"
  | "/api/system/info"
  | "/api/tools/filemanager/status"
  | "/api/tools/status";

export type Service = { online: boolean; version?: string };

export type Site = { domain: string; wp_version?: string; ssl_status?: string };

export type SystemInfo = { os?: string; kernel?: string; network?: string };

export type Monitor = {
  name?: string;
  url?: string;
  /** UptimeRobot's code: 2 is up, 8 and 9 are down, 0 is paused. */
  status?: number;
  status_text?: string;
  /** The last day's uptime in percent (0 included), or null without data. */
  uptime_day?: number | null;
};

/** The API reads uptime figures only for accounts with up to this many monitors (UptimeRobotAPI.php). */
export const MAX_UPTIME_MONITORS = 8;

export type UptimeMonitors = { enabled: boolean; monitors?: Monitor[]; error?: string };

export type FileManagerStatus = { available: boolean; config_exists: boolean; version?: string; url?: string };

type Cache = { available: boolean; reason?: string };

export type CacheStatus = {
  redis?: Cache & { used_memory_human?: string };
  fastcgi?: Cache & { size?: string };
  opcache?: Cache & { statistics?: { num_cached_scripts?: number } };
};
