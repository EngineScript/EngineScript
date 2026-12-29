import { createContext, useContext, useEffect, useEffectEvent, useState } from "react";
import { getApiData, messageOf } from "@/lib/api";
import type { ApiPath } from "@/lib/types";
import { expectObject } from "@/lib/validate";
import { useAnnounce } from "./use-announce";

/** What could not be loaded, and why. */
export type LoadFailure = { title: string; reason: string };

export type ApiState<T> = { data: T | null; error: LoadFailure | null };

/** Told each time data has loaded. */
export const LoadedContext = createContext(() => {});

/**
 * An endpoint's data, loaded when the component appears and again whenever refresh changes. The
 * last data stays on the page while a refresh runs; a failure replaces it with the error.
 *
 * @param name - What the data is called in an error, which is also read out; null when the page
 *   does not show the error.
 * @param describe - What screen readers hear when the data has loaded; nothing for an empty text.
 * @param check - Returns the answer when it has the form the page needs, and throws otherwise.
 */
export function useApi<T extends object>(path: ApiPath, refresh: number, name: string | null, describe?: (data: T) => string, check: (value: unknown) => object = expectObject): ApiState<T> {
  const [state, setState] = useState<ApiState<T>>({ data: null, error: null });
  const announce = useAnnounce();
  const onLoaded = useContext(LoadedContext);

  const loaded = useEffectEvent((data: T) => {
    setState({ data, error: null });
    onLoaded();
    const description = describe?.(data);
    if (description) {
      announce(description);
    }
  });

  const failed = useEffectEvent((reason: string) => {
    const title = `${name} could not be loaded`;
    setState({ data: null, error: { title, reason } });
    if (name) {
      announce(`${title}. ${reason}`);
    }
  });

  useEffect(() => {
    let current = true;
    const load = async () => {
      try {
        const data = check(await getApiData(path)) as T;
        if (current) {
          loaded(data);
        }
      } catch (error) {
        console.error("Failed to load %s:", path, error);
        if (current) {
          failed(messageOf(error));
        }
      }
    };
    void load();
    return () => {
      current = false;
    };
  }, [path, refresh, check]);

  return state;
}
