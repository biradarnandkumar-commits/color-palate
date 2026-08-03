# Performance & UX Notes — App-in-Use Enhancements

Practical additions on top of the base spec, focused on how the app *feels*
while someone is actually using it (not initial page load, which the base
Cloudflare Pages / Vite setup already handles reasonably).

## 1. Treat the color catalog as static content
The 150 colors change rarely (only via a new migration). Don't refetch them
on every visit:
- Client: fetch once, cache indefinitely (React Query with `staleTime:
  Infinity`, or a simple module-level cache) — only refetch on explicit
  pull-to-refresh or app version bump.
- Edge: put a long `Cache-Control` header (e.g. `max-age=3600,
  stale-while-revalidate=86400`) on the endpoint that serves the color list,
  so Cloudflare's edge cache absorbs repeat requests instead of hitting
  Supabase every time.

## 2. Swatch scanner — debounce and give immediate feedback
- Debounce the canvas tap → color-match request (~150–250ms) if the user is
  tapping around to find the right spot, so you're not firing a DB query on
  every tap.
- Show a skeleton/pulse state on the match result the instant the tap
  happens, before the network response returns — the perceived latency of
  "something happened" matters more here than actual round-trip time.
- Cache the last N match results client-side (same photo, same tap point →
  don't re-query).

## 3. Wall visualizer — keep recoloring off the main thread where possible
- Do the canvas blend/recolor operation in a Web Worker or via
  `OffscreenCanvas` if the room photo is large, so the color-swap doesn't
  jank the UI thread on mid-range phones.
- Downscale the working image for live preview while the user is trying
  different colors (e.g. 800px wide), and only do a full-resolution render
  once they confirm a choice — this is the difference between an
  instant-feeling color swap and a laggy one.

## 4. Palette save/update — optimistic UI
- When a user saves a 60:30:10 palette, update the UI immediately and sync
  to Supabase in the background, rolling back only on actual failure. Don't
  block the UI on the round-trip for what's a low-stakes write.

## 5. Image uploads — compress before, not after
- Already noted in the revised spec: resize/compress room photos client-side
  before upload (cap ~2000px, ~80% JPEG quality). This is as much a UX win
  as a storage-cost win — a 12MB phone photo uploading over mobile data is
  where users actually bail.

## 6. Connection pooling at scale
- Use Supabase's pooled connection string (Supavisor, transaction mode) for
  the app's runtime queries rather than a direct Postgres connection —
  matters once concurrent users go beyond a handful, since direct
  connections are a limited, expensive resource.

## 7. Loading states, generally
- Every network-dependent view (catalog load, match result, palette list)
  needs an explicit skeleton/loading state — not a blank screen, not a
  spinner-only screen. Match the skeleton's shape to the eventual content
  (e.g. gray swatch-shaped blocks for the catalog grid) so the layout
  doesn't jump when data arrives.
