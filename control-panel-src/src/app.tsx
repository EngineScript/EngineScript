import { useCallback, useEffect, useMemo, useState } from "react";
import { MoonIcon, RefreshCwIcon, SunIcon } from "lucide-react";
import { ErrorBoundary } from "@/components/feedback";
import { MobileMenu, Sidebar, SkipLink } from "@/components/navigation";
import { Button } from "@/components/ui/button";
import { Toaster } from "@/components/ui/sonner";
import { AnnounceContext, useAnnouncer } from "@/hooks/use-announce";
import { LoadedContext } from "@/hooks/use-api";
import { useTheme } from "@/hooks/use-theme";
import { PAGES, pageInAddress, type PageId } from "@/lib/pages";
import { OverviewPage } from "@/pages/overview";
import { SitesPage } from "@/pages/sites";
import { SystemPage } from "@/pages/system";
import { ToolsPage } from "@/pages/tools";

const REFRESH_INTERVAL_MS = 5 * 60 * 1000;

const PAGE_COMPONENTS = { overview: OverviewPage, sites: SitesPage, system: SystemPage, tools: ToolsPage };

/**
 * The page's data is loaded again when the count changes: every few minutes, and with reload. A tab
 * in the background waits, and loads once when it is opened again.
 */
function useRefresh(): [number, () => void] {
  const [count, setCount] = useState(0);
  const reload = useCallback(() => setCount((last) => last + 1), []);

  useEffect(() => {
    let due = false;
    const loadWhenVisible = () => {
      if (due && !document.hidden) {
        due = false;
        reload();
      }
    };
    const timer = setInterval(() => {
      due = true;
      loadWhenVisible();
    }, REFRESH_INTERVAL_MS);
    document.addEventListener("visibilitychange", loadWhenVisible);
    return () => {
      clearInterval(timer);
      document.removeEventListener("visibilitychange", loadWhenVisible);
    };
  }, [reload]);

  return [count, reload];
}

/** When the open page's data last loaded, or null before that, and the function that notes it. */
function useUpdated(page: PageId): [Date | null, () => void] {
  const [updated, setUpdated] = useState<{ page: PageId; at: Date } | null>(null);
  const note = useCallback(() => setUpdated({ page, at: new Date() }), [page]);
  return [updated?.page === page ? updated.at : null, note];
}

/**
 * The page on the screen and the function that opens another one. The address names the page, so it
 * is still there after a reload, and the browser's Back and Forward buttons move between pages.
 */
function usePage(announce: (message: string) => void): [PageId, (next: PageId) => void] {
  const [page, setPage] = useState(pageInAddress);
  const show = useCallback((next: PageId) => {
    setPage(next);
    scrollTo(0, 0);
    const label = PAGES.find(({ id }) => id === next)?.label;
    announce(`Navigated to ${label} page`);
  }, [announce]);

  useEffect(() => {
    const onPopState = () => show(pageInAddress());
    addEventListener("popstate", onPopState);
    return () => removeEventListener("popstate", onPopState);
  }, [show]);

  const navigate = (next: PageId) => {
    if (next !== page) {
      history.pushState(null, "", `#${next}`);
    }
    show(next);
  };
  return [page, navigate];
}

function Dashboard({ version }: { version: string }) {
  const [theme, toggleTheme] = useTheme();
  const [announcement, announce] = useAnnouncer();
  const [page, navigate] = usePage(announce);
  const [count, reload] = useRefresh();
  const [updatedAt, noteUpdate] = useUpdated(page);
  const title = useMemo(() => PAGES.find(({ id }) => id === page)?.label, [page]);
  const Page = PAGE_COMPONENTS[page];

  useEffect(() => {
    document.title = `${title} - EngineScript Admin Dashboard`;
  }, [title]);

  const navigation = { page, onNavigate: navigate, version };

  return (
    <AnnounceContext value={announce}>
      <SkipLink />
      <div className="flex min-h-svh">
        <Sidebar {...navigation} />
        <div className="min-w-0 flex-1">
          <header className="flex min-h-14 flex-wrap items-center gap-2 border-b px-4 py-2 md:px-6">
            <MobileMenu {...navigation} />
            <h1 className="font-heading text-lg font-semibold">{title}</h1>
            <div className="ml-auto flex items-center gap-2">
              {updatedAt && (
                <p className="mr-2 hidden text-xs text-muted-foreground sm:block">
                  {"Updated "}
                  <time dateTime={updatedAt.toISOString()}>{updatedAt.toLocaleTimeString()}</time>
                </p>
              )}
              <Button variant="ghost" size="icon" aria-label="Toggle dark/light theme" onClick={toggleTheme}>
                {theme === "dark" ? <SunIcon /> : <MoonIcon />}
              </Button>
              <Button variant="outline" onClick={reload}>
                {/* The key restarts the turn on every refresh */}
                <RefreshCwIcon key={count} className={count > 0 ? "motion-safe:animate-[spin_1s_linear_1]" : undefined} />
                Refresh
              </Button>
            </div>
          </header>
          <main id="main" tabIndex={-1} className="max-w-6xl p-4 outline-none md:p-6">
            <ErrorBoundary key={page} title="This page could not be shown">
              <LoadedContext value={noteUpdate}>
                <Page refresh={count} />
              </LoadedContext>
            </ErrorBoundary>
          </main>
        </div>
      </div>
      <p className="sr-only" aria-live="polite" aria-atomic="true" data-announcer>{announcement}</p>
      <Toaster theme={theme} />
    </AnnounceContext>
  );
}

export function App({ version }: { version: string }) {
  return (
    <ErrorBoundary title="The dashboard stopped working" className="p-4 md:p-6">
      <Dashboard version={version} />
    </ErrorBoundary>
  );
}
