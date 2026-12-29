// EngineScript Admin Dashboard - API client
// Handles all communication with the panel's PHP API (docs/api.md).

import type { ApiPath } from "./types";
import { expectObject, UNEXPECTED_ANSWER } from "./validate";

// The API's answer when the CSRF token does not belong to the session (api.php)
export const CSRF_ERROR = "Invalid or missing CSRF token";

/** The page's connection to the API. The tests give each test a new one. */
export const session = {
  /**
   * Longer than the server's own budget (20 seconds for commands and for UptimeRobot), so the
   * server answers first whenever it can.
   */
  timeLimitMs: 30_000,
  csrfToken: null as string | null
};

/** GET requests under way: components that need the same data share one request. */
const pendingRequests = new Map<string, Promise<unknown>>();

/**
 * fetch() with the session cookie and a time limit. Rejects with an error that says whether the
 * server could not be reached or did not answer in time.
 */
async function request(endpoint: ApiPath, options: RequestInit): Promise<Response> {
  const signal = AbortSignal.timeout(session.timeLimitMs);
  try {
    // Every caller passes a fixed path of this site's API (the ApiPath type). The rule's ID
    // differs between rule packs, so the suppression names none.
    // nosemgrep
    return await fetch(endpoint, { ...options, credentials: "include", signal });
  } catch (error) {
    // Only the time limit aborts this signal. WebKit rejects with its own AbortError rather
    // than the signal's TimeoutError, so the signal is checked, not the error.
    if (signal.aborted) {
      throw new Error(`The server did not answer within ${session.timeLimitMs / 1000} seconds`, { cause: error });
    }
    throw new Error("The server could not be reached", { cause: error });
  }
}

/** The "error" field of an error response's JSON, or null. Reads a clone, so the body stays readable. */
async function errorOf(response: Response): Promise<string | null> {
  try {
    const payload = await response.clone().json();
    return typeof payload?.error === "string" ? payload.error : null;
  } catch {
    return null;
  }
}

/**
 * The JSON of a successful response; for an error status, a rejection with the API's own error
 * message, or the status when the body is not the API's JSON (nginx's error pages).
 */
async function readPayload(response: Response): Promise<unknown> {
  if (!response.ok) {
    throw new Error((await errorOf(response)) ?? `The server answered with error ${response.status}`);
  }
  try {
    return await response.json();
  } catch (error) {
    throw new Error(UNEXPECTED_ANSWER, { cause: error });
  }
}

/** The session's CSRF token, loaded on first use; null when it cannot be loaded, and the server then refuses the POST. */
async function loadCsrfToken(): Promise<string | null> {
  if (!session.csrfToken) {
    try {
      const payload = expectObject(await getApiData("/api/csrf-token")) as { csrf_token?: string };
      session.csrfToken = payload.csrf_token ?? null;
    } catch (error) {
      console.error("Failed to load the CSRF token:", error);
    }
  }
  return session.csrfToken;
}

/** Send one POST with the session's CSRF token, loading the token first if needed. */
async function post(endpoint: ApiPath, data: unknown): Promise<Response> {
  const token = await loadCsrfToken();
  return request(endpoint, {
    method: "POST",
    headers: { "Content-Type": "application/json", ...(token ? { "X-CSRF-Token": token } : {}) },
    body: JSON.stringify(data)
  });
}

/** The message of anything that was thrown. */
export function messageOf(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

/**
 * GET an API endpoint and return its JSON. Any failure (a network error, a timeout, an error
 * status, or invalid JSON) rejects, with the API's own error message when it sent one. GET
 * requests change nothing, so they carry no CSRF token.
 */
export function getApiData(endpoint: ApiPath): Promise<unknown> {
  const pending = pendingRequests.get(endpoint);
  if (pending) {
    return pending;
  }
  const started = (async () => {
    try {
      return await readPayload(await request(endpoint, { method: "GET" }));
    } finally {
      pendingRequests.delete(endpoint);
    }
  })();
  pendingRequests.set(endpoint, started);
  return started;
}

/** POST to an API endpoint and return its JSON; failures reject as in getApiData. */
export async function postApiData(endpoint: ApiPath, data: unknown): Promise<unknown> {
  let response = await post(endpoint, data);

  // The session ended (for example after the page sat idle) and its token with it: the server
  // refused the request before acting on it, so load the new session's token and send it once
  // more. Nothing else is retried, a network failure least of all.
  if (response.status === 403 && (await errorOf(response)) === CSRF_ERROR) {
    session.csrfToken = null;
    response = await post(endpoint, data);
  }

  return readPayload(response);
}
