/**
 * What surrounds the pages: refreshing, the theme, the navigation, and the menu of narrow screens.
 */
import { act, screen, waitFor, within } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { announcement, failure, openDashboard, toasts } from "./helpers";

describe("refreshing", () => {
  afterEach(() => vi.useRealTimers());

  const icon = () => screen.getByRole("button", { name: "Refresh" }).querySelector("svg")!;

  it("loads the current page's data at once with the button, and keeps the old data meanwhile", async () => {
    const { count, user } = openDashboard();
    await screen.findAllByText("Running");
    expect(icon().getAttribute("class")).not.toContain("spin");
    await user.click(screen.getByRole("button", { name: "Refresh" }));

    expect(screen.getAllByText("Running")).toHaveLength(4);
    expect(icon().getAttribute("class")).toContain("spin");
    await waitFor(() => expect(count("/api/services/status")).toBe(2));
    expect(count("/api/sites")).toBe(0);
  });

  it("loads it every five minutes and shows when", async () => {
    vi.useFakeTimers({ now: new Date("2026-11-14T10:00:00Z") });
    const { count, unmount } = openDashboard();
    const updated = () => document.querySelector("time")!.dateTime;
    expect(document.querySelector("time")).toBeNull();
    await act(() => vi.advanceTimersByTimeAsync(5 * 60 * 1000 - 1));
    expect(count("/api/services/status")).toBe(1);
    expect(updated()).toBe("2026-11-14T10:00:00.000Z");
    expect(document.querySelector("time")!.parentElement!.textContent).toMatch(/^Updated \d/);

    await act(() => vi.advanceTimersByTimeAsync(1));
    expect(count("/api/services/status")).toBe(2);
    expect(updated()).toBe("2026-11-14T10:05:00.000Z");

    unmount();
    await vi.advanceTimersByTimeAsync(10 * 60 * 1000);
    expect(count("/api/services/status")).toBe(2);
  });

  it("waits in a background tab, and loads once when it is opened again", async () => {
    vi.useFakeTimers();
    const hidden = vi.spyOn(document, "hidden", "get").mockReturnValue(true);
    const { count, unmount } = openDashboard();
    const show = async (visible: boolean) => {
      hidden.mockReturnValue(!visible);
      document.dispatchEvent(new Event("visibilitychange"));
      await act(() => vi.advanceTimersByTimeAsync(0));
    };
    await act(() => vi.advanceTimersByTimeAsync(4 * 60 * 1000));
    await show(true);
    expect(count("/api/services/status")).toBe(1);

    await show(false);
    await act(() => vi.advanceTimersByTimeAsync(60 * 60 * 1000));
    expect(count("/api/services/status")).toBe(1);
    await show(true);
    expect(count("/api/services/status")).toBe(2);
    await show(false);
    await show(true);
    expect(count("/api/services/status")).toBe(2);

    await show(false);
    await vi.advanceTimersByTimeAsync(5 * 60 * 1000);
    unmount();
    hidden.mockReturnValue(false);
    document.dispatchEvent(new Event("visibilitychange"));
    await vi.advanceTimersByTimeAsync(0);
    expect(count("/api/services/status")).toBe(2);
  });

  it("leaves no timer and no listener behind when the dashboard is closed", async () => {
    vi.useFakeTimers();
    const hidden = vi.spyOn(document, "hidden", "get").mockReturnValue(true);
    const { unmount } = openDashboard();
    // At that moment a refresh waits for the tab, and a message waits to be read out
    await act(() => vi.advanceTimersByTimeAsync(5 * 60 * 1000));
    act(() => screen.getByRole("link", { name: "Tools" }).click());
    unmount();
    expect(vi.getTimerCount()).toBe(0);

    hidden.mockClear();
    document.dispatchEvent(new Event("visibilitychange"));
    expect(hidden).not.toHaveBeenCalled();
  });

  it("shows when the open page last loaded, not when a refresh failed", async () => {
    vi.useFakeTimers({ now: new Date("2026-11-14T10:00:00Z"), shouldAdvanceTime: true });
    let fail = false;
    const { goTo, user } = openDashboard({ answer: ({ url }) => (fail && url !== "/api/sites" ? failure("rate-limited") : undefined) });
    await screen.findAllByText("Running");
    const first = document.querySelector("time")!.dateTime;
    fail = true;
    vi.setSystemTime(new Date("2026-11-14T10:03:00Z"));
    await user.click(screen.getByRole("button", { name: "Refresh" }));
    await screen.findByText("Service status could not be loaded");
    expect(document.querySelector("time")!.dateTime).toBe(first);

    await goTo("System");
    await screen.findByText("System information could not be loaded");
    expect(document.querySelector("time")).toBeNull();
    await goTo("Sites");
    await screen.findByRole("table");
    expect(document.querySelector("time")!.dateTime).toMatch(/^2026-11-14T10:03/);
  });

  it("removes a report after five seconds", async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    const { goTo, user } = openDashboard();
    await goTo("Tools");
    await user.click(await screen.findByRole("button", { name: "Clear Redis" }));
    await screen.findByText("Redis cleared");
    await act(() => vi.advanceTimersByTimeAsync(4000));
    expect(toasts()).toHaveLength(1);

    await act(() => vi.advanceTimersByTimeAsync(2000));
    expect(toasts()).toHaveLength(0);
  });
});

describe("theme", () => {
  const { classList } = document.documentElement;

  it("follows the system until one is chosen, and remembers the choice", async () => {
    const { user } = openDashboard({ prefersDark: true });
    const icon = () => screen.getByRole("button", { name: "Toggle dark/light theme" }).querySelector("svg")!.classList;
    expect([...classList]).toEqual(["dark"]);
    expect(icon().contains("lucide-sun")).toBe(true);

    await user.click(screen.getByRole("button", { name: "Toggle dark/light theme" }));
    expect([...classList]).toEqual(["light"]);
    expect(icon().contains("lucide-moon")).toBe(true);
    expect(localStorage.getItem("dashboard-theme")).toBe("light");
    await user.click(screen.getByRole("button", { name: "Toggle dark/light theme" }));
    expect(localStorage.getItem("dashboard-theme")).toBe("dark");
  });

  it("switches without the browser's storage, and forgets the choice", async () => {
    vi.stubGlobal("localStorage", {
      getItem() { throw new DOMException("Access is denied for this document.", "SecurityError"); },
      setItem() { throw new DOMException("Access is denied for this document.", "SecurityError"); },
      clear() {}
    });
    const { user } = openDashboard({ prefersDark: true });
    expect([...classList]).toEqual(["dark"]);
    await user.click(screen.getByRole("button", { name: "Toggle dark/light theme" }));
    expect([...classList]).toEqual(["light"]);
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("gives the browser's own bars the page's background", async () => {
    const metas = ["light", "dark"].map((scheme) => Object.assign(document.createElement("meta"), { name: "theme-color", content: scheme }));
    const other = Object.assign(document.createElement("meta"), { name: "robots", content: "noindex" });
    const style = document.createElement("style");
    style.textContent = ":root { --background: #fafafa; } .dark { --background: #111111; }";
    document.head.append(...metas, other, style);
    const { user } = openDashboard({ prefersDark: true });
    expect(metas.map(({ content }) => content)).toEqual(["#111111", "#111111"]);

    await user.click(screen.getByRole("button", { name: "Toggle dark/light theme" }));
    expect(metas.map(({ content }) => content)).toEqual(["#fafafa", "#fafafa"]);
    expect(other.content).toBe("noindex");
    for (const element of [...metas, other, style]) {
      element.remove();
    }
  });

  it.each([["dark", false, "dark"], ["light", true, "light"], ["purple", true, "dark"], ["purple", false, "light"]])("with %s saved and a dark system: %s, is %s", (saved, prefersDark, expected) => {
    localStorage.setItem("dashboard-theme", saved);
    openDashboard({ prefersDark });
    expect([...classList]).toEqual([expected]);
  });
});

describe("navigation", () => {
  const current = () => document.querySelector<HTMLElement>("[aria-current=\"page\"]")!.dataset.page;

  it("shows the chosen page, marks it, goes to its top, and announces it", async () => {
    const { count, goTo } = openDashboard();
    await goTo("Tools");

    expect(screen.getByRole("heading", { level: 1 }).textContent).toBe("Tools");
    expect(document.title).toBe("Tools - EngineScript Admin Dashboard");
    expect(current()).toBe("tools");
    expect(scrollTo).toHaveBeenCalledWith(0, 0);
    expect(count("/api/cache/status")).toBe(1);
    await waitFor(() => expect(announcement()).toMatch(/Navigated to Tools page/));
    expect(document.querySelector("[data-announcer]")!.getAttribute("aria-live")).toBe("polite");
  });

  it("links to each page, and leaves a click with a modifier key to the browser", () => {
    openDashboard();
    const links = within(screen.getByRole("navigation")).getAllByRole("link");
    expect(links.map((link) => link.getAttribute("href"))).toEqual(["#overview", "#sites", "#system", "#tools"]);

    const click = (init: MouseEventInit) => {
      const event = new MouseEvent("click", { ...init, bubbles: true, cancelable: true });
      // jsdom would follow the link in this tab
      let handled = false;
      const last = (reached: Event) => {
        handled = reached.defaultPrevented;
        reached.preventDefault();
      };
      addEventListener("click", last, { once: true });
      act(() => {
        links[1].dispatchEvent(event);
      });
      return handled;
    };
    for (const key of ["ctrlKey", "metaKey", "shiftKey", "altKey"]) {
      expect(click({ [key]: true }), key).toBe(false);
      expect(current(), key).toBe("overview");
    }
    expect(click({})).toBe(true);
    expect(current()).toBe("sites");
  });

  it("has a first link that moves focus to the content and keeps the address", async () => {
    const { goTo, user } = openDashboard();
    await goTo("Tools");
    (document.activeElement as HTMLElement).blur();
    await user.tab();
    expect(document.activeElement!.textContent).toBe("Skip to content");
    await user.keyboard("{Enter}");

    expect(document.activeElement).toBe(screen.getByRole("main"));
    expect(location.hash).toBe("#tools");
  });

  it("names the page in the address, and opens it again after a reload", async () => {
    const { goTo, unmount } = openDashboard();
    expect(location.hash).toBe("");
    await goTo("Tools");
    expect(location.hash).toBe("#tools");

    unmount();
    openDashboard();
    expect(screen.getByRole("heading", { level: 1 }).textContent).toBe("Tools");
    expect(current()).toBe("tools");
  });

  it("opens the overview for an address that names no page", () => {
    history.replaceState(null, "", "#settings");
    openDashboard();
    expect(current()).toBe("overview");
  });

  it("goes back and forward with the browser's buttons, and counts a page chosen twice once", async () => {
    const { goTo } = openDashboard();
    await goTo("Sites");
    await goTo("Tools");
    const { length } = history;
    await goTo("Tools");
    expect(history).toHaveLength(length);

    vi.mocked(scrollTo).mockClear();
    history.back();
    await waitFor(() => expect(current()).toBe("sites"));
    expect(scrollTo).toHaveBeenCalledWith(0, 0);
    await waitFor(() => expect(announcement()).toMatch(/Navigated to Sites page/));
    history.back();
    await waitFor(() => expect(current()).toBe("overview"));
    history.forward();
    await waitFor(() => expect(current()).toBe("sites"));
  });

  it("stops following the address when the dashboard is closed", () => {
    const { unmount } = openDashboard();
    unmount();
    vi.mocked(scrollTo).mockClear();
    dispatchEvent(new PopStateEvent("popstate"));
    expect(scrollTo).not.toHaveBeenCalled();
  });

  it("follows arrows and digits while focus is in the navigation", async () => {
    const { user } = openDashboard();
    screen.getByRole("link", { name: "Overview" }).focus();
    for (const [key, page] of [["{ArrowRight}", "sites"], ["4", "tools"], ["{ArrowRight}", "overview"], ["{ArrowLeft}", "tools"], ["1", "overview"], ["5", "overview"], ["x", "overview"]]) {
      await user.keyboard(key);
      expect(current(), key).toBe(page);
      expect((document.activeElement as HTMLElement).dataset.page, key).toBe(page);
    }
  });

  it("keeps the browser from scrolling on a key it uses, and reads out only the last page", async () => {
    openDashboard();
    const link = screen.getByRole("link", { name: "Overview" });
    const event = new KeyboardEvent("keydown", { key: "ArrowRight", bubbles: true, cancelable: true });
    act(() => {
      link.dispatchEvent(event);
    });
    expect(event.defaultPrevented).toBe(true);
    await waitFor(() => expect(announcement()).toMatch(/WordPress sites loaded/));

    // Nothing waits between the click and the check, so no timer can fill the region again first
    act(() => screen.getByRole("link", { name: "Tools" }).click());
    expect(announcement()).toBe("");
    await waitFor(() => expect(announcement()).toBe("Navigated to Tools page"));
  });

  it("ignores them elsewhere, and leaves combinations and other keys to the browser", async () => {
    const { user } = openDashboard();
    screen.getByRole("button", { name: "Refresh" }).focus();
    await user.keyboard("{ArrowRight}2");
    expect(current()).toBe("overview");

    const link = screen.getByRole("link", { name: "Overview" });
    for (const init of [{ key: "F5" }, { key: "2", altKey: true }, { key: "2", ctrlKey: true }, { key: "ArrowRight", metaKey: true }, { key: "2", shiftKey: true }]) {
      const event = new KeyboardEvent("keydown", { ...init, bubbles: true, cancelable: true });
      act(() => {
        link.dispatchEvent(event);
      });
      expect(event.defaultPrevented, JSON.stringify(init)).toBe(false);
    }
    expect(current()).toBe("overview");
  });
});

describe("the menu of narrow screens", () => {
  async function openMenu() {
    const panel = openDashboard();
    const button = screen.getByRole("button", { name: "Navigation menu" });
    await panel.user.click(button);
    return { ...panel, button, menu: await screen.findByRole("dialog", { name: "EngineScript" }) };
  }

  it("reports its state, and Escape closes it and gives focus back", async () => {
    const { button, user } = await openMenu();
    expect(button.getAttribute("aria-expanded")).toBe("true");
    await user.keyboard("{Escape}");

    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    expect(button.getAttribute("aria-expanded")).toBe("false");
    await waitFor(() => expect(document.activeElement).toBe(button));
  });

  it("closes when a page is chosen, and with its close button", async () => {
    const { button, menu, user } = await openMenu();
    await user.click(within(menu).getByRole("link", { name: "Sites" }));
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    expect(screen.getByRole("heading", { level: 1 }).textContent).toBe("Sites");

    await user.click(button);
    await user.click(await screen.findByRole("button", { name: "Close menu" }));
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  });
});

describe("a failure outside the pages", () => {
  it("shows a message in place of the dashboard, not an empty page", async () => {
    const { user } = openDashboard();
    await screen.findAllByText("Running");
    // What a browser extension or a translation does: it replaces the text that React inserts beside
    const button = screen.getByRole("button", { name: "Refresh" });
    button.textContent = "Aktualisieren";
    await user.click(button);

    const message = await screen.findByRole("alert");
    expect(message.textContent).toBe("The dashboard stopped workingReload the dashboard to try again. The browser's console has the details.");
    expect(screen.queryByRole("navigation")).toBeNull();
  });
});
