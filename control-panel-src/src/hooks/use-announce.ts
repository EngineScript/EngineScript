import { createContext, useCallback, useContext, useEffect, useRef, useState } from "react";

/** Reads a message out to screen readers. */
export const AnnounceContext = createContext<(message: string) => void>(() => {});

export function useAnnounce(): (message: string) => void {
  return useContext(AnnounceContext);
}

/**
 * The live region's text and the function that adds a message to it. The region is emptied first,
 * so the same message is read again; messages that arrive together are read together.
 */
export function useAnnouncer(): [string, (message: string) => void] {
  const [text, setText] = useState("");
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);
  const waiting = useRef<string[]>([]);

  useEffect(() => () => clearTimeout(timer.current), []);

  const announce = useCallback((message: string) => {
    clearTimeout(timer.current);
    setText("");
    waiting.current.push(message);
    timer.current = setTimeout(() => {
      setText(waiting.current.join(". "));
      waiting.current = [];
    }, 100);
  }, []);

  return [text, announce];
}
