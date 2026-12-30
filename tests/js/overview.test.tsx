/**
 * The overview: services, uptime, and what the dashboard shows when the API fails.
 */
import { screen, waitFor, within } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { session } from "@/lib/api";
import { announcement, failure, json, openDashboard, rendered, responses, row } from "./helpers";

const service = (name: string) => within(document.querySelector<HTMLElement>(`[data-service="${name}"]`)!);

describe("loading", () => {
  it("loads only the overview, once per endpoint", async () => {
    const { calls } = openDashboard();
    await screen.findAllByText("Running");

    expect(calls.map(({ method, url }) => `${method} ${url}`).toSorted()).toEqual(["GET /api/monitoring/uptime/monitors", "GET /api/services/status"]);
    expect(calls.every(({ credentials }) => credentials === "include")).toBe(true);
    expect(screen.getByRole("heading", { level: 1 }).textContent).toBe("Overview");
    expect(screen.getByText("v12.28.2026-test")).toBeTruthy();
  });

  it("says what is loading until the data arrives", async () => {
    openDashboard();
    expect(screen.getByText("Loading service status")).toBeTruthy();
    expect(screen.getByText("Loading uptime")).toBeTruthy();
    expect(announcement()).toBe("");

    await waitFor(() => expect(screen.queryByText("Loading service status")).toBeNull());
    await waitFor(() => expect(screen.queryByText("Loading uptime")).toBeNull());
    expect(screen.queryByText("Uptime could not be loaded")).toBeNull();
  });

  it("lists the server commands", () => {
    openDashboard();
    expect(screen.getByText("es.update").nextElementSibling?.textContent).toBe("Update EngineScript to latest version");
  });
});

describe("services", () => {
  it("shows each service's state in words, and its version", async () => {
    openDashboard();
    await screen.findAllByText("Running");
    const services = rendered("running", "GET /api/services/status");

    for (const name of ["nginx", "php", "mysql", "redis"]) {
      expect(service(name).getByText(services[name].version)).toBeTruthy();
      expect(service(name).getByText("Running").dataset.stateBadge).toBe("good");
    }
    await waitFor(() => expect(announcement()).toBe("Service status loaded. Nginx: Running, PHP-FPM: Running, MariaDB: Running, Redis: Running"));
  });

  it("reads the services and the uptime out together", async () => {
    openDashboard({ api: responses["uptime-configured"] });
    await waitFor(() => expect(announcement()).toMatch(/Redis: Running/));
    expect(announcement()!.split(". ").toSorted()).toEqual(["Nginx: Running, PHP-FPM: Running, MariaDB: Running, Redis: Running", "Service status loaded", "Uptime: 1 of 3 down"]);
  });

  it("shows a stopped service, and one whose state could not be read or is missing", async () => {
    const services = { nginx: { online: true, version: "1.31.4" }, mysql: { online: false, version: "12.3.2" }, redis: { online: false, version: "Error" } };
    openDashboard({ api: { "GET /api/services/status": json(services) } });
    await screen.findByText("Running");

    expect(service("mysql").getByText("Stopped").dataset.stateBadge).toBe("bad");
    expect(service("redis").getByText("Unknown").dataset.stateBadge).toBe("neutral");
    expect(service("php").getByText("Unknown")).toBeTruthy();
    // The dot before the words has a color of its own for each state
    const dots = ["good", "bad", "neutral"].map((state) => document.querySelector(`[data-state-badge="${state}"] > span`)!.className.match(/\bbg-[\w-]+/)?.[0]);
    expect(new Set(dots.filter(Boolean)).size).toBe(3);
  });

  it("tells a stopped service from one that the server got no answer about", async () => {
    openDashboard({ api: responses["services-stopped"] });
    await waitFor(() => expect(announcement()).toMatch(/Nginx: Running, PHP-FPM: Running, MariaDB: Unknown, Redis: Stopped/));
  });
});

describe("uptime", () => {
  it("shows the setup steps without an UptimeRobot key", async () => {
    openDashboard();

    expect(await screen.findByText("UptimeRobot is not set up")).toBeTruthy();
    expect(screen.getByText("UPTIMEROBOT_API_KEY")).toBeTruthy();
    expect(screen.getByRole("link", { name: "UptimeRobot.com" }).parentElement!.textContent).toBe("Create a free account at UptimeRobot.com");
    expect(screen.queryByRole("table")).toBeNull();
  });

  it("shows each monitor, inserting names as text and linking only http(s) addresses", async () => {
    openDashboard({ api: responses["uptime-configured"] });
    const shop = await screen.findByRole("link", { name: "<b>Shop</b> & café" });

    expect(shop.getAttribute("href")).toBe("https://shop.example/");
    expect(shop.querySelector("b")).toBeNull();
    expect(row("Main site").getByText("99.98%")).toBeTruthy();
    expect(row("Main site").getByText("Uptime 99.98%")).toBeTruthy();
    expect(row("Main site").getByText("Up").dataset.stateBadge).toBe("good");
    expect(row("<b>Shop</b> & café").getByText("0.00%")).toBeTruthy();
    expect(row("<b>Shop</b> & café").getByText("Down").dataset.stateBadge).toBe("bad");
    expect(row("Blog").queryByRole("link")).toBeNull();
    expect(row("Blog").getByText("--")).toBeTruthy();
    expect(row("Blog").getByText("Paused").dataset.stateBadge).toBe("neutral");
    expect(screen.getByText("1 of 3 down").dataset.stateBadge).toBe("bad");
  });

  it.each([[8, "Last 24 hours, from UptimeRobot"], [9, "From UptimeRobot. Uptime figures are shown for up to 8 monitors."]])("with %i monitors says: %s", async (count, description) => {
    const monitors = Array.from({ length: count }, (_, index) => ({ name: `Site ${index}`, url: `https://${index}.example`, status: 2, uptime_day: null }));
    openDashboard({ api: { "GET /api/monitoring/uptime/monitors": json({ enabled: true, monitors }) } });
    await screen.findByText("All sites up");
    expect(screen.getByText(/UptimeRobot/).textContent).toBe(description);
  });

  it.each([
    [[2, 2], "All sites up", "good"],
    [[2, 0], "1 of 2 up", "neutral"],
    [[8, 9, 2], "2 of 3 down", "bad"]
  ])("sums up monitors with the states %j as %s", async (states, label, state) => {
    const monitors = states.map((status, index) => ({ name: `Site ${index}`, url: `https://${index}.example`, status, uptime_day: null }));
    openDashboard({ api: { "GET /api/monitoring/uptime/monitors": json({ enabled: true, monitors }) } });

    expect((await screen.findByText(label)).dataset.stateBadge).toBe(state);
    expect(screen.getAllByText("Unknown")).toHaveLength(states.length);
  });

  it.each([
    [{ url: "https://a.example" }, "https://a.example/", true],
    [{ name: "  ", url: "https://a.example" }, "https://a.example/", true],
    [{ name: "", url: "203.0.113.5" }, "203.0.113.5", false],
    [{ name: "", url: "" }, "Unnamed monitor", false],
    [{}, "Unnamed monitor", false]
  ])("names a monitor without a name by its address: %j as %s", async (monitor, name, linked) => {
    openDashboard({ api: { "GET /api/monitoring/uptime/monitors": json({ enabled: true, monitors: [{ ...monitor, status: 2 }] }) } });
    expect(await screen.findByText(name)).toBeTruthy();
    expect(row(name).queryByRole("link", { name }) !== null).toBe(linked);
  });

  it("keeps apart two monitors of the same address", async () => {
    const monitors = ["Website", "Ping"].map((name) => ({ name, url: "https://a.example", status: 2, uptime_day: null }));
    openDashboard({ api: { "GET /api/monitoring/uptime/monitors": json({ enabled: true, monitors }) } });
    await screen.findByText("Website");

    expect(row("Ping").getByRole("link")).toBeTruthy();
    // React reports rows that it cannot tell apart
    expect(console.error).not.toHaveBeenCalled();
  });

  it.each([["an empty list", responses["uptime-empty"]], ["no list", { "GET /api/monitoring/uptime/monitors": json({ enabled: true }) }]])("says when the account has no monitors: %s", async (_name, api) => {
    openDashboard({ api });
    expect(await screen.findByText("No monitors yet")).toBeTruthy();
  });

  it("shows UptimeRobot's own error", async () => {
    openDashboard({ api: { "GET /api/monitoring/uptime/monitors": json({ enabled: true, monitors: [], error: "UptimeRobot request limit reached; try again later" }) } });
    const message = await screen.findByText("UptimeRobot request limit reached; try again later");
    expect(message.previousElementSibling?.textContent).toBe("Uptime could not be loaded");
    expect(message.className).toContain("text-muted-foreground");
  });
});

describe("failures", () => {
  /** The browser's console has the error behind the message on the page. */
  const expectLogged = (cause: unknown) => expect(console.error).toHaveBeenCalledWith("Failed to load %s:", "/api/services/status", expect.objectContaining({ cause }));

  it.each([["rate-limited", "Rate limit exceeded"], ["no-session", "Session storage unavailable"]])("shows the API's own message: %s", async (name, message) => {
    openDashboard({ answer: ({ url }) => (url.includes("uptime") ? failure(name) : undefined) });

    expect(await screen.findByText("Uptime could not be loaded")).toBeTruthy();
    expect(screen.getByText(message)).toBeTruthy();
    expect(screen.queryByText("Loading uptime")).toBeNull();
  });

  it("says when the server cannot be reached", async () => {
    openDashboard({ answer: ({ url }) => (url.includes("services") ? Promise.reject(new TypeError("Failed to fetch")) : undefined) });
    expect(await screen.findByText("The server could not be reached")).toBeTruthy();
    expect(screen.queryByText("Failed to fetch")).toBeNull();
    expectLogged(new TypeError("Failed to fetch"));
  });

  it("shows the status when the API's error is not text", async () => {
    openDashboard({ api: { "GET /api/services/status": json({ error: { code: 1 } }, 500) } });
    expect(await screen.findByText("The server answered with error 500")).toBeTruthy();
  });

  it("shows the status of an error that is not the API's JSON", async () => {
    openDashboard({ answer: ({ url }) => (url.includes("services") ? new Response("<html>", { status: 502, statusText: "Bad Gateway" }) : undefined) });
    expect(await screen.findByText("The server answered with error 502")).toBeTruthy();
  });

  it("shows an answer that is not JSON, or not an object, as an error", async () => {
    openDashboard({ answer: ({ url }) => new Response(url.includes("services") ? "<html>" : "null") });

    await waitFor(() => expect(screen.getAllByText("The server sent an unexpected answer")).toHaveLength(2));
    expectLogged(expect.any(SyntaxError));
  });

  it("says when a request runs out of time", async () => {
    session.timeLimitMs = 50;
    openDashboard({
      answer: ({ url, signal }) => (url.includes("services") ? new Promise((_resolve, reject) => signal!.addEventListener("abort", () => reject(signal!.reason))) : undefined)
    });
    expect(await screen.findByText("The server did not answer within 0.05 seconds")).toBeTruthy();
    expectLogged(expect.objectContaining({ name: "TimeoutError" }));
  });

  it("keeps the navigation when a page cannot be drawn", async () => {
    const { goTo } = openDashboard({ api: { "GET /api/services/status": json({ nginx: { online: true, version: { not: "text" } } }) } });
    expect(await screen.findByText("This page could not be shown")).toBeTruthy();

    await goTo("System");
    expect(await screen.findByText("Kernel")).toBeTruthy();
  });

  it("replaces an error with the data after a refresh", async () => {
    let fail = true;
    const { user } = openDashboard({ answer: ({ url }) => (fail && url.includes("services") ? failure("rate-limited") : undefined) });
    await screen.findByText("Service status could not be loaded");
    fail = false;
    await user.click(screen.getByRole("button", { name: "Refresh" }));

    expect(await screen.findAllByText("Running")).toHaveLength(4);
    expect(screen.queryByText("Service status could not be loaded")).toBeNull();
  });
});
