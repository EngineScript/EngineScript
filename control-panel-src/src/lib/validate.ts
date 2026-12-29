// Checks on values from the API. React inserts text as text, never as markup, so text needs no
// sanitizing; a URL does, because it becomes a link.

import type { Site } from "./types";

/** The URL when it is an http(s) one, otherwise the fallback. A relative URL needs a base. */
export function sanitizeUrl(input: unknown, fallback: string, base?: string): string {
  if (typeof input !== "string" || input.length > 2048) {
    return fallback;
  }
  // Only http: and https: pass, so javascript:, data:, and every other scheme give the fallback.
  try {
    const { protocol, href } = new URL(input, base);
    return protocol === "http:" || protocol === "https:" ? href : fallback;
  } catch {
    return fallback;
  }
}

/** Whether the API's record is a site with a plain domain name. */
export function isValidSite(site: unknown): site is Site {
  const domain = (site as Partial<Site> | null)?.domain;
  return typeof domain === "string" && domain.length < 255 && /^[a-zA-Z0-9.-]+$/.test(domain);
}

export const UNEXPECTED_ANSWER = "The server sent an unexpected answer";

/** The value when it is a list; otherwise an error, which the page shows. */
export function expectList(value: unknown): unknown[] {
  if (!Array.isArray(value)) {
    throw new TypeError(UNEXPECTED_ANSWER);
  }
  return value;
}

/** The value when it is an object or an array; otherwise an error, which the page shows. */
export function expectObject(value: unknown): object {
  if (typeof value !== "object" || value === null) {
    throw new TypeError(UNEXPECTED_ANSWER);
  }
  return value;
}
