/**
 * The System, Sites, and Tools pages.
 */
import { act, screen, waitFor, within } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { announcement, failure, held, json, openDashboard, rendered, responses, row } from "./helpers";

const FILE_MANAGER = "https://admin.example.test/tinyfilemanager/tinyfilemanager.php";

describe("a page that is loading", () => {
  const pages = [
    ["Sites", "/api/sites", "Loading sites", "Sites could not be loaded"],
    ["System", "/api/system/info", "Loading system information", "System information could not be loaded"],
    ["Tools", "/api/cache/status", "Loading cache status", "Cache status could not be loaded"]
  ];

  it.each(pages)("%s says so in place of data, until the data arrives", async (page, path, loading, failed) => {
    const { answer, finish } = held(path, responses.running[`GET ${path}`]);
    const { goTo } = openDashboard({ answer });
    await goTo(page);

    expect(screen.getByText(loading)).toBeTruthy();
    expect(document.querySelectorAll("main div[aria-hidden=\"true\"]")).toHaveLength(3);
    expect(document.querySelector("main table, main dl, [data-cache]")).toBeNull();
    expect(screen.queryByText("No WordPress sites")).toBeNull();
    finish();
    await waitFor(() => expect(screen.queryByText(loading)).toBeNull());
    expect(screen.queryByText(failed)).toBeNull();
  });

  it.each(pages)("%s stops saying so after a failure", async (page, path, loading, failed) => {
    const { goTo } = openDashboard({ api: { [`GET ${path}`]: json({ error: "Endpoint not found" }, 404) } });
    await goTo(page);

    expect(await screen.findByText(failed)).toBeTruthy();
    expect(screen.queryByText(loading)).toBeNull();
    expect(console.error).toHaveBeenCalledWith("Failed to load %s:", path, expect.any(Error));
  });

  it.each(pages)("%s reads a failure out with its reason, and says what to try", async (page, path, _loading, failed) => {
    const { goTo } = openDashboard({ api: { [`GET ${path}`]: json({ error: "Endpoint not found" }, 404) } });
    await goTo(page);

    await waitFor(() => expect(announcement()).toContain(`${failed}. Endpoint not found`));
    expect(screen.getByText("es.debug").parentElement!.textContent).toBe("Try again in a minute. If it keeps failing, run es.debug on the server.");
  });

  it("reads nothing out about Adminer, whose failure the page does not show", async () => {
    const { goTo } = openDashboard({ api: { "GET /api/tools/status": json({ error: "Endpoint not found" }, 404), "GET /api/tools/filemanager/status": json({ error: "Endpoint not found" }, 404) } });
    await goTo("Tools");
    await waitFor(() => expect(announcement()).toMatch(/Navigated to Tools page. File Manager status could not be loaded. Endpoint not found$/));
  });

  it("shares one request between two loads, and reads the answer out once", async () => {
    const { answer, finish } = held("/api/system/info", responses.running["GET /api/system/info"]);
    const { count, goTo, user } = openDashboard({ answer });
    await goTo("System");
    await user.click(screen.getByRole("button", { name: "Refresh" }));
    await waitFor(() => expect(announcement()).toMatch(/System page/));
    finish();

    await waitFor(() => expect(announcement()).toBe("System information loaded"));
    expect(count("/api/system/info")).toBe(1);
  });

  it.each([
    ["data", responses.running["GET /api/sites"]],
    ["failure", json({ error: "Endpoint not found" }, 404)]
  ])("does not have its %s read out once another page is open", async (_what, response) => {
    const { answer, finish } = held("/api/sites", response);
    const { goTo } = openDashboard({ answer });
    await goTo("Sites");
    await goTo("System");
    finish();

    await waitFor(() => expect(announcement()).toMatch(/System information loaded/));
    expect(announcement()).not.toMatch(/WordPress site|Sites could not be loaded/);
  });
});

describe("the system page", () => {
  it("shows the system information", async () => {
    const { goTo } = openDashboard();
    await goTo("System");
    const info = rendered("running", "GET /api/system/info");

    for (const [label, value] of [["Operating system", info.os], ["Kernel", info.kernel], ["Network", info.network]]) {
      expect((await screen.findByText(label)).nextElementSibling?.textContent).toBe(value);
    }
    await waitFor(() => expect(announcement()).toMatch(/System information loaded$/));
  });

  it("shows a value the server could not read as Unknown", async () => {
    const { goTo } = openDashboard({ api: { "GET /api/system/info": json({ os: "", kernel: "7.0.0" }) } });
    await goTo("System");
    expect(await screen.findAllByText("Unknown")).toHaveLength(2);
  });

  it("offers Retry after a failure", async () => {
    let fail = true;
    const { goTo, user } = openDashboard({ answer: ({ url }) => (fail && url === "/api/system/info" ? failure("no-session") : undefined) });
    await goTo("System");
    await screen.findByText("System information could not be loaded");
    fail = false;
    await user.click(screen.getByRole("button", { name: "Retry" }));

    expect(await screen.findByText("Kernel")).toBeTruthy();
  });

  it("asks again with every Retry", async () => {
    const { count, goTo, user } = openDashboard({ api: { "GET /api/system/info": json({ error: "Endpoint not found" }, 404) } });
    await goTo("System");
    for (const requests of [2, 3]) {
      await user.click(await screen.findByRole("button", { name: "Retry" }));
      await waitFor(() => expect(count("/api/system/info")).toBe(requests));
    }
  });

  it("asks again when a Retry and the automatic refresh come together", async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    const { count, goTo } = openDashboard({ api: { "GET /api/system/info": json({ error: "Endpoint not found" }, 404) } });
    await goTo("System");
    const retry = await screen.findByRole("button", { name: "Retry" });
    act(() => {
      vi.advanceTimersByTime(5 * 60 * 1000);
      retry.click();
    });
    await waitFor(() => expect(count("/api/system/info")).toBe(2));
  });

  it.each(["7", "\"text\"", "null"])("shows an answer that is no object as an error: %s", async (body) => {
    const { goTo } = openDashboard({ api: { "GET /api/system/info": { status: 200, body } } });
    await goTo("System");
    expect(await screen.findByText("The server sent an unexpected answer")).toBeTruthy();
  });
});

describe("the sites page", () => {
  it("shows each valid site with its WordPress version and SSL", async () => {
    const { goTo } = openDashboard();
    await goTo("Sites");
    await screen.findByRole("table");
    const sites = rendered("running", "GET /api/sites").filter(({ domain }: { domain: string }) => /^[a-zA-Z0-9.-]+$/.test(domain));

    expect(screen.getAllByRole("row")).toHaveLength(sites.length + 1);
    expect(screen.queryByText("No WordPress sites")).toBeNull();
    expect(row(sites[0].domain).getByText(sites[0].wp_version)).toBeTruthy();
    expect(row(sites[0].domain).getByText(`WordPress ${sites[0].wp_version}`)).toBeTruthy();
    expect(row(sites[0].domain).getByText("Enabled").dataset.stateBadge).toBe("good");
    expect(row("shop.example").getAllByText("Unknown").at(-1)!.dataset.stateBadge).toBe("neutral");
    await waitFor(() => expect(announcement()).toMatch(new RegExp(`${sites.length} WordPress sites loaded$`)));
  });

  it("keeps one row per record when two name the same domain", async () => {
    const site = (domain: string) => ({ domain, wp_version: "7.0.1", ssl_status: "Enabled" });
    const [a, b] = [site("a.example"), site("b.example")];
    let sites = [a, b];
    const { goTo, user } = openDashboard({ answer: ({ url }) => (url === "/api/sites" ? new Response(JSON.stringify(sites)) : undefined) });
    await goTo("Sites");
    await screen.findByText("a.example");
    for (const next of [[b, a, a], [a, b], [b, a, a], [a, b]]) {
      sites = next;
      await user.click(screen.getByRole("button", { name: "Refresh" }));
      await waitFor(() => expect(screen.getAllByRole("row")).toHaveLength(next.length + 1));
    }
    // React reports rows that it cannot tell apart
    expect(console.error).not.toHaveBeenCalled();
  });

  it.each([{}, { error: "text" }])("shows an answer that is not a list as an error: %j", async (answer) => {
    const { goTo } = openDashboard({ api: { "GET /api/sites": json(answer) } });
    await goTo("Sites");
    expect(await screen.findByText("Sites could not be loaded")).toBeTruthy();
    expect(screen.getByText("The server sent an unexpected answer")).toBeTruthy();
    expect(screen.queryByText("No WordPress sites")).toBeNull();
  });

  it("leaves out a site whose name is not a domain, and inserts no markup", async () => {
    const { goTo } = openDashboard({ api: responses["sites-markup"] });
    await goTo("Sites");

    expect(await screen.findByText("good.example")).toBeTruthy();
    expect(screen.getAllByRole("row")).toHaveLength(2);
    expect(screen.getByText("<b>6.8</b>")).toBeTruthy();
    expect(document.querySelector("td b, td img")).toBeNull();
    await waitFor(() => expect(announcement()).toMatch(/1 WordPress site loaded$/));
  });

  it("leaves out records without a usable domain, and shows missing values as Unknown", async () => {
    const longest = `${"a".repeat(250)}.com`;
    const records = [null, {}, { domain: 123 }, { domain: `a${longest}` }, { domain: longest }, { domain: "bare.example" }];
    const { goTo } = openDashboard({ api: { "GET /api/sites": json(records) } });
    await goTo("Sites");

    expect(await screen.findByText(longest)).toBeTruthy();
    expect(screen.getAllByRole("row")).toHaveLength(3);
    expect(row("bare.example").getAllByText("Unknown")).toHaveLength(2);
    expect(row("bare.example").getByText("WordPress Unknown")).toBeTruthy();
  });

  it("says that there are no sites", async () => {
    const { goTo } = openDashboard({ api: { "GET /api/sites": json([]) } });
    await goTo("Sites");

    expect(await screen.findByText("No WordPress sites")).toBeTruthy();
    expect(screen.queryByRole("table")).toBeNull();
    await waitFor(() => expect(announcement()).toMatch(/No WordPress sites found$/));
  });

  it("shows a failure", async () => {
    const { goTo } = openDashboard({ answer: ({ url }) => (url === "/api/sites" ? failure("not-found") : undefined) });
    await goTo("Sites");
    expect(await screen.findByText("Sites could not be loaded")).toBeTruthy();
    expect(screen.queryByText("No WordPress sites")).toBeNull();
  });
});

describe("tools", () => {
  it("says that the file manager is being checked until its state arrives", async () => {
    const { answer, finish } = held("/api/tools/filemanager/status", json({ available: true, config_exists: true, version: "2.6" }));
    const { goTo } = openDashboard({ answer });
    await goTo("Tools");

    expect(screen.getByText("Checking status…")).toBeTruthy();
    finish();
    expect(await screen.findByText("Available, v2.6")).toBeTruthy();
  });

  it.each([
    ["both", { adminer: true, phpmyadmin: true }, ["/phpmyadmin/", "/adminer/"]],
    ["phpMyAdmin only", { adminer: false, phpmyadmin: true }, ["/phpmyadmin/"]],
    ["neither", { adminer: false, phpmyadmin: false }, []],
    ["what is there by default when the server does not say", {}, ["/phpmyadmin/"]]
  ])("links to the optional tools that are installed: %s", async (_what, installed, links) => {
    const { answer, finish } = held("/api/tools/status", json(installed));
    const { goTo } = openDashboard({ answer });
    const optional = () => screen.getAllByRole("link").map((link) => link.getAttribute("href")).filter((href) => href === "/phpmyadmin/" || href === "/adminer/");
    await goTo("Tools");
    expect(optional()).toEqual(["/phpmyadmin/"]);
    finish();
    await waitFor(() => expect(optional()).toEqual(links));
  });

  it.each([
    [json({ available: true, config_exists: true, version: "2.6" }), "Available, v2.6"],
    [json({ available: true, config_exists: true, version: "Unknown" }), "Available"],
    [json({ available: true, config_exists: false, version: "2.6" }), "Unavailable"],
    [json({ available: false, config_exists: true }), "Unavailable"],
    [json({ error: "Endpoint not found" }, 404), "Status could not be loaded"]
  ])("shows the file manager's state below its description: %j", async (response, status) => {
    const { goTo } = openDashboard({ api: { "GET /api/tools/filemanager/status": response } });
    await goTo("Tools");
    expect((await screen.findByText(status)).previousElementSibling?.textContent).toBe("Browse and manage files");
  });

  it.each([
    ["/files/tinyfilemanager.php", "https://admin.example.test/files/tinyfilemanager.php"],
    ["https://files.example.test/", "https://files.example.test/"],
    ["http://files.example.test/", "http://files.example.test/"],
    [`https://a.example/${"a".repeat(2030)}`, `https://a.example/${"a".repeat(2030)}`],
    ["javascript:alert(1)", FILE_MANAGER],
    ["data:text/html,<script>alert(1)</script>", FILE_MANAGER],
    ["http://[", FILE_MANAGER],
    [`https://a.example/${"a".repeat(2031)}`, FILE_MANAGER],
    [undefined, FILE_MANAGER]
  ])("links the file manager only to an http(s) address: %s", async (url, href) => {
    const { goTo } = openDashboard({ api: { "GET /api/tools/filemanager/status": json({ available: true, config_exists: true, version: "2.6", url }) } });
    await goTo("Tools");
    await screen.findByText("Available, v2.6");

    expect(screen.getByRole<HTMLAnchorElement>("link", { name: /File Manager/ }).href).toBe(href);
  });

  it("opens every tool in a new tab without access to this one", async () => {
    const { goTo } = openDashboard({ api: { "GET /api/tools/status": json({ adminer: false, phpmyadmin: true }) } });
    await goTo("Tools");
    const links = within(screen.getByRole("main")).getAllByRole("link");

    expect(links.map((link) => link.getAttribute("href"))).toEqual(["/phpmyadmin/", "/phpinfo/", "/phpsysinfo/", "/tinyfilemanager/tinyfilemanager.php", "https://uptimerobot.com/"]);
    expect(links.every((link) => link.getAttribute("target") === "_blank" && link.getAttribute("rel") === "noopener noreferrer")).toBe(true);
  });
});
