/**
 * Renders the API's responses once per run, with the panel's own PHP (render-api.php), so the
 * tests read what a server sends. PHP must be on the PATH.
 */
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import type { TestProject } from "vitest/node";

export type ApiResponse = { status: number; body: string };
/** Scenario => "METHOD /api/path" => the response. */
export type Scenarios = Record<string, Record<string, ApiResponse>>;

declare module "vitest" {
  interface ProvidedContext {
    responses: Scenarios;
  }
}

export default function setup(project: TestProject) {
  const script = fileURLToPath(new URL("render-api.php", import.meta.url));
  // The tests run on a developer's machine and in CI, with the PHP that is installed there
  const output = execFileSync("php", ["-d", "display_errors=stderr", script], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }); // NOSONAR
  project.provide("responses", JSON.parse(output) as Scenarios);
}
