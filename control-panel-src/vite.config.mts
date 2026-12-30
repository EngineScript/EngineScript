import { spawnSync } from "node:child_process";
import { appendFileSync, readFileSync, rmSync } from "node:fs";
import { resolve } from "node:path";
import tailwindcss from "@tailwindcss/vite";
import react from "@vitejs/plugin-react";
import type { Plugin } from "vite";
import { defineConfig } from "vitest/config";

const SOURCE = import.meta.dirname;
const REPOSITORY = resolve(SOURCE, "..");
// The folder that servers get. The panel's PHP lives here too, so a build replaces only
// index.html and assets/.
const PANEL = resolve(REPOSITORY, "config/var/www/admin/control-panel");

// The licenses of the bundled packages ask that their text goes with them
const LICENSES = "assets/licenses.txt";
const FONT_PACKAGES = ["@fontsource-variable/ibm-plex-sans", "@fontsource/ibm-plex-mono"];

/**
 * Sonner adds its stylesheet to the page with an inline <style>, which the panel's Content
 * Security Policy refuses. src/index.css imports the same stylesheet, so the call is removed; a
 * Sonner release without the call to remove fails the build.
 */
function withoutSonnerInlineStyle(): Plugin {
  return {
    name: "without-sonner-inline-style",
    apply: "build",
    transform: {
      filter: { id: /[/\\]sonner[/\\]dist[/\\]index\.mjs$/ },
      handler(code) {
        const calls = code.match(/^__insertCSS\(.*\);$/gm) ?? [];
        if (calls.length !== 1) {
          throw new Error(`Expected one __insertCSS() call in Sonner, found ${calls.length}; see withoutSonnerInlineStyle in vite.config.mts.`);
        }
        return { code: code.replace(calls[0], ""), map: null };
      }
    }
  };
}

/** Replaces the last build, and gives the page the version that the installer fills in. */
function panelFiles(): Plugin {
  return {
    name: "panel-files",
    apply: "build",
    buildStart() {
      rmSync(resolve(PANEL, "assets"), { recursive: true, force: true });
    },
    transformIndexHtml: {
      order: "post",
      // A changed address makes browsers load the new files after an update. data-cfasync keeps
      // Cloudflare's Rocket Loader away from the script.
      handler: (html) => html
        .replaceAll(/(src|href)="(\/assets\/dashboard\.(?:js|css))"/g, "$1=\"$2?v={ES_DASHBOARD_VER}\"")
        .replace("<script type=\"module\"", "<script type=\"module\" data-cfasync=\"false\"")
        .replaceAll(/ +>/g, ">")
    },
    // Vite lists the licenses of the JavaScript only
    writeBundle() {
      // nosemgrep: javascript.lang.correctness.no-replaceall.no-replaceall -- Node.js runs this, not a browser
      const fonts = FONT_PACKAGES.map((name) => `\n## ${name} (font)\n\n${readFileSync(resolve(REPOSITORY, "node_modules", name, "LICENSE"), "utf8").replaceAll("\r\n", "\n").trim()}\n`);
      appendFileSync(resolve(PANEL, LICENSES), fonts.join(""));
    }
  };
}

/**
 * Windows: started from a path with a lower-case drive letter (c:\), Vitest loads its own runtime
 * twice, as c: and as C:, and every test file fails with "Vitest failed to find the runner". It is
 * already loaded when it reads this file, so the same command runs again from the upper-case path.
 * Can go once Vitest is fixed: https://github.com/vitest-dev/vitest/issues/11872
 */
function restartVitestFromUpperCaseDrive() {
  const [, cli = "", ...options] = process.argv;
  if (process.platform !== "win32" || !/^[a-z]:.*[/\\]vitest\.mjs$/.test(cli)) {
    return;
  }
  const { error, status } = spawnSync(process.execPath, [...process.execArgv, cli[0].toUpperCase() + cli.slice(1), ...options], { stdio: "inherit" });
  if (error) {
    throw error;
  }
  process.exit(status ?? 1);
}

restartVitestFromUpperCaseDrive();

export default defineConfig({
  root: SOURCE,
  publicDir: false,
  plugins: [react(), tailwindcss(), withoutSonnerInlineStyle(), panelFiles()],
  resolve: { alias: { "@": resolve(SOURCE, "src") } },
  build: {
    outDir: PANEL,
    emptyOutDir: false,
    // Fonts stay files: the policy has no data: source
    assetsInlineLimit: 0,
    modulePreload: { polyfill: false },
    license: { fileName: LICENSES },
    rolldownOptions: {
      output: {
        entryFileNames: "assets/dashboard.js",
        assetFileNames: ({ names }) => names.some((name) => name.endsWith(".css")) ? "assets/dashboard.css" : "assets/[name][extname]",
        codeSplitting: false
      }
    }
  },
  test: {
    root: REPOSITORY,
    include: ["tests/js/**/*.test.{ts,tsx}"],
    globalSetup: "tests/js/render-responses.ts",
    setupFiles: "tests/js/setup.ts",
    environment: "jsdom",
    environmentOptions: { jsdom: { url: "https://admin.example.test/" } },
    restoreMocks: true,
    unstubGlobals: true,
    coverage: {
      // Every source file counts, also one that no test loads
      include: ["control-panel-src/src/**/*.{ts,tsx}"],
      reportsDirectory: resolve(REPOSITORY, "coverage"),
      // The mutation tests keep their reports and saved results in the same folder
      clean: false,
      reporter: ["text", "lcovonly"],
      thresholds: { lines: 95, branches: 90, functions: 95 }
    }
  }
});
