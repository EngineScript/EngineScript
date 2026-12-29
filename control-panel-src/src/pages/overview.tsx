import { LoadError, Loading, Message } from "@/components/feedback";
import { StateBadge, type State } from "@/components/state-badge";
import { Card, CardAction, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableNameCell, TableRow } from "@/components/ui/table";
import { useApi } from "@/hooks/use-api";
import { MAX_UPTIME_MONITORS, type Monitor, type Service, type UptimeMonitors } from "@/lib/types";
import { sanitizeUrl } from "@/lib/validate";
import { COMMANDS } from "./commands";

type Services = Partial<Record<string, Service>>;

const SERVICES = [
  ["nginx", "Nginx"],
  ["php", "PHP-FPM"],
  ["mysql", "MariaDB"],
  ["redis", "Redis"]
] as const;

/** A service the API could not check has no state to report: its version is "Error". */
function serviceState(service: Service | undefined): { state: State; label: string } {
  if (!service || service.version === "Error") {
    return { state: "neutral", label: "Unknown" };
  }
  return service.online ? { state: "good", label: "Running" } : { state: "bad", label: "Stopped" };
}

function describeServices(services: Services): string {
  const states = SERVICES.map(([id, name]) => `${name}: ${serviceState(services[id]).label}`);
  return `Service status loaded. ${states.join(", ")}`;
}

function ServicesCard({ refresh }: { refresh: number }) {
  const { data, error } = useApi<Services>("/api/services/status", refresh, "Service status", describeServices);

  return (
    <Card>
      <CardHeader>
        <CardTitle>Services</CardTitle>
      </CardHeader>
      <CardContent>
        {error && <LoadError {...error} />}
        {!data && !error && <Loading rows={4} label="Loading service status" />}
        {data && (
          <ul className="divide-y">
            {SERVICES.map(([id, name]) => {
              const { state, label } = serviceState(data[id]);
              return (
                <li key={id} data-service={id} className="flex flex-wrap items-center gap-3 py-3 first:pt-0 last:pb-0">
                  <span className="font-medium">{name}</span>
                  <span className="flex-1 basis-16 font-mono text-xs text-muted-foreground">{data[id]?.version}</span>
                  <span className="ml-auto"><StateBadge state={state}>{label}</StateBadge></span>
                </li>
              );
            })}
          </ul>
        )}
      </CardContent>
    </Card>
  );
}

function monitorState(status: number | undefined): State {
  switch (status) {
    case 2: return "good";
    case 8:
    case 9: return "bad";
    default: return "neutral";
  }
}

/** The account's state in a few words: what is down first, then what is up. */
function summarize(monitors: Monitor[]): { state: State; label: string } {
  const count = (state: State) => monitors.filter(({ status }) => monitorState(status) === state).length;
  const down = count("bad");
  if (down > 0) {
    return { state: "bad", label: `${down} of ${monitors.length} down` };
  }
  const up = count("good");
  return up === monitors.length ? { state: "good", label: "All sites up" } : { state: "neutral", label: `${up} of ${monitors.length} up` };
}

function describeUptime({ monitors, error }: UptimeMonitors): string {
  return error || (monitors?.length ? `Uptime: ${summarize(monitors).label}` : "");
}

function UptimeSetup() {
  return (
    <Message title="UptimeRobot is not set up">
      <ol className="list-decimal space-y-1 pl-5">
        <li>
          {"Create a free account at "}
          <a className="text-primary underline underline-offset-4" href="https://uptimerobot.com/" target="_blank" rel="noopener noreferrer">UptimeRobot.com</a>
        </li>
        <li>Get your API key from Settings &gt; API Settings</li>
        <li>Run <code className="font-mono text-primary">es.config</code> and set <code className="font-mono text-primary">UPTIMEROBOT_API_KEY</code> to the key</li>
        <li>Run <code className="font-mono text-primary">es.update</code></li>
      </ol>
    </Message>
  );
}

function MonitorRow({ monitor }: { monitor: Monitor }) {
  // Only an http(s) address becomes a link
  const url = sanitizeUrl(monitor.url, "");
  // A ping or port monitor's address is a host, which is no link but still names it
  const name = monitor.name?.trim() || url || monitor.url || "Unnamed monitor";
  const uptime = typeof monitor.uptime_day === "number" ? `${monitor.uptime_day.toFixed(2)}%` : "--";

  return (
    <TableRow>
      <TableNameCell detail={`Uptime ${uptime}`}>
        {url
          ? <a className="underline-offset-4 hover:underline" href={url} title={url} target="_blank" rel="noopener noreferrer">{name}</a>
          : name}
      </TableNameCell>
      <TableCell className="hidden text-right font-mono tabular-nums sm:table-cell">{uptime}</TableCell>
      <TableCell className="text-right">
        <StateBadge state={monitorState(monitor.status)}>{monitor.status_text || "Unknown"}</StateBadge>
      </TableCell>
    </TableRow>
  );
}

function MonitorTable({ monitors }: { monitors: Monitor[] }) {
  return (
    <Table>
      <TableHeader>
        <TableRow>
          <TableHead>Site</TableHead>
          <TableHead className="hidden text-right sm:table-cell">Uptime</TableHead>
          <TableHead className="text-right">Status</TableHead>
        </TableRow>
      </TableHeader>
      <TableBody>
        {monitors.map((monitor, index) => <MonitorRow key={`${index} ${monitor.url}`} monitor={monitor} />)}
      </TableBody>
    </Table>
  );
}

function UptimeContent({ data }: { data: UptimeMonitors }) {
  // UptimeRobot itself failed: the API answers with its message
  if (data.error) {
    return <Message title="Uptime could not be loaded">{data.error}</Message>;
  }
  if (!data.enabled) {
    return <UptimeSetup />;
  }
  return data.monitors?.length
    ? <MonitorTable monitors={data.monitors} />
    : <Message title="No monitors yet">Add websites to monitor in your UptimeRobot account.</Message>;
}

function UptimeCard({ refresh }: { refresh: number }) {
  const { data, error } = useApi<UptimeMonitors>("/api/monitoring/uptime/monitors", refresh, "Uptime", describeUptime);
  const summary = data?.monitors?.length ? summarize(data.monitors) : null;
  const withoutFigures = (data?.monitors?.length ?? 0) > MAX_UPTIME_MONITORS;

  return (
    <Card>
      <CardHeader>
        <CardTitle>Uptime</CardTitle>
        <CardDescription>
          {withoutFigures ? `From UptimeRobot. Uptime figures are shown for up to ${MAX_UPTIME_MONITORS} monitors.` : "Last 24 hours, from UptimeRobot"}
        </CardDescription>
        {summary && <CardAction><StateBadge state={summary.state}>{summary.label}</StateBadge></CardAction>}
      </CardHeader>
      <CardContent>
        {error && <LoadError {...error} />}
        {!data && !error && <Loading rows={3} label="Loading uptime" />}
        {data && <UptimeContent data={data} />}
      </CardContent>
    </Card>
  );
}

function CommandsCard() {
  return (
    <Card>
      <CardHeader>
        <CardTitle>Server commands</CardTitle>
        <CardDescription>Run these over SSH as root</CardDescription>
      </CardHeader>
      <CardContent>
        <dl className="grid gap-x-10 lg:grid-cols-2">
          {COMMANDS.map(([name, description]) => (
            <div key={name} className="grid gap-1 border-t py-3 sm:grid-cols-[11rem_1fr]">
              <dt className="font-mono text-sm text-primary">{name}</dt>
              <dd className="text-muted-foreground">{description}</dd>
            </div>
          ))}
        </dl>
      </CardContent>
    </Card>
  );
}

export function OverviewPage({ refresh }: { refresh: number }) {
  return (
    <div className="grid gap-6">
      <div className="grid gap-6 lg:grid-cols-[2fr_3fr]">
        <ServicesCard refresh={refresh} />
        <UptimeCard refresh={refresh} />
      </div>
      <CommandsCard />
    </div>
  );
}
