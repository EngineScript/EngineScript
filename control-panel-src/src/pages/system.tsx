import { useState } from "react";
import { LoadError, Loading } from "@/components/feedback";
import { Button } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import { useApi } from "@/hooks/use-api";
import type { SystemInfo } from "@/lib/types";

export function SystemPage({ refresh }: { refresh: number }) {
  const [retries, setRetries] = useState(0);
  const { data, error } = useApi<SystemInfo>("/api/system/info", refresh + retries, "System information", () => "System information loaded");

  return (
    <Card>
      <CardContent>
        {error && (
          <LoadError
            {...error}
            action={<Button size="sm" variant="outline" onClick={() => setRetries((count) => count + 1)}>Retry</Button>}
          />
        )}
        {!data && !error && <Loading rows={3} label="Loading system information" />}
        {data && (
          <dl className="divide-y">
            {/* A value the server could not read shows as "Unknown", never as a guess */}
            {[["Operating system", data.os], ["Kernel", data.kernel], ["Network", data.network]].map(([label, value]) => (
              <div key={label} className="flex flex-wrap justify-between gap-2 py-3">
                <dt className="text-muted-foreground">{label}</dt>
                <dd className="font-mono wrap-anywhere">{value || "Unknown"}</dd>
              </div>
            ))}
          </dl>
        )}
      </CardContent>
    </Card>
  );
}
