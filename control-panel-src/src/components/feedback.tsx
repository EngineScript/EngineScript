import { Component, type ReactNode } from "react";
import { Skeleton } from "@/components/ui/skeleton";
import type { LoadFailure } from "@/hooks/use-api";

/** Gray rows in place of data that is still loading. */
export function Loading({ rows, label }: { rows: number; label: string }) {
  return (
    <div className="grid gap-3">
      <p className="sr-only">{label}</p>
      {Array.from({ length: rows }, (_, row) => (
        <Skeleton key={row} className="h-9" />
      ))}
    </div>
  );
}

/** A short message in place of data: an empty list, setup steps, or an error. */
export function Message({ title, children, action }: { title: string; children?: ReactNode; action?: ReactNode }) {
  return (
    <div className="grid justify-items-start gap-2 py-2">
      <p className="font-medium">{title}</p>
      {children && <div className="text-muted-foreground">{children}</div>}
      {action}
    </div>
  );
}

/** Data that could not be loaded: why, and what to try. */
export function LoadError({ title, reason, action }: LoadFailure & { action?: ReactNode }) {
  return (
    <Message title={title} action={action}>
      <p>{reason}</p>
      <p>Try again in a minute. If it keeps failing, run <code className="font-mono text-primary">es.debug</code> on the server.</p>
    </Message>
  );
}

/** Shows a message in place of what fails to draw, for example on an answer it cannot read. */
export class ErrorBoundary extends Component<{ title: string; className?: string; children: ReactNode }, { failed: boolean }> {
  state = { failed: false };

  static getDerivedStateFromError() {
    return { failed: true };
  }

  render() {
    const { title, className, children } = this.props;
    return this.state.failed
      ? <div role="alert" className={className}><Message title={title}>Reload the dashboard to try again. The browser&apos;s console has the details.</Message></div>
      : children;
  }
}
