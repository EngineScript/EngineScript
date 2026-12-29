import type { CSSProperties } from "react";
import { CircleCheckIcon, OctagonXIcon } from "lucide-react";
import { Toaster as Sonner } from "sonner";

const STYLE = {
  "--normal-bg": "var(--popover)",
  "--normal-text": "var(--foreground)",
  "--normal-border": "var(--border)",
  "--border-radius": "var(--radius)",
  "fontFamily": "inherit"
} as CSSProperties;

/** Shows the toasts that toast.success() and toast.error() ask for. */
export function Toaster({ theme }: { theme: "dark" | "light" }) {
  return (
    <Sonner
      theme={theme}
      duration={5000}
      style={STYLE}
      icons={{
        success: <CircleCheckIcon className="size-4" />,
        error: <OctagonXIcon className="size-4 text-destructive" />
      }}
    />
  );
}
