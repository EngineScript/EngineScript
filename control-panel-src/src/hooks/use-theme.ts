import { useEffect, useState } from "react";

export type Theme = "dark" | "light";

const STORAGE_KEY = "dashboard-theme";

/** The saved theme, or null. A browser that blocks the site's cookies refuses its storage too. */
function savedTheme(): string | null {
  try {
    return localStorage.getItem(STORAGE_KEY);
  } catch {
    return null;
  }
}

function saveTheme(theme: Theme) {
  try {
    localStorage.setItem(STORAGE_KEY, theme);
  } catch {
    // Without storage the choice lasts until the page is loaded again
  }
}

/** The saved theme, or the system's when none is saved. */
function initialTheme(): Theme {
  const saved = savedTheme();
  if (saved === "dark" || saved === "light") {
    return saved;
  }
  return matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
}

/** The theme and a function that switches it; a switch is remembered in this browser. */
export function useTheme(): [Theme, () => void] {
  const [theme, setTheme] = useState(initialTheme);

  useEffect(() => {
    document.documentElement.classList.toggle("dark", theme === "dark");
    document.documentElement.classList.toggle("light", theme === "light");
    // The browser's own bars take the page's background
    const background = getComputedStyle(document.documentElement).getPropertyValue("--background");
    for (const meta of document.querySelectorAll<HTMLMetaElement>("meta[name=\"theme-color\"]")) {
      meta.content = background;
    }
  }, [theme]);

  const toggle = () => {
    const next = theme === "dark" ? "light" : "dark";
    saveTheme(next);
    setTheme(next);
  };

  return [theme, toggle];
}
