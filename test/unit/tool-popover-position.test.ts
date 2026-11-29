import { describe, expect, it } from 'vitest';
import {
  clampPoint,
  clampSize,
  containPlacement,
  DEFAULT_SIZE,
  isContained,
  MIN_SIZE,
  movePlacement,
  openingPlacement,
  resizePlacement,
  VIEWPORT_MARGIN,
} from '../../src/renderer/ui/toolPopoverPosition.js';
import type { Placement, Viewport } from '../../src/renderer/ui/toolPopoverPosition.js';

/**
 * Invariants I2 (a tool popover is always fully within the viewport) and I4 (position
 * persistence is per-tool, opt-in, and never overrides containment).
 *
 * The counterexample every case here has to defeat is the placement this replaces:
 * `Math.min(window.innerHeight - 520, …)`, which contained the popover only while its
 * content stayed under 520px tall. Nothing below is allowed to pass by presuming a size —
 * the size is always an input.
 */

const wide: Viewport = { width: 1440, height: 900 };
/** Deliberately shorter than the popover's own opening height. */
const short: Viewport = { width: 1200, height: 600 };

describe('clampSize', () => {
  it('leaves a size that already fits alone', () => {
    expect(clampSize(DEFAULT_SIZE, wide)).toEqual(DEFAULT_SIZE);
  });

  it('shrinks a size to the viewport less both margins', () => {
    expect(clampSize({ width: 5000, height: 5000 }, wide)).toEqual({
      width: 1440 - VIEWPORT_MARGIN * 2,
      height: 900 - VIEWPORT_MARGIN * 2,
    });
  });

  it('grows a size up to the minimum', () => {
    expect(clampSize({ width: 10, height: 10 }, wide)).toEqual(MIN_SIZE);
  });

  it('lets the minimum yield when the viewport is smaller than it', () => {
    // A floor would put the box outside a 300×300 window, and containment is the property.
    // The 240px minimum height still fits 300-32=268, so only the width has to yield.
    expect(clampSize(MIN_SIZE, { width: 300, height: 300 })).toEqual({
      width: 300 - VIEWPORT_MARGIN * 2,
      height: MIN_SIZE.height,
    });
    expect(clampSize(MIN_SIZE, { width: 300, height: 200 })).toEqual({
      width: 300 - VIEWPORT_MARGIN * 2,
      height: 200 - VIEWPORT_MARGIN * 2,
    });
  });
});

describe('clampPoint', () => {
  const size = { width: 520, height: 440 };

  it('leaves a point that already fits alone', () => {
    expect(clampPoint({ x: 300, y: 200 }, size, wide)).toEqual({ x: 300, y: 200 });
  });

  it('clamps against the left and top edges', () => {
    expect(clampPoint({ x: -400, y: -400 }, size, wide)).toEqual({
      x: VIEWPORT_MARGIN,
      y: VIEWPORT_MARGIN,
    });
  });

  it('clamps against the right and bottom edges', () => {
    expect(clampPoint({ x: 9000, y: 9000 }, size, wide)).toEqual({
      x: 1440 - 520 - VIEWPORT_MARGIN,
      y: 900 - 440 - VIEWPORT_MARGIN,
    });
  });

  it('pushes a box too large to contain against the top-left margin', () => {
    expect(clampPoint({ x: 500, y: 500 }, { width: 2000, height: 2000 }, wide)).toEqual({
      x: VIEWPORT_MARGIN,
      y: VIEWPORT_MARGIN,
    });
  });
});

describe('openingPlacement', () => {
  it('opens at the anchor when nothing is stored', () => {
    const placement = openingPlacement({
      anchor: { x: 240, y: 180 },
      stored: null,
      viewport: wide,
    });
    expect(placement).toEqual({ x: 240, y: 180, ...DEFAULT_SIZE });
    expect(isContained(placement, wide)).toBe(true);
  });

  it('contains an anchor that would hang off the bottom of a short window', () => {
    // The case the deleted `innerHeight - 520` constant was standing in for. Here the
    // popover is 440 tall in a 600 tall window: the only contained y is 600-440-16 = 144.
    const placement = openingPlacement({
      anchor: { x: 40, y: 520 },
      stored: null,
      viewport: short,
    });
    expect(placement.y).toBe(short.height - placement.height - VIEWPORT_MARGIN);
    expect(isContained(placement, short)).toBe(true);
  });

  it('opens at the top-left margin when there is no anchor at all', () => {
    const placement = openingPlacement({ anchor: null, stored: null, viewport: wide });
    expect(placement).toEqual({ x: VIEWPORT_MARGIN, y: VIEWPORT_MARGIN, ...DEFAULT_SIZE });
  });

  it('honours a stored placement over the anchor — that is what pinning means', () => {
    const stored: Placement = { x: 700, y: 300, width: 640, height: 500 };
    expect(openingPlacement({ anchor: { x: 10, y: 10 }, stored, viewport: wide })).toEqual(stored);
  });

  it('clamps a stored placement kept from a larger window rather than honouring it', () => {
    // I4 explicitly yields to I2: a position from a 2560×1440 session must not open
    // off-screen in a 1200×600 one.
    const stored: Placement = { x: 2100, y: 1200, width: 900, height: 800 };
    const placement = openingPlacement({ anchor: null, stored, viewport: short });
    expect(isContained(placement, short)).toBe(true);
    // 900 wide still fits 1200-32, so only the height is cut and the corner slides left
    // to 1200-900-16. The stored geometry is respected as far as containment allows and
    // no further.
    expect(placement).toEqual({
      x: short.width - 900 - VIEWPORT_MARGIN,
      y: VIEWPORT_MARGIN,
      width: 900,
      height: short.height - VIEWPORT_MARGIN * 2,
    });
  });

  it('contains a requested size taller than the whole viewport', () => {
    const placement = openingPlacement({
      anchor: { x: 0, y: 0 },
      stored: null,
      size: { width: 520, height: 2000 },
      viewport: short,
    });
    expect(isContained(placement, short)).toBe(true);
    expect(placement.height).toBe(short.height - VIEWPORT_MARGIN * 2);
  });
});

describe('movePlacement', () => {
  const start: Placement = { x: 400, y: 300, ...DEFAULT_SIZE };

  it('applies the delta when the result fits', () => {
    expect(movePlacement(start, { x: -50, y: 25 }, wide)).toEqual({ ...start, x: 350, y: 325 });
  });

  it('stays contained when dragged hard at each of the four edges', () => {
    const corners = [
      { x: -5000, y: -5000 },
      { x: 5000, y: -5000 },
      { x: -5000, y: 5000 },
      { x: 5000, y: 5000 },
    ];
    for (const delta of corners) {
      const moved = movePlacement(start, delta, wide);
      expect(isContained(moved, wide), `delta ${JSON.stringify(delta)}`).toBe(true);
      expect(moved.width).toBe(start.width);
      expect(moved.height).toBe(start.height);
    }
  });
});

describe('resizePlacement', () => {
  const start: Placement = { x: 100, y: 100, ...DEFAULT_SIZE };

  it('grows only the width from the right edge', () => {
    expect(resizePlacement(start, { x: 60, y: 60 }, 'right', wide)).toEqual({
      ...start,
      width: 580,
    });
  });

  it('grows only the height from the bottom edge', () => {
    expect(resizePlacement(start, { x: 60, y: 60 }, 'bottom', wide)).toEqual({
      ...start,
      height: 500,
    });
  });

  it('grows both from the corner', () => {
    expect(resizePlacement(start, { x: 60, y: 60 }, 'corner', wide)).toEqual({
      ...start,
      width: 580,
      height: 500,
    });
  });

  it('never grows past the far margin, measured from the fixed top-left corner', () => {
    const resized = resizePlacement(start, { x: 9000, y: 9000 }, 'corner', wide);
    expect(resized).toEqual({
      ...start,
      width: wide.width - VIEWPORT_MARGIN - start.x,
      height: wide.height - VIEWPORT_MARGIN - start.y,
    });
    expect(isContained(resized, wide)).toBe(true);
  });

  it('never shrinks below the minimum', () => {
    expect(resizePlacement(start, { x: -9000, y: -9000 }, 'corner', wide)).toEqual({
      ...start,
      ...MIN_SIZE,
    });
  });
});

describe('containPlacement', () => {
  it('is idempotent — reflowing an already contained placement changes nothing', () => {
    const once = containPlacement({ x: 5000, y: 5000, width: 5000, height: 5000 }, short);
    expect(containPlacement(once, short)).toEqual(once);
    expect(isContained(once, short)).toBe(true);
  });

  it('re-contains after the window shrinks under the popover', () => {
    const before: Placement = { x: 900, y: 700, ...DEFAULT_SIZE };
    expect(isContained(before, wide)).toBe(false);
    expect(isContained(containPlacement(before, wide), wide)).toBe(true);
    expect(isContained(containPlacement(before, short), short)).toBe(true);
  });
});

describe('isContained', () => {
  it('rejects a box that overlaps a margin by one pixel', () => {
    expect(isContained({ x: VIEWPORT_MARGIN - 1, y: 100, ...DEFAULT_SIZE }, wide)).toBe(false);
    expect(
      isContained(
        { x: wide.width - DEFAULT_SIZE.width - VIEWPORT_MARGIN + 1, y: 100, ...DEFAULT_SIZE },
        wide,
      ),
    ).toBe(false);
  });
});
