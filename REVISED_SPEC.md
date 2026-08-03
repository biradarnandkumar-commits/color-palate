# NEORISE Minimalist Color Universe & Smart Visualizer — Revised Spec

This is a corrected version of the original master prompt. Changes from the
original are marked **[FIXED]** or **[SCOPED]** with a short rationale so you
can see exactly what changed and why before handing this to a code generator.

---

## 1. Core Objectives & Scope

- **The 150-Color Master System:** A curated database of 150 architectural
  minimalist shades across 5 families (30 each), stored with real CIELAB
  (L*a*b*) coordinates. **[FIXED]** This is treated as a *content curation
  task*, not auto-generated filler — see Section 3a.
- **60:30:10 Design Framework:** Suggest balanced palettes for uploaded
  spaces using the standard architectural proportion rule.
- **Mobile Color-Matching Pipeline:** Accept HEX/RGB/CIELAB input, or a photo
  of a physical swatch, and match against the 150-color database using
  **true CIEDE2000** (not Euclidean Lab distance). **[FIXED]** — see Section 4b.
- **AI-Driven Room Visualizer:** Recolor a photographed wall while preserving
  texture, shadow, and lighting, via **manual region selection in v1**, with
  automatic segmentation explicitly deferred to v2. **[SCOPED]** — see
  Section 4c.

---

## 2. Tech Stack & Architecture

Unchanged — this part of the original spec was sound:

- **Frontend:** React 19 / Vite / TypeScript / Tailwind / Lucide React
- **Hosting:** Cloudflare Pages (`wrangler.toml`, SPA routing)
- **Backend:** Supabase (PostgreSQL, RLS, Storage)
- **Color Engine:** Custom TypeScript CIEDE2000 implementation
- **State:** Zustand or React Context

---

## 3. Database Schema

### `colors` table — unchanged structure, one addition:
```
id, shade_code, name, family_id, hex_code,
l_val DECIMAL, a_val DECIMAL, b_val DECIMAL,
category_role VARCHAR ('Base' | 'Structure' | 'Focus'),
created_at TIMESTAMP
```

### `user_palettes` table — unchanged structure, **[FIXED]** add explicit RLS:
```sql
alter table user_palettes enable row level security;

create policy "Users can read their own palettes"
  on user_palettes for select
  using (auth.uid() = user_id);

create policy "Users can insert their own palettes"
  on user_palettes for insert
  with check (auth.uid() = user_id);

create policy "Users can update their own palettes"
  on user_palettes for update
  using (auth.uid() = user_id);

create policy "Users can delete their own palettes"
  on user_palettes for delete
  using (auth.uid() = user_id);
```
The original spec said "RLS enabled" but specified no policies — without
policies, RLS-enabled tables reject *all* access by default, which would
have silently broken the app.

### 3a. **[FIXED]** The 150-color dataset is a curation task, not boilerplate

Auto-generating 150 Lab triples without care risks: near-duplicate shades,
out-of-gamut Lab values that don't correspond to any real paint, and uneven
coverage within a family. Recommended process:

1. Programmatically sample candidate colors per family (e.g., sweep L*/a*/b*
   ranges appropriate to that family — see below).
2. Convert every candidate to sRGB and **reject any point that falls outside
   the sRGB gamut** (a real screen/paint can't display it).
3. Enforce a minimum pairwise ΔE2000 of ~8–10 between all colors in the same
   family, so no two of the 30 are perceptually near-duplicates.
4. Human-review the resulting palette before shipping — this is a design
   decision, not something to fully automate.

Rough Lab ranges per family (starting points, not gospel):
| Family | L* range | a* range | b* range |
|---|---|---|---|
| Pure Whites & Luminous Tints | 88–98 | -2 to 3 | -3 to 6 |
| Warm Greiges & Architectural Taupes | 55–85 | 0 to 6 | 4 to 14 |
| Earth, Clay & Terracotta Neutrals | 35–65 | 8 to 22 | 12 to 28 |
| Muted Botanical & Atmospheric Tones | 40–70 | -8 to 4 | -6 to 10 |
| Obsidian & High-Contrast Accents | 5–35 | -2 to 4 | -4 to 4 |

A seed-generation script implementing steps 1–3 is provided as
`generate-seed-colors.ts` (see companion code) — its output still needs
human review per step 4 before going into production.

### `match_color_cielab` → renamed `match_color_ciede2000`

**[FIXED]** True CIEDE2000 is not practical to express as a single closed-form
SQL `ORDER BY` expression (it has piecewise weighting, hue rotation, and
compensation terms). Recommended approach:

1. In SQL, do a cheap **pre-filter** on Euclidean Lab distance to get the
   nearest ~20 candidates (uses a simple index-friendly expression).
2. In the application layer (or a Postgres `plpgsql` function, if you want
   it server-side), run true CIEDE2000 over just those ~20 candidates and
   return the true closest match.

This avoids computing full CIEDE2000 over all 150 rows per request while
still returning the perceptually correct nearest match.

---

## 4. Component Specs

### 4a. Master Catalog View — unchanged, original design was fine.

### 4b. Color Value Input & Swatch Scanner — **[FIXED]**

- Accept manual HEX/RGB/CIELAB input as before.
- Canvas-based swatch photo picker as before, BUT:
  - **Drop the "ΔE < 0.8" acceptance threshold.** ΔE < 1.0 is at the edge of
    human perceptibility — real phone-camera captures almost never get this
    close due to white balance and sensor variance. Use realistic bands
    instead:
    - ΔE 0–2: "Excellent match"
    - ΔE 2–5: "Good match"
    - ΔE 5–10: "Approximate match — verify in person before ordering"
    - ΔE > 10: "No close match found" (show nearest 3 anyway, don't just fail)
  - **Don't display a fabricated confidence percentage** (e.g. "96%
    accuracy") — there's no ground truth to compute that against from a
    single uncalibrated photo. Show the ΔE band label instead; it's honest
    about what the app actually knows.
  - Optional accuracy improvement: prompt the user to include a known white
    or gray reference object in-frame, and use it to white-balance the
    captured pixel before Lab conversion. Not required for v1, but flag it
    as the single highest-impact accuracy improvement available.

### 4c. Real-Time House & Room Visualizer — **[SCOPED]**

- **v1 (ship this first):** Manual lasso/polygon wall selection tool. This
  is well-scoped, buildable in a normal timeframe, and gives the user full
  control over the masked region.
- **v2 (separate project phase):** Automatic wall segmentation. This needs
  a real trained segmentation model (e.g. a hosted segmentation API, or an
  on-device model) — it is a distinct, substantial piece of engineering and
  should not be scoped as a "canvas overlay" detail alongside the rest of
  the UI work. Budget it as its own milestone.
- **Rendering (unchanged, this part was correct):** Recolor via a
  luminosity-preserving blend (`multiply` blend mode, or an HSL-space
  swap that keeps original L/lightness and shadow detail) so texture and
  shading survive the recolor. Avoid flat alpha-overlay fills — they look
  fake.
- **60:30:10 auto-apply:** unchanged from original spec.

### 4d. WhatsApp / Dealer Export — **[FIXED]**

- Same concept as original. One concrete fix: **URL-encode the text payload**
  (`encodeURIComponent(...)`) before appending to `https://wa.me/?text=...`,
  or special characters (line breaks, `&`, `#`) will break the link.

---

## 5. Engineering Guidelines — one addition

All original guidelines (null safety, responsive design, type safety,
performance) stand. Added:

- **Image handling:** Compress/resize user-uploaded house photos client-side
  (e.g. cap at ~2000px longest edge, re-encode as JPEG ~80% quality) before
  upload to Supabase Storage. Uncompressed phone photos (5–15MB) will be slow
  to upload and costly to store at scale.
- **Low-confidence match state:** Explicitly design the UI for "no good
  color match" (ΔE > 10 case above) — this is a normal outcome, not an
  error, and needs its own state rather than falling through to a generic
  error boundary.

---

## What changed, at a glance

| Area | Original | Revised |
|---|---|---|
| Match formula | Labeled "ΔE2000" but specified plain Lab Euclidean distance | Real CIEDE2000, via SQL pre-filter + app-layer exact rank |
| Match threshold | ΔE < 0.8 (near-impossible from a phone photo) | Banded thresholds (0–2 / 2–5 / 5–10 / >10) with honest labeling |
| Confidence score | Fabricated percentage ("96% accuracy") | ΔE band label, no fake precision |
| Wall segmentation | "Lightweight AI segmentation overlay" (1 line) | v1 = manual lasso (shippable); v2 = real segmentation model (separate milestone) |
| 150-color dataset | Implied auto-generatable | Curation process with gamut checks + min-ΔE spacing + human review |
| RLS | "Enabled" with no policies (= all access denied) | Explicit policies per operation |
| Image uploads | Not addressed | Client-side compression before upload |
