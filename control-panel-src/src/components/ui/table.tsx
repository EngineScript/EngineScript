import type { ComponentProps, ReactNode } from "react";
import { cn } from "cn";

/** A table that scrolls sideways inside its card when the screen is too narrow for it. */
export function Table({ className, ...props }: ComponentProps<"table">) {
  return (
    <div className="relative w-full overflow-x-auto">
      <table className={cn("w-full caption-bottom text-sm", className)} {...props} />
    </div>
  );
}

export function TableHeader({ className, ...props }: ComponentProps<"thead">) {
  return <thead className={cn("[&_tr]:border-b", className)} {...props} />;
}

export function TableBody({ className, ...props }: ComponentProps<"tbody">) {
  return <tbody className={cn("[&_tr:last-child]:border-0", className)} {...props} />;
}

export function TableRow({ className, ...props }: ComponentProps<"tr">) {
  return <tr className={cn("border-b transition-colors hover:bg-muted/50", className)} {...props} />;
}

export function TableHead({ className, ...props }: ComponentProps<"th">) {
  return <th scope="col" className={cn("h-10 px-2 text-left align-middle font-medium whitespace-nowrap text-foreground", className)} {...props} />;
}

/**
 * The cell that names the row. The name wraps, so a long one cannot push the other columns off the
 * screen; detail is the value of a column that phones do not show, and stands under the name there.
 */
export function TableNameCell({ detail, children }: { detail: string; children: ReactNode }) {
  return (
    <TableCell className="font-medium wrap-anywhere whitespace-normal">
      <div>{children}</div>
      <div className="text-xs font-normal text-muted-foreground sm:hidden">{detail}</div>
    </TableCell>
  );
}

export function TableCell({ className, ...props }: ComponentProps<"td">) {
  return <td className={cn("p-2 align-middle whitespace-nowrap", className)} {...props} />;
}
