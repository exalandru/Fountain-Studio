import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react';
import type { ReactNode } from 'react';
import { useMove } from 'react-aria';
import { CloseButton } from './CloseButton.js';
import {
  containPlacement,
  KEYBOARD_STEP,
  movePlacement,
  openingPlacement,
  resizePlacement,
} from './toolPopoverPosition.js';
import type { Placement, Point, ResizeEdge, Size } from './toolPopoverPosition.js';

/** The tools that own a popover, and therefore a stored position of their own (I4). */
export type ToolPopoverId = 'rewrite' | 'synonyms' | 'characterName';

export interface ToolPopoverProps {
  /**
   * The surface's own class. `rewrite-popover` is the handle six E2E locators find, so it
   * lands on this element and never on a wrapper.
   */
  className: string;
  /** Which tool this is: the key its pinned placement is stored under. */
  tool: ToolPopoverId;
  /** The accessible name, and the header's title. */
  title: string;
  /** The close button's accessible name: what is being closed, not "Close". */
  closeLabel: string;
  /** The drag handle's accessible name — it is the only name the arrow keys have. */
  moveLabel: string;
  /** The pin toggle's accessible name. */
  pinLabel: string;
  /**
   * The text the tool operates on, rendered inside the popover so it is legible whatever
   * the popover happens to be covering (I3).
   */
  source: ReactNode;
  /** Where the operated-on text is on screen, when it has a position. */
  anchor: { x: number; y: number } | null;
  /** Opening size, when this tool wants something other than the default. */
  size?: Size;
  /** The placement kept for this tool, or null when it is not pinned. */
  pinned: Placement | null;
  /** Called with a placement to keep, or null to stop keeping one. */
  onPinnedChange: (placement: Placement | null) => void;
  /** Footer contents. Left out, no `<footer>` is rendered at all. */
  footer?: ReactNode;
  children: ReactNode;
  onClose: () => void;
}

const EDGES: Array<{ edge: ResizeEdge; className: string }> = [
  { edge: 'right', className: 'tool-popover-resize-right' },
  { edge: 'bottom', className: 'tool-popover-resize-bottom' },
  { edge: 'corner', className: 'tool-popover-resize-corner' },
];

/**
 * The tool-class chassis: a movable, resizable, unscrimmed window.
 *
 * It is a separate component from `Dialog` rather than a `movable` prop on it, because the
 * two families differ in every axis at once — modality, scrim, placement, dismissal — and a
 * prop would let a call site ask for a scrimmed movable modal, which is the combination the
 * family split exists to forbid.
 *
 * Three things are deliberate.
 *
 * The geometry is owned entirely by `toolPopoverPosition`, in inline style. The stylesheet
 * declares no width, height, min or max for the surface: the clamp that guarantees
 * containment cannot be the second opinion in a negotiation with a `max-height`.
 *
 * The size is fixed by the chassis and the body scrolls, so content height has no say in
 * where the popover sits. That is what allows `window.innerHeight - 520` to be deleted
 * rather than replaced by a better guess.
 *
 * The drag handle is the grip-and-title region, not the whole header. The header also holds
 * the pin and the close button, and `useMove`'s pointer handler cannot decline a gesture
 * that started on one of them.
 */
export function ToolPopover({
  className,
  tool,
  title,
  closeLabel,
  moveLabel,
  pinLabel,
  source,
  anchor,
  size,
  pinned,
  onPinnedChange,
  footer,
  children,
  onClose,
}: ToolPopoverProps) {
  const surfaceRef = useRef<HTMLElement | null>(null);
  const [placement, setPlacement] = useState<Placement>(() =>
    openingPlacement({
      anchor,
      stored: pinned,
      ...(size === undefined ? {} : { size }),
      viewport: { width: window.innerWidth, height: window.innerHeight },
    }),
  );
  /*
   * The placement a gesture starts from.
   *
   * A gesture handler created during render N would otherwise close over render N's
   * placement and undo every move made since. Mirrored in an effect rather than during
   * render: a gesture can only begin after the render it reads from has painted.
   */
  const current = useRef(placement);
  useEffect(() => {
    current.current = placement;
  }, [placement]);
  const resizing = useRef<{
    edge: ResizeEdge;
    from: Placement;
    pointer: Point;
    latest: Placement;
  } | null>(null);
  const dragging = useRef<Placement | null>(null);

  /*
   * The rendered box, not the requested one.
   *
   * The requested size is already contained, but the box the engine actually lays out can
   * differ — a border, a scrollbar, a min-content floor inside the grid. Containment is
   * asserted about the real box, so the real box is what gets clamped. This runs before
   * paint, so the correction is never visible.
   */
  useLayoutEffect(() => {
    const surface = surfaceRef.current;
    if (!surface) return;
    const rect = surface.getBoundingClientRect();
    const measured = containPlacement(
      { x: rect.left, y: rect.top, width: rect.width, height: rect.height },
      { width: window.innerWidth, height: window.innerHeight },
    );
    setPlacement((previous) =>
      previous.x === measured.x &&
      previous.y === measured.y &&
      previous.width === measured.width &&
      previous.height === measured.height
        ? previous
        : measured,
    );
  }, []);

  // A window that shrinks under the popover must not leave it half off-screen.
  useEffect(() => {
    const reflow = () =>
      setPlacement((previous) =>
        containPlacement(previous, { width: window.innerWidth, height: window.innerHeight }),
      );
    window.addEventListener('resize', reflow);
    return () => window.removeEventListener('resize', reflow);
  }, []);

  /*
   * Takes the focus on open and hands it back on close.
   *
   * The opener is stored as-is rather than filtered through a control selector: these
   * popovers open from the editor, whose focused element is CodeMirror's contenteditable,
   * which matches no control selector — so a filtered form always yielded null and the
   * focus was dropped on `document.body`.
   *
   * The focus goes to the drag handle, but only if nothing inside the surface claimed it
   * first: the handle is the surface's first tab stop and the thing the arrow keys operate, so
   * a keyboard author can move the window without tabbing out of the editor, while the
   * character-rename popover's `autoFocus`ed name field still wins — that tool is opened to
   * type into. A popover that claimed nothing at all left the author inside CodeMirror with
   * the whole surface reachable only by pointer.
   */
  useEffect(() => {
    const opener = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    const surface = surfaceRef.current;
    const active = document.activeElement;
    if (!(active instanceof HTMLElement) || !surface?.contains(active)) {
      surface?.querySelector<HTMLElement>('.tool-popover-drag')?.focus();
    }
    return () => opener?.focus();
  }, []);

  /*
   * Escape at the window, not on the surface.
   *
   * A tool popover is not modal: the author may click into the editor with it open, at which
   * point a handler on the section would never see the key again.
   *
   * The listener is registered once and reads `onClose` through a ref, rather than being
   * re-registered whenever `onClose` changes identity. With two tool popovers open at the same
   * time — which the application allows — a listener keyed on `onClose` was removed mid-dispatch:
   * the first popover's handler closed it, React flushed synchronously, the parent re-rendered
   * with a fresh `onClose` for the second popover, and that unsubscribed the very listener the
   * same keystroke was still on its way to. One Escape closed one popover, and the second needed
   * another press.
   */
  const close = useRef(onClose);
  useEffect(() => {
    close.current = onClose;
  }, [onClose]);
  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') close.current();
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, []);

  const viewport = useCallback(
    () => ({ width: window.innerWidth, height: window.innerHeight }),
    [],
  );

  /*
   * `useMove` normalises mouse, touch and arrow keys onto one delta stream and reports
   * which one produced it. Keyboard moves arrive as one event per press with a ±1 delta,
   * so they are scaled to a usable step; pointer moves are already in pixels.
   */
  const { moveProps } = useMove({
    onMoveStart: () => {
      dragging.current = current.current;
    },
    onMove: (event) => {
      const scale = event.pointerType === 'keyboard' ? KEYBOARD_STEP : 1;
      const from = dragging.current ?? current.current;
      const next = movePlacement(
        from,
        { x: event.deltaX * scale, y: event.deltaY * scale },
        viewport(),
      );
      dragging.current = next;
      setPlacement(next);
    },
    onMoveEnd: () => {
      const settled = dragging.current;
      dragging.current = null;
      // A pinned popover keeps whatever the author dragged it to; an unpinned one does not
      // start remembering merely because it was moved.
      if (settled && pinned) onPinnedChange(settled);
    },
  });

  const beginResize = (edge: ResizeEdge) => (event: React.PointerEvent<HTMLDivElement>) => {
    resizing.current = {
      edge,
      from: current.current,
      pointer: { x: event.clientX, y: event.clientY },
      latest: current.current,
    };
    event.currentTarget.setPointerCapture(event.pointerId);
    event.stopPropagation();
  };

  const continueResize = (event: React.PointerEvent<HTMLDivElement>) => {
    const gesture = resizing.current;
    if (!gesture || !event.currentTarget.hasPointerCapture(event.pointerId)) return;
    // Relative to where the gesture started, not to where the corner is: the pointer is
    // several pixels inside the handle, and an absolute mapping would snap the edge to the
    // cursor on the first move.
    const next = resizePlacement(
      gesture.from,
      { x: event.clientX - gesture.pointer.x, y: event.clientY - gesture.pointer.y },
      gesture.edge,
      viewport(),
    );
    gesture.latest = next;
    setPlacement(next);
  };

  const endResize = () => {
    const gesture = resizing.current;
    resizing.current = null;
    // A pinned popover keeps whatever it was resized to; an unpinned one does not start
    // remembering merely because it was resized.
    if (gesture && pinned) onPinnedChange(gesture.latest);
  };

  return (
    <section
      ref={surfaceRef}
      className={className}
      role="dialog"
      aria-modal="false"
      aria-label={title}
      style={{
        top: placement.y,
        left: placement.x,
        width: placement.width,
        height: placement.height,
      }}
    >
      <header>
        <div
          className="tool-popover-drag"
          tabIndex={0}
          role="group"
          aria-label={moveLabel}
          {...moveProps}
        >
          <span className="tool-popover-grip" aria-hidden="true">
            <i />
            <i />
            <i />
          </span>
          <strong>{title}</strong>
        </div>
        <button
          type="button"
          className="tool-popover-pin"
          aria-label={pinLabel}
          aria-pressed={pinned !== null}
          onClick={() => onPinnedChange(pinned === null ? placement : null)}
        >
          {/* A pushpin seen from the side: head, shaft, point. */}
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path d="M9 4h6l-1 7 4 3v2H6v-2l4-3z" />
            <path d="M12 16v4" />
          </svg>
        </button>
        <CloseButton label={closeLabel} onClick={onClose} />
      </header>
      <div className="tool-popover-source" data-tool={tool}>
        {source}
      </div>
      {children}
      {footer === undefined ? null : <footer>{footer}</footer>}
      {EDGES.map(({ edge, className: handleClass }) => (
        <div
          key={edge}
          className={`tool-popover-resize ${handleClass}`}
          onPointerDown={beginResize(edge)}
          onPointerMove={continueResize}
          onPointerUp={endResize}
          onPointerCancel={endResize}
        />
      ))}
    </section>
  );
}
