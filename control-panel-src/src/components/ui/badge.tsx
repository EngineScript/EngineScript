import type { ComponentProps } from "react";
import { cva, type VariantProps } from "class-variance-authority";
import { cn } from "cn";

const badgeVariants = cva("inline-flex h-5 w-fit shrink-0 items-center justify-center gap-1 rounded-4xl border border-transparent px-2 py-0.5 text-xs font-medium whitespace-nowrap", {
  variants: {
    variant: {
      secondary: "bg-secondary text-secondary-foreground",
      destructive: "bg-destructive/10 text-destructive dark:bg-destructive/20",
      outline: "border-border text-foreground"
    }
  },
  defaultVariants: { variant: "secondary" }
});

export function Badge({ className, variant, ...props }: ComponentProps<"span"> & VariantProps<typeof badgeVariants>) {
  return <span className={cn(badgeVariants({ variant }), className)} {...props} />;
}
