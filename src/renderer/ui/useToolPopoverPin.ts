import { useCallback, useEffect, useRef, useState } from 'react';
import { useDocuments } from '../store/documents.js';
import type { Placement } from './toolPopoverPosition.js';
import type { ToolPopoverId } from './ToolPopover.js';

/** How long a settled placement waits before it reaches disk. */
const WRITE_DELAY_MS = 250;

type Positions = Record<string, Placement>;

/**
 * The record as last agreed with the main process, or `null` before the first write.
 *
 * Not read from the store on every write, and this is the whole point. `settings:patch` replaces
 * the `toolPopoverPositions` object wholesale, so a writer has to send the *other* tools' entries
 * back with its own. The store is only refreshed by the `app:settingsChanged` broadcast, which
 * arrives after the patch resolves — so two writers closer together than that round trip would
 * both read the same stale record and the second would silently drop the first tool's placement.
 * That is exactly the per-tool guarantee I4 states, and both tool popovers can be open at once.
 */
let agreed: Positions | null = null;

/**
 * Writes are serialised, one after another, for the same reason.
 *
 * Each link reads the record the previous link agreed with the main process, not the store, so a
 * queued write can never be based on a value that a still-in-flight write has already moved on
 * from.
 */
let queue: Promise<void> = Promise.resolve();

function enqueue(tool: ToolPopoverId, placement: Placement | null): void {
  queue = queue
    .then(async () => {
      const base = agreed ?? useDocuments.getState().settings.toolPopoverPositions ?? {};
      const next: Positions = { ...base };
      if (placement === null) delete next[tool];
      else next[tool] = placement;
      const settings = await window.quantum.invoke('settings:patch', {
        toolPopoverPositions: next,
      });
      agreed = settings.toolPopoverPositions ?? {};
    })
    .catch(() => {
      // A failed write must not poison the chain, and must not leave a guess behind: the next
      // writer falls back to the store, which the broadcast will have refreshed by then.
      agreed = null;
    });
}

/**
 * The pinned placement of one tool, and the way to change it.
 *
 * Persistence is per-tool (I4): the record is keyed by tool id, so pinning the rewrite popover
 * says nothing about where the character-rename one opens.
 *
 * The stored value is read once, at mount, and then owned locally. That is the actual semantic —
 * "reopens at its stored position" is a question asked when the popover opens, not a live
 * subscription — and it keeps the pin button's own state off the IPC round trip: subscribing
 * would leave `aria-pressed` lagging a click by a patch, a broadcast and a render.
 *
 * The write is delayed because `useMove` treats every arrow-key press as a complete gesture: a
 * held arrow key would otherwise be one IPC round trip and one disk write per repeat. The last
 * placement inside the window wins.
 *
 * Unmount **flushes** the pending write rather than cancelling it. Dropping it looked harmless
 * and was not: unpinning and then closing the popover — one click and one Escape, well inside
 * 250ms — discarded the unpin, so the tool went on reopening at a position the author had just
 * abandoned.
 */
export function useToolPopoverPin(
  tool: ToolPopoverId,
): [Placement | null, (placement: Placement | null) => void] {
  const [pinned, setPinned] = useState<Placement | null>(
    () => useDocuments.getState().settings.toolPopoverPositions?.[tool] ?? null,
  );
  const timer = useRef<number | null>(null);
  /** The placement owed to disk. `undefined` means nothing is owed. */
  const owed = useRef<Placement | null | undefined>(undefined);

  useEffect(
    () => () => {
      if (timer.current !== null) window.clearTimeout(timer.current);
      if (owed.current !== undefined) enqueue(tool, owed.current);
    },
    [tool],
  );

  const change = useCallback(
    (placement: Placement | null) => {
      setPinned(placement);
      owed.current = placement;
      if (timer.current !== null) window.clearTimeout(timer.current);
      timer.current = window.setTimeout(() => {
        timer.current = null;
        owed.current = undefined;
        enqueue(tool, placement);
      }, WRITE_DELAY_MS);
    },
    [tool],
  );

  return [pinned, change];
}
