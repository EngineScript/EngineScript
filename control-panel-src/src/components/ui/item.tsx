import type { ComponentProps } from "react";
import { cn } from "cn";

/** A link with an icon, a title, and a description, in a bordered box. */
export function ItemLink({ className, children, ...props }: ComponentProps<"a">) {
  return (
    <a
      className={cn(
        "flex w-full touch-manipulation items-center gap-2.5 rounded-lg border bg-card px-3 py-2.5 text-sm transition-colors duration-100 outline-none hover:bg-muted focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/50",
        className
      )}
      {...props}
    >
      {children}
    </a>
  );
}

export function ItemContent({ className, ...props }: ComponentProps<"span">) {
  return <span className={cn("flex min-w-0 flex-1 flex-col gap-1 self-start wrap-break-word", className)} {...props} />;
}

export function ItemTitle({ className, ...props }: ComponentProps<"span">) {
  return <span className={cn("leading-snug font-medium", className)} {...props} />;
}

export function ItemDescription({ className, ...props }: ComponentProps<"span">) {
  return <span className={cn("text-muted-foreground", className)} {...props} />;
}
