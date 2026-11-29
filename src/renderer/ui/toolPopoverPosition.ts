/**
 * Geometry for the tool-class popovers.
 *
 * Every function here is pure and takes the viewport explicitly, so the whole placement
 * path is testable without a DOM — which is the point. The previous placement read
 * `window.innerHeight - 520` and `window.innerWidth - 540`: two presumed content heights
 * that held the popover inside the window only while its content stayed under them. Those
 * constants are deleted, not ported. Nothing below presumes a content size: the caller
 * measures the rendered box and passes it in.
 *
 * The one geometric constant that remains is the margin kept against each viewport edge,
 * which is a declared containment guarantee rather than a guess about content.
 */

/** Gap kept between a tool popover and every viewport edge. From mockup 007 (16px). */
export const VIEWPORT_MARGIN = 16;

/**
 * Smallest a popover may be resized to, from mockup 007. Declared here rather than in the
 * stylesheet because the chassis writes width and height as inline style: two authorities
 * for one box is how a clamp silently stops applying.
 */
export const MIN_SIZE: Size = { width: 360, height: 240 };

/** Opening size, from mockup 007. */
export const DEFAULT_SIZE: Size = { width: 520, height: 440 };

/** Step taken by one arrow key press while the drag handle has focus. */
export const KEYBOARD_STEP = 12;

export interface Size {
  width: number;
  height: number;
}

export interface Point {
  x: number;
  y: number;
}

export interface Placement extends Point, Size {}

export interface Viewport {
  width: number;
  height: number;
}

/** Which edge a resize gesture pulls. `corner` pulls both. */
export type ResizeEdge = 'right' | 'bottom' | 'corner';

function clamp(value: number, minimum: number, maximum: number): number {
  return Math.min(Math.max(value, minimum), maximum);
}

/**
 * Fits a size inside the viewport, margins included.
 *
 * When the viewport is narrower than the minimum the minimum yields: a popover pinned to
 * its minimum width in a 300px window would hang off the edge, and containment is the
 * property under test. This is why the minimum is expressed as `Math.min(MIN, available)`
 * rather than as a floor.
 */
export function clampSize(size: Size, viewport: Viewport): Size {
  const availableWidth = Math.max(0, viewport.width - VIEWPORT_MARGIN * 2);
  const availableHeight = Math.max(0, viewport.height - VIEWPORT_MARGIN * 2);
  return {
    width: clamp(size.width, Math.min(MIN_SIZE.width, availableWidth), availableWidth),
    height: clamp(size.height, Math.min(MIN_SIZE.height, availableHeight), availableHeight),
  };
}

/**
 * Fits a top-left corner so that a box of `size` stays inside the viewport.
 *
 * `size` must already be viewport-fitted; when it is not, the box is pushed against the
 * top-left margin, which is the best containment available for a box too large to contain.
 */
export function clampPoint(point: Point, size: Size, viewport: Viewport): Point {
  const maximumX = viewport.width - size.width - VIEWPORT_MARGIN;
  const maximumY = viewport.height - size.height - VIEWPORT_MARGIN;
  return {
    x: maximumX < VIEWPORT_MARGIN ? VIEWPORT_MARGIN : clamp(point.x, VIEWPORT_MARGIN, maximumX),
    y: maximumY < VIEWPORT_MARGIN ? VIEWPORT_MARGIN : clamp(point.y, VIEWPORT_MARGIN, maximumY),
  };
}

/** Fits a whole placement — size first, because the size decides how far the corner may go. */
export function containPlacement(placement: Placement, viewport: Viewport): Placement {
  const size = clampSize(placement, viewport);
  const point = clampPoint(placement, size, viewport);
  return { ...point, ...size };
}

export interface OpeningPlacement {
  /** Screen coordinates of the thing the tool operates on, when there is one. */
  anchor: Point | null;
  /** Placement kept by a previous pinned session, if the tool is pinned. */
  stored: Placement | null;
  /** Size to open at when nothing is stored. */
  size?: Size;
  viewport: Viewport;
}

/**
 * Where a popover opens.
 *
 * A stored placement wins over the anchor — that is what pinning means (I4) — but never
 * over containment: a position kept from a larger window is clamped, not honoured (I2
 * dominates I4).
 */
export function openingPlacement({ anchor, stored, size, viewport }: OpeningPlacement): Placement {
  if (stored) return containPlacement(stored, viewport);
  const opening = size ?? DEFAULT_SIZE;
  return containPlacement(
    { ...(anchor ?? { x: VIEWPORT_MARGIN, y: VIEWPORT_MARGIN }), ...opening },
    viewport,
  );
}

/** Applies a drag delta, contained. */
export function movePlacement(placement: Placement, delta: Point, viewport: Viewport): Placement {
  const point = clampPoint(
    { x: placement.x + delta.x, y: placement.y + delta.y },
    placement,
    viewport,
  );
  return { ...placement, ...point };
}

/**
 * Applies a resize delta, contained.
 *
 * The top-left corner is fixed, so the space a resize may claim is what lies between that
 * corner and the far margin — not the whole viewport.
 */
export function resizePlacement(
  placement: Placement,
  delta: Point,
  edge: ResizeEdge,
  viewport: Viewport,
): Placement {
  const availableWidth = Math.max(0, viewport.width - VIEWPORT_MARGIN - placement.x);
  const availableHeight = Math.max(0, viewport.height - VIEWPORT_MARGIN - placement.y);
  const wanted = {
    width: edge === 'bottom' ? placement.width : placement.width + delta.x,
    height: edge === 'right' ? placement.height : placement.height + delta.y,
  };
  return {
    x: placement.x,
    y: placement.y,
    width: clamp(wanted.width, Math.min(MIN_SIZE.width, availableWidth), availableWidth),
    height: clamp(wanted.height, Math.min(MIN_SIZE.height, availableHeight), availableHeight),
  };
}

/** True when a placement is wholly inside the viewport with the full margin on every side. */
export function isContained(placement: Placement, viewport: Viewport): boolean {
  return (
    placement.x >= VIEWPORT_MARGIN &&
    placement.y >= VIEWPORT_MARGIN &&
    placement.x + placement.width <= viewport.width - VIEWPORT_MARGIN &&
    placement.y + placement.height <= viewport.height - VIEWPORT_MARGIN
  );
}
