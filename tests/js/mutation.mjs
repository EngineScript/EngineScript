/**
 * What the tests need when Stryker runs them ("npm run mutation").
 *
 * Stryker puts all its changes into one copy of the scripts, each behind a condition, and says through
 * a global variable which one is on. It runs the tests in a copy of the repository under coverage/.
 * In an ordinary test run both functions change nothing.
 */

/**
 * Give a jsdom window Stryker's state: a script that runs in the window does not see Node's globals.
 *
 * @param {Window} window The window the script is going to run in.
 */
export function shareMutant(window) {
  const state = globalThis.__stryker__;
  if (state) {
    // Stryker's own code in the changed script would do this with process.env, which a window lacks.
    state.activeMutant ??= process.env.__STRYKER_ACTIVE_MUTANT__;
    window.__stryker__ = state;
  }
}

/**
 * The repository's own copy of a file, for the tests that read a script's text.
 *
 * @param {URL} url URL of the file next to the running tests.
 * @return {URL} The same file outside Stryker's copy of the repository.
 */
export function originalFile(url) {
  return new URL(url.href.replace(/\/coverage\/stryker\/[^/]+\//, "/"));
}
