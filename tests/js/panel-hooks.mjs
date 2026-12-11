/**
 * Module resolution hook for the dashboard tests.
 *
 * The installer replaces {ES_DASHBOARD_VER} in dashboard.js's import URLs
 * (./modules/api.js?v={ES_DASHBOARD_VER}), so each install loads fresh modules.
 * The tests import the repository's own dashboard.js with ?v=<version>, which
 * lets coverage measure the real files, and this hook gives its imports that
 * version: every page load still gets fresh modules, as an installed copy does.
 * The files run exactly as they are on disk.
 */

const PLACEHOLDER = "{ES_DASHBOARD_VER}";

/** The control panel's directory, as a file URL. */
const PANEL_URL = new URL("../../config/var/www/admin/control-panel/", import.meta.url).href;

/**
 * Replace the dashboard version placeholder in an import URL with the importer's version.
 *
 * @param {string}   specifier   - The import URL as written.
 * @param {Object}   context     - Node's resolve context, with the importer's URL.
 * @param {Function} nextResolve - Node's next resolve step.
 * @return {Promise<Object>} The resolved module.
 */
export async function resolve(specifier, context, nextResolve) {
  if (!specifier.includes(PLACEHOLDER) || !context.parentURL) {
    return nextResolve(specifier, context);
  }

  const version = new URL(context.parentURL).searchParams.get("v");
  if (!version) {
    // Without a version every page load would share one set of modules.
    throw new Error(`${context.parentURL} imports ${specifier} without a ?v= version to put in its place.`);
  }

  return nextResolve(specifier.replaceAll(PLACEHOLDER, version), context);
}

/**
 * Load the panel's scripts as ES modules.
 *
 * The browser loads them as modules (type="module"). The repository's
 * package.json declares no module type, so Node would otherwise detect the
 * format of each file and warn that the package does not declare it.
 *
 * @param {string}   url      - The module's URL.
 * @param {Object}   context  - Node's load context.
 * @param {Function} nextLoad - Node's next load step.
 * @return {Promise<Object>} The loaded module.
 */
export async function load(url, context, nextLoad) {
  const { pathname } = new URL(url);
  if (url.startsWith(PANEL_URL) && pathname.endsWith(".js")) {
    return nextLoad(url, { ...context, format: "module" });
  }

  return nextLoad(url, context);
}
