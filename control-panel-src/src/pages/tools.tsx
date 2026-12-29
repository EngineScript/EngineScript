import { useState } from "react";
import { ActivityIcon, DatabaseIcon, ExternalLinkIcon, FolderOpenIcon, InfoIcon, ServerIcon, type LucideIcon } from "lucide-react";
import { toast } from "sonner";
import { LoadError, Loading } from "@/components/feedback";
import { Button } from "@/components/ui/button";
import { Card, CardAction, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { ItemContent, ItemDescription, ItemLink, ItemTitle } from "@/components/ui/item";
import { useApi } from "@/hooks/use-api";
import { messageOf, postApiData } from "@/lib/api";
import type { CacheStatus, FileManagerStatus } from "@/lib/types";
import { sanitizeUrl } from "@/lib/validate";

type ToolProps = { name: string; description: string; href: string; icon: LucideIcon; status?: string };

function Tool({ name, description, href, icon: Icon, status }: ToolProps) {
  return (
    <ItemLink href={href} target="_blank" rel="noopener noreferrer">
      <Icon className="mt-0.5 size-4 shrink-0 self-start text-primary" aria-hidden="true" />
      <ItemContent>
        <ItemTitle>{name}</ItemTitle>
        <ItemDescription>{description}</ItemDescription>
        {status && <ItemDescription className="text-xs">{status}</ItemDescription>}
      </ItemContent>
      <ExternalLinkIcon className="size-3.5 shrink-0 text-muted-foreground" aria-hidden="true" />
    </ItemLink>
  );
}

const FILE_MANAGER_URL = "/tinyfilemanager/tinyfilemanager.php";

function FileManagerTool({ refresh }: { refresh: number }) {
  const { data, error } = useApi<FileManagerStatus>("/api/tools/filemanager/status", refresh, "File Manager status");
  let status = "Checking status…";
  let href = FILE_MANAGER_URL;

  if (error) {
    status = "Status could not be loaded";
  } else if (data?.available && data.config_exists) {
    status = data.version && data.version !== "Unknown" ? `Available, v${data.version}` : "Available";
    // The address the API reports, when it is an http(s) one
    href = sanitizeUrl(data.url, FILE_MANAGER_URL, location.origin);
  } else if (data) {
    status = "Unavailable";
  }

  return <Tool name="File Manager" description="Browse and manage files" href={href} icon={FolderOpenIcon} status={status} />;
}

// The page is in English, and so are its numbers
const NUMBER = new Intl.NumberFormat("en");
const LIST = new Intl.ListFormat("en");

const CACHES = {
  redis: { name: "Redis", detail: ({ redis }: CacheStatus) => redis?.used_memory_human && `${redis.used_memory_human} used` },
  fastcgi: {
    name: "FastCGI",
    detail: ({ fastcgi }: CacheStatus) => {
      const size = fastcgi?.size;
      return size === "Unknown" ? "Size unknown" : size && `${size} on disk`;
    }
  },
  opcache: {
    name: "OPcache",
    detail: ({ opcache }: CacheStatus) => {
      const scripts = opcache?.statistics?.num_cached_scripts;
      return typeof scripts === "number" ? `${NUMBER.format(scripts)} ${scripts === 1 ? "script" : "scripts"}` : undefined;
    }
  }
};

type CacheType = keyof typeof CACHES;

const CACHE_TYPES = Object.keys(CACHES) as CacheType[];

function describeCache(type: CacheType, status: CacheStatus): string {
  const cache = status[type];
  return cache?.available ? CACHES[type].detail(status) || "Available" : cache?.reason || "Unavailable";
}

type ClearResult = { success?: boolean; results?: Partial<Record<CacheType, { success: boolean }>> };

/** Names the caches that were not cleared: all of them, unless the server says that some were. */
function describeFailedClear(types: CacheType[], result: ClearResult | null): string {
  const failed = types.filter((type) => !result?.results?.[type]?.success);
  const message = `${LIST.format(failed.map((type) => CACHES[type].name))} could not be cleared`;
  return failed.length < types.length ? `${message}. Everything else was cleared.` : message;
}

function CachesCard({ refresh }: { refresh: number }) {
  const [answers, setAnswers] = useState(0);
  const [clearing, setClearing] = useState(false);
  const { data, error } = useApi<CacheStatus>("/api/cache/status", refresh + answers, "Cache status");

  const clear = async (name: string, types: CacheType[]) => {
    setClearing(true);
    try {
      const result = (await postApiData("/api/cache/clear", { types })) as ClearResult | null;
      if (result?.success === true) {
        toast.success(`${name} cleared`);
      } else {
        toast.error(describeFailedClear(types, result));
      }
      // Also after a failure: some of the caches can be empty now
      setAnswers((count) => count + 1);
    } catch (failure) {
      toast.error(messageOf(failure));
    } finally {
      setClearing(false);
    }
  };

  // focusableWhenDisabled: keyboard users continue from the button they pressed
  const button = { size: "sm", disabled: clearing, focusableWhenDisabled: true } as const;

  return (
    <Card>
      <CardHeader>
        <CardTitle>Caches</CardTitle>
        <CardAction><Button {...button} onClick={() => clear("All caches", CACHE_TYPES)}>Clear all</Button></CardAction>
      </CardHeader>
      <CardContent>
        {error && <LoadError {...error} />}
        {!data && !error && <Loading rows={3} label="Loading cache status" />}
        <ul className="divide-y">
          {(data || error) && CACHE_TYPES.map((type) => (
            <li key={type} data-cache={type} className="flex flex-wrap items-center gap-3 py-3 last:pb-0">
              <span className="font-medium">{CACHES[type].name}</span>
              <span className="flex-1 basis-24 font-mono text-xs text-muted-foreground">{data && describeCache(type, data)}</span>
              <Button {...button} className="ml-auto" variant="outline" aria-label={`Clear ${CACHES[type].name}`} onClick={() => clear(CACHES[type].name, [type])}>Clear</Button>
            </li>
          ))}
        </ul>
      </CardContent>
    </Card>
  );
}

export function ToolsPage({ refresh }: { refresh: number }) {
  // Two tools are optional, and a card must not lead nowhere. phpMyAdmin is on by default, so its
  // card stays unless the server says it is missing; Adminer is off, so its card waits for the answer.
  const { data: installed } = useApi<{ adminer?: boolean; phpmyadmin?: boolean }>("/api/tools/status", refresh, null);

  return (
    <div className="grid grid-cols-1 items-start gap-6 lg:grid-cols-[3fr_2fr]">
      <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
        {installed?.phpmyadmin !== false && <Tool name="phpMyAdmin" description="Database administration for MariaDB" href="/phpmyadmin/" icon={DatabaseIcon} />}
        <Tool name="PHP Info" description="PHP configuration and environment" href="/phpinfo/" icon={InfoIcon} />
        <Tool name="System Info" description="Hardware and software details" href="/phpsysinfo/" icon={ServerIcon} />
        {installed?.adminer === true && <Tool name="Adminer" description="Lightweight database management" href="/adminer/" icon={DatabaseIcon} />}
        <FileManagerTool refresh={refresh} />
        <Tool name="UptimeRobot" description="Website monitoring service" href="https://uptimerobot.com/" icon={ActivityIcon} />
      </div>
      <CachesCard refresh={refresh} />
    </div>
  );
}
