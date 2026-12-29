/**
 * Opens the dashboard as an administrator sees it, with API responses from the panel's PHP.
 */
import { render, screen, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { inject, vi } from "vitest";
import { App } from "@/app";
import type { ApiResponse } from "./render-responses";

export const responses = inject("responses");

export type Call = { method: string; url: string; headers: Record<string, string>; body: { types?: string[] } | null; credentials?: string; signal?: AbortSignal | null };

/** Answers a request before the rendered responses do; undefined passes it on. */
type Answer = (call: Call) => Response | Promise<Response> | undefined;

type Options = { api?: Record<string, ApiResponse>; answer?: Answer; prefersDark?: boolean };

const toResponse = ({ body, status }: ApiResponse) => new Response(body, { status, headers: { "Content-Type": "application/json; charset=UTF-8" } });

/** One of the API's failures, by its name in render-api.php. */
export const failure = (name: string) => toResponse(responses.failures[name]);

/** A response with this JSON. */
export const json = (value: unknown, status = 200): ApiResponse => ({ status, body: JSON.stringify(value) });

/** The JSON body of a rendered response. */
export const rendered = (scenario: string, key: string) => JSON.parse(responses[scenario][key].body);

/** The table row with this name. */
export const row = (name: string) => within(screen.getByText(name).closest("tr")!);

/** What screen readers were told last. */
export const announcement = () => document.querySelector("[data-announcer]")!.textContent;

export const toasts = () => [...document.querySelectorAll<HTMLElement>("[data-sonner-toast][data-removed=\"false\"]")];

/** Keeps the answer for one path back until finish() is called. */
export function held(path: string, response: ApiResponse) {
  let finish = () => {};
  const wait = new Promise<void>((resolve) => {
    finish = resolve;
  });
  const answer: Answer = ({ url }) => (url === path ? wait.then(() => toResponse(response)) : undefined);
  return { answer, finish };
}

/** Put the rendered responses behind fetch(), and record every call. */
export function stubApi({ api = {}, answer }: Options = {}): Call[] {
  const table = { ...responses.running, ...api };
  const calls: Call[] = [];
  vi.stubGlobal("fetch", async (url: string, init: RequestInit = {}) => {
    const body = typeof init.body === "string" ? JSON.parse(init.body) : null;
    const call: Call = { method: init.method ?? "GET", url, headers: { ...(init.headers as Record<string, string>) }, body, credentials: init.credentials, signal: init.signal };
    calls.push(call);
    const custom = answer?.(call);
    if (custom !== undefined) {
      return custom;
    }
    const key = `${call.method} ${url}${body?.types ? ` ${body.types.join(",")}` : ""}`;
    return toResponse(table[key] ?? json({ error: "Endpoint not found" }, 404));
  });
  return calls;
}

export function stubColorScheme(dark: boolean) {
  vi.stubGlobal("matchMedia", (query: string) => ({ matches: dark && query.includes("dark"), media: query, addEventListener() {}, removeEventListener() {} }));
}

export function openDashboard(options: Options = {}) {
  const calls = stubApi(options);
  stubColorScheme(options.prefersDark ?? false);
  const user = userEvent.setup({ advanceTimers: (ms) => (vi.isFakeTimers() ? vi.advanceTimersByTime(ms) : undefined) });
  const view = render(<App version="v12.28.2026-test" />);
  const count = (url: string, method = "GET") => calls.filter((call) => call.url === url && call.method === method).length;
  const goTo = (page: string) => user.click(screen.getByRole("link", { name: page }));
  return { ...view, calls, count, goTo, user };
}
