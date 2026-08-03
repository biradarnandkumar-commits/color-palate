/**
 * NEORISE design tokens.
 *
 * Palette is deliberately quiet — the 150 paint colors are the visual
 * content of this app, so the UI chrome itself stays out of their way
 * rather than competing with a bold brand accent.
 */

export const tokens = {
  color: {
    // "plaster" background — warm-grey, not the generic cream-#F4F1EA default
    surface: "#EDEBE6",
    surfaceRaised: "#F7F6F3",
    ink: "#232220",
    inkMuted: "#6B6660",
    // quiet UI accent — used for chrome/focus states only, never for the
    // swatches themselves
    accent: "#52606D",
    accentMuted: "#8A97A3",
    border: "#D9D5CC",
  },
  font: {
    ui: '"Inter", system-ui, sans-serif',
    // shade codes (NEO-0123) read like real product codes in mono
    mono: '"IBM Plex Mono", "SF Mono", monospace',
  },
  // Minimum touch target per WCAG 2.5.5 / Apple HIG — applied uniformly so
  // tap accuracy on mobile matches click accuracy on desktop, rather than
  // shrinking targets on the assumption that a mouse is more precise.
  minTouchTarget: 44,
} as const;
