/**
 * Clearing the caches, and the CSRF token it needs.
 */
import { act, screen, waitFor, within } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { failure, held, json, openDashboard, rendered, responses, toasts } from "./helpers";

const cache = (type: string) => within(document.querySelector<HTMLElement>(`[data-cache="${type}"]`)!);

describe("caches", () => {
  it("shows what each cache holds", async () => {
    const status = { redis: { available: true, used_memory_human: "18.42M" }, fastcgi: { available: true, size: "212M" }, opcache: { available: true, statistics: { num_cached_scripts: 0 } } };
    const { goTo } = openDashboard({ api: { "GET /api/cache/status": json(status) } });
    await goTo("Tools");

    expect(await screen.findByText("18.42M used")).toBeTruthy();
    expect(cache("fastcgi").getByText("FastCGI")).toBeTruthy();
    expect(cache("fastcgi").getByText("212M on disk")).toBeTruthy();
    expect(cache("opcache").getByText("0 scripts")).toBeTruthy();
  });

  it.each([
    [1, "1 script"],
    [64283, "64,283 scripts"],
    [null, "Available"]
  ])("counts %s cached scripts in words", async (count, text) => {
    const status = { opcache: { available: true, statistics: { num_cached_scripts: count } } };
    const { goTo } = openDashboard({ api: { "GET /api/cache/status": json(status) } });
    await goTo("Tools");
    await waitFor(() => expect(cache("opcache").getByText(text)).toBeTruthy());
  });

  it("says when the size of the FastCGI cache could not be read", async () => {
    const { goTo } = openDashboard({ api: { "GET /api/cache/status": json({ fastcgi: { available: true, size: "Unknown" } }) } });
    await goTo("Tools");
    expect(await screen.findByText("Size unknown")).toBeTruthy();
  });

  it("shows the reason a cache is not available", async () => {
    const status = { redis: { available: false, reason: "Unable to connect to Redis", used_memory_human: "1M" }, fastcgi: { available: true }, opcache: { available: true } };
    const { goTo } = openDashboard({ api: { "GET /api/cache/status": json(status) } });
    await goTo("Tools");

    expect(await screen.findByText("Unable to connect to Redis")).toBeTruthy();
    expect(cache("fastcgi").getByText("Available")).toBeTruthy();
    expect(cache("opcache").getByText("Available")).toBeTruthy();
  });

  it("still offers to clear when the status cannot be loaded, and calls a missing cache unavailable", async () => {
    let answer = json({ error: "Endpoint not found" }, 404);
    const { goTo, user } = openDashboard({ answer: ({ url }) => (url === "/api/cache/status" ? new Response(answer.body, { status: answer.status }) : undefined) });
    await goTo("Tools");
    await screen.findByText("Cache status could not be loaded");
    expect(cache("redis").getByRole("button", { name: "Clear Redis" })).toBeTruthy();

    answer = json({});
    await user.click(screen.getByRole("button", { name: "Refresh" }));
    await waitFor(() => expect(cache("redis").getByText("Unavailable")).toBeTruthy());
  });

  it("clears one: disables the buttons meanwhile, reports it, loads the status again, and keeps focus", async () => {
    let finish: (() => void) | undefined;
    const { calls, count, goTo, user } = openDashboard({
      answer: ({ method }) => (method === "POST" ? new Promise((resolve) => { finish = () => resolve(new Response("{\"success\":true}")); }) : undefined)
    });
    await goTo("Tools");
    const button = await screen.findByRole("button", { name: "Clear Redis" });
    await user.click(button);

    expect(button.getAttribute("aria-disabled")).toBe("true");
    expect(screen.getByRole("button", { name: "Clear all" }).getAttribute("aria-disabled")).toBe("true");
    await waitFor(() => expect(finish).toBeDefined());
    await user.click(button);
    finish!();
    await screen.findByText("Redis cleared");

    expect(button.getAttribute("aria-disabled")).not.toBe("true");
    expect(document.activeElement).toBe(button);
    expect(toasts()[0].dataset.type).toBe("success");
    await waitFor(() => expect(count("/api/cache/status")).toBe(2));
    expect(count("/api/cache/clear", "POST")).toBe(1);
    expect(calls.find(({ method }) => method === "POST")!.body).toEqual({ types: ["redis"] });
  });

  it("clears all three with the all button", async () => {
    const { calls, goTo, user } = openDashboard({ api: { "POST /api/cache/clear redis,fastcgi,opcache": json({ success: true }) } });
    await goTo("Tools");
    await user.click(screen.getByRole("button", { name: "Clear all" }));

    expect(await screen.findByText("All caches cleared")).toBeTruthy();
    expect(calls.find(({ method }) => method === "POST")!.body).toEqual({ types: ["redis", "fastcgi", "opcache"] });
  });

  it("keeps two reports apart, and loads the status again after each", async () => {
    // The PHP that renders the responses has no OPcache to clear
    const { count, goTo, user } = openDashboard({ api: { "POST /api/cache/clear opcache": json({ success: true }) } });
    await goTo("Tools");
    for (const name of ["Redis", "OPcache"]) {
      await user.click(await screen.findByRole("button", { name: `Clear ${name}` }));
      await screen.findByText(`${name} cleared`);
    }
    expect(toasts()).toHaveLength(2);
    await waitFor(() => expect(count("/api/cache/status")).toBe(3));
  });

  it("loads the status again when a clear and the automatic refresh come together", async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    const { answer, finish } = held("/api/cache/clear", json({ success: true }));
    const { count, goTo, user } = openDashboard({ answer });
    await goTo("Tools");
    await user.click(await screen.findByRole("button", { name: "Clear Redis" }));
    await waitFor(() => expect(count("/api/cache/clear", "POST")).toBe(1));
    await act(async () => {
      vi.advanceTimersByTime(5 * 60 * 1000);
      finish();
      await vi.advanceTimersByTimeAsync(0);
    });
    await screen.findByText("Redis cleared");
    await waitFor(() => expect(count("/api/cache/status")).toBe(2));
  });

  it("reports a failed clear, and loads the status again", async () => {
    const { count, goTo, user } = openDashboard({ api: { "POST /api/cache/clear redis": responses.failures["POST /api/cache/clear redis"] } });
    await goTo("Tools");
    await user.click(await screen.findByRole("button", { name: "Clear Redis" }));

    expect(await screen.findByText("Redis could not be cleared")).toBeTruthy();
    expect(toasts()[0].dataset.type).toBe("error");
    await waitFor(() => expect(count("/api/cache/status")).toBe(2));
  });

  it.each([
    [["redis"], "Redis could not be cleared. Everything else was cleared."],
    [["redis", "opcache"], "Redis and OPcache could not be cleared. Everything else was cleared."],
    [["redis", "fastcgi", "opcache"], "Redis, FastCGI, and OPcache could not be cleared"]
  ])("names the caches that failed when all are cleared: %j", async (failed, message) => {
    const results = Object.fromEntries(["redis", "fastcgi", "opcache"].map((type) => [type, { success: !failed.includes(type) }]));
    const { goTo, user } = openDashboard({ api: { "POST /api/cache/clear redis,fastcgi,opcache": json({ success: false, results }) } });
    await goTo("Tools");
    await user.click(screen.getByRole("button", { name: "Clear all" }));
    expect(await screen.findByText(message)).toBeTruthy();
    expect(toasts()).toHaveLength(1);
  });

  it("counts a cache that the answer leaves out as not cleared", async () => {
    const { goTo, user } = openDashboard({ api: { "POST /api/cache/clear redis,fastcgi,opcache": json({ success: false, results: { redis: { success: true } } }) } });
    await goTo("Tools");
    await user.click(screen.getByRole("button", { name: "Clear all" }));
    expect(await screen.findByText("FastCGI and OPcache could not be cleared. Everything else was cleared.")).toBeTruthy();
  });

  it("reports an answer to a clear that is not JSON", async () => {
    const { goTo, user } = openDashboard({ answer: ({ method }) => (method === "POST" ? new Response("<html>") : undefined) });
    await goTo("Tools");
    await user.click(await screen.findByRole("button", { name: "Clear Redis" }));
    expect(await screen.findByText("The server sent an unexpected answer")).toBeTruthy();
  });

  it("reports a clear that did not reach the server, and leaves the status as it is", async () => {
    const { count, goTo, user } = openDashboard({ answer: ({ method }) => (method === "POST" ? Promise.reject(new TypeError("Failed to fetch")) : undefined) });
    await goTo("Tools");
    await user.click(await screen.findByRole("button", { name: "Clear Redis" }));

    expect(await screen.findByText("The server could not be reached")).toBeTruthy();
    expect(toasts()[0].dataset.type).toBe("error");
    expect(count("/api/cache/status")).toBe(1);
  });

  it.each([[{ success: false }], [{ success: "yes" }], [{}], [null]])("reports a clear as failed when the server answers %j", async (body) => {
    const { goTo, user } = openDashboard({ api: { "POST /api/cache/clear redis": json(body) } });
    await goTo("Tools");
    await user.click(await screen.findByRole("button", { name: "Clear Redis" }));
    expect(await screen.findByText("Redis could not be cleared")).toBeTruthy();
  });
});

describe("the CSRF token", () => {
  async function clearRedis(answer?: (posts: number) => Response | undefined) {
    let posts = 0;
    const panel = openDashboard({
      answer: ({ method }) => {
        if (method !== "POST") {
          return undefined;
        }
        posts += 1;
        return answer?.(posts);
      }
    });
    await panel.goTo("Tools");
    const clear = async () => panel.user.click(await screen.findByRole("button", { name: "Clear Redis" }));
    await clear();
    return { ...panel, clear };
  }

  it("is loaded on first use, sent with every POST, and used again", async () => {
    const { calls, clear, count } = await clearRedis();
    await screen.findByText("Redis cleared");
    await clear();
    await waitFor(() => expect(count("/api/cache/clear", "POST")).toBe(2));
    const token = rendered("running", "GET /api/csrf-token").csrf_token;

    expect(count("/api/csrf-token")).toBe(1);
    for (const { headers } of calls.filter(({ method }) => method === "POST")) {
      expect(headers).toEqual({ "Content-Type": "application/json", "X-CSRF-Token": token });
    }
  });

  it("is loaded again, and the POST sent once more, after the session ended", async () => {
    const { count } = await clearRedis((posts) => (posts === 1 ? failure("csrf-refused") : undefined));

    expect(await screen.findByText("Redis cleared")).toBeTruthy();
    expect(count("/api/cache/clear", "POST")).toBe(2);
    expect(count("/api/csrf-token")).toBe(2);
  });

  it("is not tried a third time", async () => {
    const { count } = await clearRedis(() => failure("csrf-refused"));

    expect(await screen.findByText("Invalid or missing CSRF token")).toBeTruthy();
    expect(count("/api/cache/clear", "POST")).toBe(2);
  });

  it.each([
    ["another failure", () => failure("rate-limited"), "Rate limit exceeded"],
    ["another refusal", () => new Response("{\"error\":\"Forbidden\"}", { status: 403 }), "Forbidden"],
    ["the same message with another status", () => new Response("{\"error\":\"Invalid or missing CSRF token\"}", { status: 400 }), "Invalid or missing CSRF token"]
  ])("does not repeat a POST after %s", async (_name, answer, message) => {
    const { count } = await clearRedis(answer);

    expect(await screen.findByText(message)).toBeTruthy();
    expect(count("/api/cache/clear", "POST")).toBe(1);
  });

  it("is left out when it cannot be loaded, and the server decides", async () => {
    const { calls, goTo, user } = openDashboard({ answer: ({ url }) => (url === "/api/csrf-token" ? failure("no-session") : undefined) });
    await goTo("Tools");
    await user.click(await screen.findByRole("button", { name: "Clear Redis" }));
    await screen.findByText("Redis cleared");

    expect(calls.find(({ method }) => method === "POST")!.headers).toEqual({ "Content-Type": "application/json" });
    expect(console.error).toHaveBeenCalledWith("Failed to load the CSRF token:", expect.any(Error));
  });
});
