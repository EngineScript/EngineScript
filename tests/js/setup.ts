/** What jsdom lacks, and a clean page for every test. */
import { cleanup } from "@testing-library/react";
import { toast } from "sonner";
import { afterEach, beforeEach, vi } from "vitest";
import { session } from "@/lib/api";

const { timeLimitMs } = session;

beforeEach(() => {
  vi.stubGlobal("scrollTo", vi.fn());
  // Each failure the dashboard shows is also logged; the tests check what it shows
  vi.spyOn(console, "error").mockImplementation(() => {});
});

afterEach(() => {
  toast.dismiss();
  cleanup();
  vi.useRealTimers();
  localStorage.clear();
  history.replaceState(null, "", "/");
  document.documentElement.className = "";
  Object.assign(session, { timeLimitMs, csrfToken: null });
});
