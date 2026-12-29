import type { ReactNode } from "react";
import { Badge } from "@/components/ui/badge";

export type State = "good" | "bad" | "neutral";

const VARIANTS = { good: "secondary", bad: "destructive", neutral: "outline" } as const;
const DOTS = { good: "bg-primary", bad: "bg-current", neutral: "bg-muted-foreground" };

/** A state in words; the color only repeats what the words say. */
export function StateBadge({ state, children }: { state: State; children: ReactNode }) {
  return (
    <Badge variant={VARIANTS[state]} data-state-badge={state}>
      <span aria-hidden="true" className={`size-1.5 rounded-full ${DOTS[state]}`} />
      {children}
    </Badge>
  );
}
