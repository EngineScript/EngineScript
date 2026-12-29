import { LoadError, Loading, Message } from "@/components/feedback";
import { StateBadge } from "@/components/state-badge";
import { Card, CardContent } from "@/components/ui/card";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableNameCell, TableRow } from "@/components/ui/table";
import { useApi } from "@/hooks/use-api";
import type { Site } from "@/lib/types";
import { expectList, isValidSite } from "@/lib/validate";

/** The records that are sites; anything else in the answer is left out. */
function validSites(data: unknown[]): Site[] {
  return data.filter((site) => isValidSite(site));
}

function describeSites(data: unknown[]): string {
  const { length } = validSites(data);
  return length === 0 ? "No WordPress sites found" : `${length} WordPress site${length === 1 ? "" : "s"} loaded`;
}

function SiteTable({ sites }: { sites: Site[] }) {
  return (
    <Table>
      <TableHeader>
        <TableRow>
          <TableHead>Domain</TableHead>
          <TableHead className="hidden sm:table-cell">WordPress</TableHead>
          <TableHead className="text-right">SSL</TableHead>
        </TableRow>
      </TableHeader>
      <TableBody>
        {/* Two configuration files can name the same domain */}
        {sites.map((site, index) => (
          <TableRow key={`${index} ${site.domain}`}>
            <TableNameCell detail={`WordPress ${site.wp_version || "Unknown"}`}>{site.domain}</TableNameCell>
            <TableCell className="hidden font-mono sm:table-cell">{site.wp_version || "Unknown"}</TableCell>
            <TableCell className="text-right">
              <StateBadge state={site.ssl_status === "Enabled" ? "good" : "neutral"}>{site.ssl_status || "Unknown"}</StateBadge>
            </TableCell>
          </TableRow>
        ))}
      </TableBody>
    </Table>
  );
}

export function SitesPage({ refresh }: { refresh: number }) {
  const { data, error } = useApi<unknown[]>("/api/sites", refresh, "Sites", describeSites, expectList);
  const sites = validSites(data ?? []);

  return (
    <Card>
      <CardContent>
        {error && <LoadError {...error} />}
        {!data && !error && <Loading rows={3} label="Loading sites" />}
        {data && sites.length === 0 && <Message title="No WordPress sites">Add one on the server with <code className="font-mono text-primary">es.menu</code>.</Message>}
        {sites.length > 0 && <SiteTable sites={sites} />}
      </CardContent>
    </Card>
  );
}
