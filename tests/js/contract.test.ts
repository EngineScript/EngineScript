/**
 * Contract tests: the dashboard's source, the built page, the API, and the server's commands agree.
 */
import { existsSync, readdirSync, readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { CSRF_ERROR } from "@/lib/api";
import { MAX_UPTIME_MONITORS } from "@/lib/types";
import { COMMANDS } from "@/pages/commands";
import { rendered } from "./helpers";

const PANEL = "config/var/www/admin/control-panel";
// Stryker runs the tests in a copy of the repository whose source holds its changes; read the original
const SOURCE = path.join(process.cwd().replace(/[/\\]coverage[/\\]stryker[/\\].*$/, ""), "control-panel-src/src");
const read = (file: string) => readFileSync(file, "utf8");
const source = readdirSync(SOURCE, { recursive: true, encoding: "utf8" })
  .filter((file) => /\.tsx?$/.test(file))
  .map((file) => read(path.join(SOURCE, file)))
  .join("\n");

/** Every route in the Router's table, with its method. */
const routes = new Map([...read(`${PANEL}/classes/Router.php`).matchAll(/'(\/[a-z/-]+)' => \[\s*self::(GET|POST)/g)].map(([, route, method]) => [`/api${route}`, method]));

describe("endpoints", () => {
  it("every endpoint the dashboard calls is a route, with the method the Router allows", () => {
    const gets = [...source.matchAll(/(?:useApi<[^(]+>|getApiData)\("([^"]+)"/g)].map(([, endpoint]) => endpoint);
    const posts = [...source.matchAll(/postApiData\("([^"]+)"/g)].map(([, endpoint]) => endpoint);

    expect(routes.size).toBe(10);
    expect(gets.toSorted()).toEqual(["/api/cache/status", "/api/csrf-token", "/api/monitoring/uptime/monitors", "/api/services/status", "/api/sites", "/api/system/info", "/api/tools/filemanager/status", "/api/tools/status"]);
    expect(posts).toEqual(["/api/cache/clear"]);
    expect(gets.every((endpoint) => routes.get(endpoint) === "GET")).toBe(true);
    expect(posts.every((endpoint) => routes.get(endpoint) === "POST")).toBe(true);
  });
});

describe("response fields", () => {
  it.each([
    ["running", "GET /api/services/status", ["nginx.version", "nginx.online", "php.version", "php.online", "mysql.version", "mysql.online", "redis.version", "redis.online"]],
    ["running", "GET /api/system/info", ["os", "kernel", "network"]],
    ["running", "GET /api/tools/status", ["adminer", "phpmyadmin"]],
    ["running", "GET /api/tools/filemanager/status", ["available", "config_exists", "url", "version"]],
    ["running", "GET /api/cache/status", ["redis.available", "redis.used_memory_human", "fastcgi.available", "opcache.available"]],
    ["running", "GET /api/csrf-token", ["csrf_token"]],
    ["running", "GET /api/sites", ["0.domain", "0.wp_version", "0.ssl_status"]],
    ["running", "GET /api/monitoring/uptime/monitors", ["enabled"]],
    ["uptime-configured", "GET /api/monitoring/uptime/monitors", ["enabled", "monitors.0.name", "monitors.0.url", "monitors.0.status", "monitors.0.status_text", "monitors.0.uptime_day"]]
  ])("%s: %s has every field the dashboard reads", (scenario, key, fields) => {
    for (const field of fields) {
      expect(rendered(scenario, key)).toHaveProperty(field);
      expect(source).toContain(field.split(".").at(-1));
    }
  });

  it("the dashboard names the number of monitors that the server reads uptime figures for", () => {
    expect(read(`${PANEL}/classes/UptimeRobotAPI.php`)).toContain(`MAX_UPTIME_MONITORS = ${MAX_UPTIME_MONITORS};`);
  });

  it("the CSRF error the dashboard recognizes is the one the server sends", () => {
    expect(rendered("failures", "csrf-refused").error).toBe(CSRF_ERROR);
  });
});

describe("the built page", () => {
  const page = new DOMParser().parseFromString(read(`${PANEL}/index.html`), "text/html");
  const attribute = (selector: string, name: string) => page.querySelector(selector)?.getAttribute(name);

  it("loads its own files, with the version that the installer fills in", () => {
    expect(attribute("script", "src")).toBe("/assets/dashboard.js?v={ES_DASHBOARD_VER}");
    expect(attribute("script", "data-cfasync")).toBe("false");
    expect(attribute("link[rel=\"stylesheet\"]", "href")).toBe("/assets/dashboard.css?v={ES_DASHBOARD_VER}");
    expect(attribute("meta[name=\"dashboard-version\"]", "content")).toBe("{ES_DASHBOARD_VER}");
    expect(page.querySelectorAll("script")).toHaveLength(1);
  });

  it("loads its text font early, from the address the stylesheet uses", () => {
    const font = attribute("link[rel=\"preload\"]", "href")!;
    expect(existsSync(`${PANEL}${font}`)).toBe(true);
    expect(read(`${PANEL}/assets/dashboard.css`)).toContain(`url(${font})`);
  });

  it("is not translated by the browser, which would break it", () => {
    expect(attribute("head > meta[name=\"google\"]", "content")).toBe("notranslate");
    expect(page.documentElement.getAttribute("translate")).toBe("no");
  });

  it("allows nothing from other sites and nothing inline", () => {
    expect(attribute("meta[http-equiv=\"Content-Security-Policy\"]", "content")).toBe("default-src 'self'; object-src 'none'; base-uri 'none'; form-action 'none'");
    expect(page.querySelector("style, [style]")).toBeNull();
    expect(read(`${PANEL}/assets/dashboard.css`)).not.toMatch(/url\(["']?(?:data:|https?:|\/\/)/);
  });

  it("carries the licenses of what it bundles", () => {
    const licenses = read(`${PANEL}/assets/licenses.txt`);
    const { dependencies } = JSON.parse(read("package.json")) as { dependencies: Record<string, string> };
    for (const name of Object.keys(dependencies)) {
      expect(licenses).toContain(`## ${name} `);
    }
  });
});

describe("the server commands", () => {
  const installed = [...read("scripts/install/alias/enginescript-alias-install.sh").matchAll(/^install_exec_command "(es\.[a-z-]+)"/gm)].map(([, name]) => name);

  it("are the ones EngineScript installs, every one of them", () => {
    expect(installed).toContain("es.menu");
    expect(COMMANDS.map(([name]) => name)).toEqual(installed);
  });

  it("are the ones in the README and in es.help", () => {
    const readme = [...read("README.md").matchAll(/^\|\*\*`(es\.[a-z-]+)`\*\*\|/gm)].map(([, name]) => name);
    const help = [...read("scripts/functions/alias/alias-help.sh").matchAll(/^(es\.[a-z-]+) +- /gm)].map(([, name]) => name);
    expect(readme).toEqual(installed);
    expect(help).toEqual(installed);
  });
});
