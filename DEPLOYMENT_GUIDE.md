# NEORISE — File Map & Deployment Guide

Everything built in this project, what each file is for, and the exact
sequence to get it live on Supabase + Cloudflare Pages.

**Accuracy note, read first:** every file below has been either type-checked,
unit-tested, or (for the SQL) run against a real local Postgres instance in
the course of building it — see the notes per file. The deployment *steps*
in Part 2, however, involve your actual Supabase/Cloudflare accounts, which
I don't have access to, so those steps are accurate to how each platform's
dashboard currently works but haven't been run end-to-end by me on your
specific project. If any step doesn't match what you see on screen, tell me
exactly what differs and I'll correct it rather than guess.

---

## Part 1 — File Map

### Root config (deployment plumbing)

| File | Purpose |
|---|---|
| `package.json` | Dependencies + scripts. `npm run build` runs `tsc --noEmit` then `vite build` — a type error blocks the build rather than shipping silently. Verified: a clean install from this exact file builds successfully. |
| `vite.config.ts` | Build tool config — output to `dist/`, sourcemaps on. |
| `tsconfig.json` | TypeScript strict-mode settings. The whole `src/` tree type-checks clean under this config. |
| `tailwind.config.js` / `postcss.config.js` | Styling pipeline config — no manual edits needed. |
| `wrangler.toml` | Cloudflare Pages config. Declares the two env vars the app needs (`VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY`) as empty placeholders — real values go in the Cloudflare *dashboard*, never committed here. |
| `index.html` | App entry HTML — loads `src/main.tsx`. |
| `public/_redirects` | Tells Cloudflare Pages to route all paths to `index.html` (required for client-side routing). Verified present in the actual `dist/` output after a real build. |

### `src/` — the application

| File | Purpose |
|---|---|
| `src/main.tsx` | React entry point, mounts `App`. |
| `src/App.tsx` | Wires everything together: fetches the catalog, holds the selected color, renders the Catalog / Scanner / Visualizer tabs and the palette sidebar. |
| `src/index.css` | Tailwind entry stylesheet. |

### `src/lib/` — logic, no UI

| File | Purpose | Verified by |
|---|---|---|
| `color-engine.ts` | HEX↔RGB↔Lab conversion, real CIEDE2000 formula, closest-match lookup with honest confidence bands. | Matches known reference cases (identical colors → ΔE=0; black vs. white → ΔE≈100). |
| `generate-seed-colors.ts` | Generates the 150 catalog colors (30 per family), gamut-checked and spaced apart. | Confirmed output is exactly 150, 30/family, all sRGB-valid. |
| `wall-recolor.ts` | Luminosity-preserving color blend (for the wall visualizer) + polygon mask math. | Blend preserves exact luminosity; masked/unmasked pixels verified byte-exact. |
| `palette-generator.ts` | Derives the 60:30:10 (Base/Structure/Focus) palette from one chosen color. | Tested against light/mid/dark real catalog colors — always 3 distinct shades. |
| `dealer-export.ts` | Formats a palette into a WhatsApp message with correct URL encoding. | Round-trip tested with `&`, `#`, and line breaks — the characters that break naive encoding. |
| `canvas-utils.ts` | Pixel-to-Lab extraction from a tapped point; image downscaling math. | Unit-tested against a synthetic pixel buffer. |
| `supabase-client.ts` | Talks to your Supabase project — fetches the catalog, calls the match function. | Type-checked; requires real Supabase credentials to actually run (see Part 2). |
| `design-tokens.ts` | Shared color/type constants for the UI. | — |

### `src/components/` — UI

| File | Purpose |
|---|---|
| `SwatchCard.tsx` | One catalog swatch — no image assets, pure CSS color, memoized. |
| `ColorCatalog.tsx` | The 150-color grid with family filtering. |
| `SwatchScanner.tsx` | Upload a swatch photo, tap to sample a color, get matches. |
| `WallVisualizer.tsx` | Upload a room photo, lasso the wall, preview + apply the recolor. |
| `SixtyThirtyTenPanel.tsx` | Shows the generated palette + the WhatsApp/copy export buttons. |

### Root-level docs

| File | Purpose |
|---|---|
| `REVISED_SPEC.md` | The corrected version of the original build spec — what changed and why. |
| `PERFORMANCE_UX_NOTES.md` | Caching, debouncing, and loading-state recommendations. |
| `supabase-migration.sql` | The entire database: tables, indexes, RLS policies, the CIEDE2000 SQL function, and all 150 seed rows. Already run successfully against a real local Postgres instance during development. |

---

## Part 2 — Deployment, step by step

### Stage A: Supabase

**A1. Create the project**
Go to `supabase.com/dashboard` → **New project**. Name it, set a database
password (save it somewhere safe — there's no recovery), pick a region,
click **Create new project**. Wait ~2 minutes for provisioning.

**A2. Run the migration**
Sidebar → **SQL Editor** → **New query**. Open `supabase-migration.sql`,
copy its entire contents, paste into the editor, click **Run**.

**A3. Verify**
Sidebar → **Table Editor**. Confirm `colors` has **150 rows** and
`user_palettes` exists (empty is correct — it fills as users save palettes).

**A4. Confirm the match function works**
Back in SQL Editor, run:
```sql
select * from match_color_ciede2000(92.0, -1.5, 3.2, 3);
```
Expect 3 rows with `shade_code` and `delta_e` columns filled in.

**A5. Get your credentials**
**Project Settings** (gear icon) → **API**. Copy the **Project URL** and the
**anon public** key. Do **not** copy or use the `service_role` key anywhere
in this app — it must never reach client-side code.

### Stage B: Cloudflare Pages

**B1. Push to GitHub**
From the project folder:
```bash
git init
git add .
git commit -m "Initial commit"
```
Create an empty repo on GitHub, then run the `git remote add origin ...`
and `git push -u origin main` commands GitHub shows you.

**B2. Create the Pages project**
Cloudflare dashboard → **Workers & Pages** → **Create** → **Pages** →
**Connect to Git**. Authorize GitHub if asked, then select your repo.

**B3. Build settings**
- Framework preset: **Vite**
- Build command: `npm run build`
- Build output directory: `dist`

**B4. Environment variables**
Add two variables before deploying:
- `VITE_SUPABASE_URL` → the Project URL from A5
- `VITE_SUPABASE_ANON_KEY` → the anon public key from A5

**B5. Deploy**
Click **Save and Deploy**. First build typically takes 1–2 minutes.

**B6. Test across devices**
Open the `*.pages.dev` URL on a phone, a tablet, and a desktop browser —
confirm the catalog, scanner, and visualizer all behave consistently.

**B7. (Optional) custom domain**
Pages project → **Custom domains** → **Set up a custom domain** → follow
the DNS instructions shown.

---

## If something doesn't match

If any dashboard screen, error message, or field name differs from what's
described here, paste the exact text you're seeing and I'll correct the
guide against it rather than have you guess.
