/**
 * Stryker configuration: changes one piece of the dashboard's source at a time and runs the tests;
 * a change that no test notices is printed. Run it locally with "npm run mutation"; CI does not run it.
 */
import process from "node:process";

// Windows: Vitest writes every path with an upper-case drive letter, and Stryker writes them as its
// working folder does. Started from c:\, Vitest finds no test for the changed files.
const folder = process.cwd();
process.chdir(folder[0].toUpperCase() + folder.slice(1));

/** @type {import("@stryker-mutator/api/core").PartialStrykerOptions} */
export default {
  mutate: [
    "control-panel-src/src/**/*.{ts,tsx}",
    "!control-panel-src/src/components/ui/**",
    "!control-panel-src/src/main.tsx",
  ],
  // What the tests read; everything else stays out of the copy they run in
  ignorePatterns: [
    "**",
    "!README.md",
    "!config/var/www/admin/control-panel/**",
    "!control-panel-src/**",
    "!package.json",
    "!scripts/functions/alias/**",
    "!scripts/install/alias/**",
    "!tests/**",
  ],
  testRunner: "vitest",
  vitest: { configFile: "control-panel-src/vite.config.mts" },
  concurrency: 5,
  incremental: true,
  incrementalFile: "coverage/stryker-incremental.json",
  // tests/js/contract.test.ts looks for this name
  tempDirName: "coverage/stryker",
  cleanTempDir: "always",
  reporters: ["clear-text", "progress", "html"],
  clearTextReporter: { allowColor: false },
  htmlReporter: { fileName: "coverage/mutation-js.html" },
};
