import { GaugeIcon, GlobeIcon, InfoIcon, WrenchIcon, type LucideIcon } from "lucide-react";

export type PageId = "overview" | "sites" | "system" | "tools";

export const PAGES: { id: PageId; label: string; icon: LucideIcon }[] = [
  { id: "overview", label: "Overview", icon: GaugeIcon },
  { id: "sites", label: "Sites", icon: GlobeIcon },
  { id: "system", label: "System", icon: InfoIcon },
  { id: "tools", label: "Tools", icon: WrenchIcon }
];

/** The page the address names after its #, or Overview. */
export function pageInAddress(): PageId {
  return PAGES.find(({ id }) => location.hash === `#${id}`)?.id ?? "overview";
}

type NavKey = Pick<KeyboardEvent, "key" | "ctrlKey" | "altKey" | "shiftKey" | "metaKey">;

/**
 * The page a key in the navigation leads to: the next or previous page for the arrows, the nth
 * page for the digits 1 to 4; null for any other key.
 */
export function pageForNavKey(event: NavKey, current: PageId): PageId | null {
  if (event.ctrlKey || event.altKey || event.shiftKey || event.metaKey) {
    return null;
  }
  if (event.key === "ArrowLeft" || event.key === "ArrowRight") {
    const step = event.key === "ArrowRight" ? 1 : -1;
    const index = PAGES.findIndex((page) => page.id === current);
    return PAGES[(index + step + PAGES.length) % PAGES.length].id;
  }
  return PAGES[Number(event.key) - 1]?.id ?? null;
}
