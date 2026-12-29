import { useState, type KeyboardEvent, type MouseEvent, type ReactNode } from "react";
import { MenuIcon } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Sheet, SheetContent, SheetTitle, SheetTrigger } from "@/components/ui/sheet";
import { PAGES, pageForNavKey, type PageId } from "@/lib/pages";

type NavigationProps = { page: PageId; onNavigate: (page: PageId) => void };

/** The first link for keyboard users: moves focus past the navigation. */
export function SkipLink() {
  const onClick = (event: MouseEvent) => {
    // The address names the page, so it does not change
    event.preventDefault();
    document.getElementById("main")?.focus();
  };

  return (
    <a href="#main" className="fixed top-3 left-3 z-50 rounded-md bg-primary px-3 py-2 text-sm font-medium text-primary-foreground not-focus:sr-only" onClick={onClick}>
      Skip to content
    </a>
  );
}

function PageList({ page, onNavigate, onChosen }: NavigationProps & { onChosen?: () => void }) {
  // Arrows and digits act only while focus is in the navigation, so they keep their usual
  // meaning everywhere else on the page. Focus follows to the page's link.
  const onKeyDown = (event: KeyboardEvent<HTMLElement>) => {
    const next = pageForNavKey(event, page);
    if (next) {
      event.preventDefault();
      onNavigate(next);
      event.currentTarget.querySelector<HTMLElement>(`[data-page="${next}"]`)?.focus();
    }
  };

  const onClick = (event: MouseEvent, id: PageId) => {
    // With one of these keys the browser opens the link in a new tab or window, or saves it
    if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) {
      return;
    }
    event.preventDefault();
    onNavigate(id);
    onChosen?.();
  };

  return (
    <nav aria-label="Main navigation" onKeyDown={onKeyDown}>
      <ul className="grid">
        {PAGES.map(({ id, label, icon: Icon }) => (
          <li key={id}>
            <a
              href={`#${id}`}
              data-page={id}
              aria-current={page === id ? "page" : undefined}
              className="flex h-8 w-full touch-manipulation items-center gap-2 rounded-md p-2 text-left text-sm outline-hidden ring-sidebar-ring hover:bg-sidebar-accent hover:text-sidebar-accent-foreground focus-visible:ring-2 aria-[current=page]:bg-sidebar-accent aria-[current=page]:font-medium aria-[current=page]:text-sidebar-accent-foreground"
              onClick={(event) => onClick(event, id)}
            >
              <Icon className="size-4 shrink-0" aria-hidden="true" />
              {label}
            </a>
          </li>
        ))}
      </ul>
    </nav>
  );
}

function SidebarBody({ title, version, children }: { title: ReactNode; version: string; children: ReactNode }) {
  return (
    <>
      <div className="px-4 pt-5 pb-2 font-heading text-lg font-semibold">{title}</div>
      <div className="flex-1 overflow-y-auto overscroll-contain p-2">{children}</div>
      <p className="px-4 pb-4 text-xs text-muted-foreground">{version}</p>
    </>
  );
}

/** The sidebar of wide screens. */
export function Sidebar({ version, ...navigation }: NavigationProps & { version: string }) {
  return (
    <aside className="hidden w-64 shrink-0 md:block">
      <div className="fixed inset-y-0 flex w-64 flex-col border-r border-sidebar-border bg-sidebar text-sidebar-foreground" data-sidebar>
        <SidebarBody title="EngineScript" version={version}>
          <PageList {...navigation} />
        </SidebarBody>
      </div>
    </aside>
  );
}

/** The same navigation behind a button, on narrow screens. Escape and a click outside close it. */
export function MobileMenu({ version, ...navigation }: NavigationProps & { version: string }) {
  const [open, setOpen] = useState(false);

  return (
    <Sheet open={open} onOpenChange={setOpen}>
      <SheetTrigger render={<Button variant="ghost" size="icon" className="md:hidden" aria-label="Navigation menu" />}>
        <MenuIcon />
      </SheetTrigger>
      <SheetContent className="w-64 gap-0 bg-sidebar text-sidebar-foreground">
        <SidebarBody title={<SheetTitle className="text-lg font-semibold">EngineScript</SheetTitle>} version={version}>
          <PageList {...navigation} onChosen={() => setOpen(false)} />
        </SidebarBody>
      </SheetContent>
    </Sheet>
  );
}
