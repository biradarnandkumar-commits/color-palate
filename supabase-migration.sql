-- =============================================================================
-- NEORISE — Supabase Migration
-- Scope: colors table (150-shade catalog), user_palettes table, RLS,
--        indexes, seed data, and a server-side exact CIEDE2000 match function.
--
-- Scalability notes (read before running):
--   - The `colors` table is a small, curated, rarely-changing catalog
--     (150 rows). A brute-force CIEDE2000 scan over 150 rows is fast (sub-ms)
--     and does NOT need an approximate-nearest-neighbor index — that would
--     add complexity for no real benefit at this row count, and CIEDE2000
--     isn't a proper metric distance anyway, so vector/GiST indexes built
--     for Euclidean space (e.g. the `cube` extension) don't apply cleanly
--     to it. If the catalog ever grows into the thousands of rows, revisit
--     with a Euclidean pre-filter index + exact CIEDE2000 re-rank, same
--     two-stage pattern already used in color-engine.ts.
--   - The actual scaling concern for this app is CONCURRENT USERS hitting
--     `user_palettes` and Storage, not catalog size. That's addressed via:
--       (a) an index on user_palettes.user_id (below),
--       (b) using Supabase's connection pooler (Supavisor, transaction mode)
--           for the app's DB connection string instead of a direct
--           connection, so connection count scales with traffic, and
--       (c) treating the `colors` table as effectively static content —
--           see PERFORMANCE_UX_NOTES.md for edge/client caching of it.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. colors table
-- -----------------------------------------------------------------------------

create table if not exists colors (
  id uuid primary key default gen_random_uuid(),
  shade_code varchar(20) unique not null,
  name varchar(100) not null,
  family_id varchar(10) not null,
  hex_code varchar(7) not null,
  l_val decimal(6,3) not null,
  a_val decimal(6,3) not null,
  b_val decimal(6,3) not null,
  category_role varchar(20) not null default 'Base'
    check (category_role in ('Base', 'Structure', 'Focus')),
  created_at timestamptz not null default now()
);

-- Family browsing (the catalog UI filters by family constantly)
create index if not exists idx_colors_family_id on colors (family_id);

-- colors is small enough that a plain index on hex_code is enough for
-- "look up by exact hex" without needing anything fancier.
create index if not exists idx_colors_hex_code on colors (hex_code);

-- colors is public reference data — readable by anyone, writable by no one
-- via the client (seed/update via migrations only).
alter table colors enable row level security;

create policy "Anyone can read colors"
  on colors for select
  using (true);

-- -----------------------------------------------------------------------------
-- 2. user_palettes table
-- -----------------------------------------------------------------------------

create table if not exists user_palettes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  palette_name varchar(100) not null,
  base_color_id uuid references colors(id),
  structure_color_id uuid references colors(id),
  focus_color_id uuid references colors(id),
  created_at timestamptz not null default now()
);

-- Every user_palettes query in the app filters by user_id — this index is
-- what keeps that fast as the user base (and row count) grows.
create index if not exists idx_user_palettes_user_id on user_palettes (user_id);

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

-- -----------------------------------------------------------------------------
-- 3. match_color_ciede2000 — exact CIEDE2000 nearest-match function
--
-- Mirrors color-engine.ts::deltaE2000 exactly (same formula, same constants)
-- so server-side and client-side results always agree. Brute-forces all
-- rows in `colors` — fine at 150 rows; see scalability note at top of file
-- if the catalog grows substantially.
-- -----------------------------------------------------------------------------

create or replace function ciede2000(
  l1 decimal, a1 decimal, b1 decimal,
  l2 decimal, a2 decimal, b2 decimal
) returns decimal as $$
declare
  c1 decimal; c2 decimal; c_bar decimal; c_bar7 decimal; g decimal;
  a1p decimal; a2p decimal; c1p decimal; c2p decimal;
  h1p decimal; h2p decimal;
  delta_lp decimal; delta_cp decimal; delta_hp_deg decimal; delta_hp decimal;
  l_bar_p decimal; c_bar_p decimal; h_bar_p decimal;
  t decimal; delta_theta decimal; c_bar_p7 decimal; rc decimal;
  sl decimal; sc decimal; sh decimal; rt decimal;
  term_l decimal; term_c decimal; term_h decimal;
begin
  c1 := sqrt(a1*a1 + b1*b1);
  c2 := sqrt(a2*a2 + b2*b2);
  c_bar := (c1 + c2) / 2;
  c_bar7 := power(c_bar, 7);
  g := 0.5 * (1 - sqrt(c_bar7 / (c_bar7 + power(25, 7))));

  a1p := a1 * (1 + g);
  a2p := a2 * (1 + g);
  c1p := sqrt(a1p*a1p + b1*b1);
  c2p := sqrt(a2p*a2p + b2*b2);

  -- degrees(atan2(y,x)) returns a value in (-180, 180], so adding 360 puts
  -- it in (180, 540]; subtract 360 only when it's over 360 to normalize
  -- into [0, 360). (Postgres's % operator doesn't accept double precision,
  -- hence the conditional instead of a modulo.)
  h1p := case when b1 = 0 and a1p = 0 then 0
              when degrees(atan2(b1, a1p)) + 360 > 360
                then degrees(atan2(b1, a1p)) + 360 - 360
              else degrees(atan2(b1, a1p)) + 360 end;
  h2p := case when b2 = 0 and a2p = 0 then 0
              when degrees(atan2(b2, a2p)) + 360 > 360
                then degrees(atan2(b2, a2p)) + 360 - 360
              else degrees(atan2(b2, a2p)) + 360 end;

  delta_lp := l2 - l1;
  delta_cp := c2p - c1p;

  if c1p * c2p = 0 then
    delta_hp_deg := 0;
  else
    delta_hp_deg := h2p - h1p;
    if delta_hp_deg > 180 then delta_hp_deg := delta_hp_deg - 360;
    elsif delta_hp_deg < -180 then delta_hp_deg := delta_hp_deg + 360;
    end if;
  end if;
  delta_hp := 2 * sqrt(c1p * c2p) * sin(radians(delta_hp_deg) / 2);

  l_bar_p := (l1 + l2) / 2;
  c_bar_p := (c1p + c2p) / 2;

  if c1p * c2p = 0 then
    h_bar_p := h1p + h2p;
  elsif abs(h1p - h2p) <= 180 then
    h_bar_p := (h1p + h2p) / 2;
  elsif h1p + h2p < 360 then
    h_bar_p := (h1p + h2p + 360) / 2;
  else
    h_bar_p := (h1p + h2p - 360) / 2;
  end if;

  t := 1
    - 0.17 * cos(radians(h_bar_p - 30))
    + 0.24 * cos(radians(2 * h_bar_p))
    + 0.32 * cos(radians(3 * h_bar_p + 6))
    - 0.20 * cos(radians(4 * h_bar_p - 63));

  delta_theta := 30 * exp(-power((h_bar_p - 275) / 25, 2));

  c_bar_p7 := power(c_bar_p, 7);
  rc := 2 * sqrt(c_bar_p7 / (c_bar_p7 + power(25, 7)));

  sl := 1 + (0.015 * power(l_bar_p - 50, 2)) / sqrt(20 + power(l_bar_p - 50, 2));
  sc := 1 + 0.045 * c_bar_p;
  sh := 1 + 0.015 * c_bar_p * t;

  rt := -sin(radians(2 * delta_theta)) * rc;

  term_l := delta_lp / sl;
  term_c := delta_cp / sc;
  term_h := delta_hp / sh;

  return sqrt(term_l*term_l + term_c*term_c + term_h*term_h + rt*term_c*term_h);
end;
$$ language plpgsql immutable;

create or replace function match_color_ciede2000(
  target_l decimal, target_a decimal, target_b decimal,
  result_limit int default 3
) returns table (
  id uuid,
  shade_code varchar,
  name varchar,
  hex_code varchar,
  delta_e decimal
) as $$
begin
  return query
    select
      colors.id,
      colors.shade_code,
      colors.name,
      colors.hex_code,
      ciede2000(target_l, target_a, target_b, colors.l_val, colors.a_val, colors.b_val) as delta_e
    from colors
    order by delta_e asc
    limit result_limit;
end;
$$ language plpgsql stable;

-- Usage: select * from match_color_ciede2000(92.0, -1.5, 3.2, 3);

-- -----------------------------------------------------------------------------
-- 4. Seed data — 150 colors from generate-seed-colors.ts
--
-- IMPORTANT: `name` is currently set equal to `shade_code` as a placeholder.
-- Per REVISED_SPEC.md Section 3a, this candidate set needs human review and
-- real product naming before shipping — don't treat these names as final.
-- -----------------------------------------------------------------------------

insert into colors (shade_code, name, family_id, hex_code, l_val, a_val, b_val, category_role) values
  ('NEO-0101', 'NEO-0101', 'FAM-01', '#DFEAED', 92.0490, -2.9446, -2.8634, 'Base'),
  ('NEO-0102', 'NEO-0102', 'FAM-01', '#E7DDD1', 88.6041, 1.6805, 6.9266, 'Base'),
  ('NEO-0103', 'NEO-0103', 'FAM-01', '#E3D9DC', 87.5391, 3.9856, -0.2295, 'Base'),
  ('NEO-0104', 'NEO-0104', 'FAM-01', '#DEDCD4', 87.7167, -0.4005, 3.9324, 'Base'),
  ('NEO-0105', 'NEO-0105', 'FAM-01', '#DFE4E9', 90.4120, -0.6108, -3.0964, 'Base'),
  ('NEO-0106', 'NEO-0106', 'FAM-01', '#D6D8E1', 86.4495, 0.9839, -4.5631, 'Base'),
  ('NEO-0107', 'NEO-0107', 'FAM-01', '#DEDDDE', 88.2487, 0.4223, -0.2707, 'Base'),
  ('NEO-0108', 'NEO-0108', 'FAM-01', '#F3F7FD', 96.9486, -0.2542, -3.3195, 'Base'),
  ('NEO-0109', 'NEO-0109', 'FAM-01', '#FAF3F1', 96.3479, 1.8535, 1.6703, 'Base'),
  ('NEO-0110', 'NEO-0110', 'FAM-01', '#EBF0ED', 94.4318, -2.2035, 0.8528, 'Base'),
  ('NEO-0111', 'NEO-0111', 'FAM-01', '#DBDBCF', 87.1780, -2.3007, 5.9836, 'Base'),
  ('NEO-0112', 'NEO-0112', 'FAM-01', '#EFEEF1', 94.2518, 0.6950, -1.4648, 'Base'),
  ('NEO-0113', 'NEO-0113', 'FAM-01', '#EFE6E1', 91.7955, 2.1720, 3.6283, 'Base'),
  ('NEO-0114', 'NEO-0114', 'FAM-01', '#FCFAFE', 98.5686, 1.2497, -1.7637, 'Base'),
  ('NEO-0115', 'NEO-0115', 'FAM-01', '#E8DBD7', 88.3689, 3.8507, 3.7243, 'Base'),
  ('NEO-0116', 'NEO-0116', 'FAM-01', '#F8F8EC', 97.3634, -2.2528, 5.7340, 'Base'),
  ('NEO-0117', 'NEO-0117', 'FAM-01', '#F9EBE0', 94.0070, 2.8926, 7.1383, 'Base'),
  ('NEO-0118', 'NEO-0118', 'FAM-01', '#E6E5EF', 91.3588, 2.0353, -4.4250, 'Base'),
  ('NEO-0119', 'NEO-0119', 'FAM-01', '#F1EDDD', 93.5851, -1.2349, 8.1840, 'Base'),
  ('NEO-0120', 'NEO-0120', 'FAM-01', '#F9F9F4', 97.7385, -0.9864, 2.3155, 'Base'),
  ('NEO-0121', 'NEO-0121', 'FAM-01', '#E4E4E0', 90.5458, -0.8341, 1.8495, 'Base'),
  ('NEO-0122', 'NEO-0122', 'FAM-01', '#E9F5FC', 95.8044, -2.4795, -4.6785, 'Base'),
  ('NEO-0123', 'NEO-0123', 'FAM-01', '#EEEDE5', 93.7327, -1.3436, 4.1477, 'Base'),
  ('NEO-0124', 'NEO-0124', 'FAM-01', '#F3EBF0', 93.7503, 3.5216, -1.5488, 'Base'),
  ('NEO-0125', 'NEO-0125', 'FAM-01', '#D3DBDC', 86.7185, -2.3998, -1.4881, 'Base'),
  ('NEO-0126', 'NEO-0126', 'FAM-01', '#FAF8E6', 97.2466, -2.3003, 8.9225, 'Base'),
  ('NEO-0127', 'NEO-0127', 'FAM-01', '#FCF1F2', 96.0871, 3.6298, 0.9134, 'Base'),
  ('NEO-0128', 'NEO-0128', 'FAM-01', '#D8DED8', 87.7791, -2.7234, 2.0246, 'Base'),
  ('NEO-0129', 'NEO-0129', 'FAM-01', '#F1EBE3', 93.3448, 0.7196, 4.7920, 'Base'),
  ('NEO-0130', 'NEO-0130', 'FAM-01', '#DFD7D0', 86.4135, 1.4235, 4.2290, 'Base'),
  ('NEO-0201', 'NEO-0201', 'FAM-02', '#D4C3BB', 79.8822, 4.6612, 6.1759, 'Base'),
  ('NEO-0202', 'NEO-0202', 'FAM-02', '#A19283', 61.4793, 3.3203, 9.8217, 'Base'),
  ('NEO-0203', 'NEO-0203', 'FAM-02', '#CFC0AF', 78.6081, 2.4327, 10.8030, 'Base'),
  ('NEO-0204', 'NEO-0204', 'FAM-02', '#BDAD9B', 71.4659, 2.9758, 11.3669, 'Base'),
  ('NEO-0205', 'NEO-0205', 'FAM-02', '#E3CDB9', 83.6815, 4.3684, 12.4721, 'Base'),
  ('NEO-0206', 'NEO-0206', 'FAM-02', '#B1A59B', 68.5772, 2.3696, 7.0995, 'Base'),
  ('NEO-0207', 'NEO-0207', 'FAM-02', '#8C847C', 55.5016, 1.7653, 4.9474, 'Base'),
  ('NEO-0208', 'NEO-0208', 'FAM-02', '#9F8974', 58.3751, 5.1623, 13.8443, 'Base'),
  ('NEO-0209', 'NEO-0209', 'FAM-02', '#C3B3AB', 74.0686, 4.0110, 6.3928, 'Base'),
  ('NEO-0210', 'NEO-0210', 'FAM-02', '#9C8C85', 59.5573, 4.3553, 6.3141, 'Base'),
  ('NEO-0211', 'NEO-0211', 'FAM-02', '#96938B', 60.8742, 0.0415, 4.3127, 'Base'),
  ('NEO-0212', 'NEO-0212', 'FAM-02', '#92827D', 55.7081, 4.9759, 5.0207, 'Base'),
  ('NEO-0213', 'NEO-0213', 'FAM-02', '#AD9F8C', 66.1731, 1.8607, 11.7325, 'Base'),
  ('NEO-0214', 'NEO-0214', 'FAM-02', '#968C79', 58.6191, 0.3073, 11.3868, 'Base'),
  ('NEO-0215', 'NEO-0215', 'FAM-02', '#BEB6AA', 74.3478, 0.4894, 7.2776, 'Base'),
  ('NEO-0216', 'NEO-0216', 'FAM-02', '#D7CCC0', 82.6275, 1.5571, 7.4789, 'Base'),
  ('NEO-0217', 'NEO-0217', 'FAM-02', '#B19E98', 66.5817, 5.7233, 5.6068, 'Base'),
  ('NEO-0218', 'NEO-0218', 'FAM-02', '#B6A08E', 67.4591, 5.0118, 12.7150, 'Base'),
  ('NEO-0219', 'NEO-0219', 'FAM-02', '#91826F', 55.0610, 2.6876, 12.0538, 'Base'),
  ('NEO-0220', 'NEO-0220', 'FAM-02', '#C6BAA2', 75.8765, 0.2502, 13.6214, 'Base'),
  ('NEO-0221', 'NEO-0221', 'FAM-02', '#A59993', 64.0512, 3.2624, 4.4465, 'Base'),
  ('NEO-0222', 'NEO-0222', 'FAM-02', '#DBCDB6', 83.0110, 0.8535, 13.3862, 'Base'),
  ('NEO-0223', 'NEO-0223', 'FAM-02', '#A2947D', 61.8713, 1.8710, 13.7051, 'Base'),
  ('NEO-0224', 'NEO-0224', 'FAM-02', '#D5BCAB', 77.9997, 5.8513, 12.1252, 'Base'),
  ('NEO-0225', 'NEO-0225', 'FAM-02', '#A29A8E', 63.9915, 0.6512, 7.4783, 'Base'),
  ('NEO-0226', 'NEO-0226', 'FAM-02', '#C7BEB8', 77.5949, 1.8519, 4.0297, 'Base'),
  ('NEO-0227', 'NEO-0227', 'FAM-02', '#A4928F', 62.1052, 5.9579, 4.1898, 'Base'),
  ('NEO-0228', 'NEO-0228', 'FAM-02', '#BEA89B', 70.3142, 5.8406, 9.3346, 'Base'),
  ('NEO-0229', 'NEO-0229', 'FAM-02', '#DFD1C9', 84.7542, 3.5491, 5.5006, 'Base'),
  ('NEO-0230', 'NEO-0230', 'FAM-02', '#B5AA93', 69.9468, 0.1762, 13.0827, 'Base'),
  ('NEO-0301', 'NEO-0301', 'FAM-03', '#885146', 40.5397, 21.5861, 16.1850, 'Base'),
  ('NEO-0302', 'NEO-0302', 'FAM-03', '#A18370', 57.0494, 8.4883, 14.5141, 'Base'),
  ('NEO-0303', 'NEO-0303', 'FAM-03', '#BD7B5D', 57.8757, 21.9686, 26.9978, 'Base'),
  ('NEO-0304', 'NEO-0304', 'FAM-03', '#77503E', 38.0188, 14.0007, 17.3094, 'Base'),
  ('NEO-0305', 'NEO-0305', 'FAM-03', '#A57360', 53.1837, 17.1762, 18.4335, 'Base'),
  ('NEO-0306', 'NEO-0306', 'FAM-03', '#876149', 44.3990, 12.4157, 19.8987, 'Base'),
  ('NEO-0307', 'NEO-0307', 'FAM-03', '#B07466', 54.8197, 21.5523, 17.3525, 'Base'),
  ('NEO-0308', 'NEO-0308', 'FAM-03', '#B8917A', 63.1905, 11.2947, 17.6070, 'Base'),
  ('NEO-0309', 'NEO-0309', 'FAM-03', '#BF8372', 60.4559, 20.7008, 18.4572, 'Base'),
  ('NEO-0310', 'NEO-0310', 'FAM-03', '#AC785D', 55.2401, 16.9671, 22.9896, 'Base'),
  ('NEO-0311', 'NEO-0311', 'FAM-03', '#855846', 41.9382, 16.0535, 17.8903, 'Base'),
  ('NEO-0312', 'NEO-0312', 'FAM-03', '#764C41', 36.7417, 16.8047, 13.6011, 'Base'),
  ('NEO-0313', 'NEO-0313', 'FAM-03', '#6C4F41', 36.1946, 10.4681, 12.9757, 'Base'),
  ('NEO-0314', 'NEO-0314', 'FAM-03', '#9B6A62', 49.7833, 18.3716, 12.4729, 'Base'),
  ('NEO-0315', 'NEO-0315', 'FAM-03', '#8C5F52', 44.6772, 17.0947, 14.8015, 'Base'),
  ('NEO-0316', 'NEO-0316', 'FAM-03', '#975C3F', 45.1220, 21.2145, 26.6054, 'Base'),
  ('NEO-0317', 'NEO-0317', 'FAM-03', '#814B36', 37.8247, 20.8046, 22.5410, 'Base'),
  ('NEO-0318', 'NEO-0318', 'FAM-03', '#AE8962', 59.8036, 8.5672, 26.3607, 'Base'),
  ('NEO-0319', 'NEO-0319', 'FAM-03', '#B1805C', 57.5462, 14.6530, 26.8202, 'Base'),
  ('NEO-0320', 'NEO-0320', 'FAM-03', '#9C754E', 52.2569, 10.5414, 27.5832, 'Base'),
  ('NEO-0321', 'NEO-0321', 'FAM-03', '#B48673', 59.9578, 14.8931, 17.2831, 'Base'),
  ('NEO-0322', 'NEO-0322', 'FAM-03', '#C88F7C', 64.4223, 18.9342, 18.8440, 'Base'),
  ('NEO-0323', 'NEO-0323', 'FAM-03', '#A07C5D', 54.7475, 9.5290, 22.0884, 'Base'),
  ('NEO-0324', 'NEO-0324', 'FAM-03', '#7B4B2B', 36.6700, 17.3372, 27.1537, 'Base'),
  ('NEO-0325', 'NEO-0325', 'FAM-03', '#70543E', 38.1341, 8.1130, 17.3121, 'Base'),
  ('NEO-0326', 'NEO-0326', 'FAM-03', '#9D644D', 47.9026, 20.4833, 22.3396, 'Base'),
  ('NEO-0327', 'NEO-0327', 'FAM-03', '#815E3A', 42.6707, 9.9109, 26.0349, 'Base'),
  ('NEO-0328', 'NEO-0328', 'FAM-03', '#C88C6A', 63.5083, 18.6444, 27.6058, 'Base'),
  ('NEO-0329', 'NEO-0329', 'FAM-03', '#9D6B4B', 49.7094, 16.6366, 25.6697, 'Base'),
  ('NEO-0330', 'NEO-0330', 'FAM-03', '#8D6859', 47.2705, 12.5628, 14.1795, 'Base'),
  ('NEO-0401', 'NEO-0401', 'FAM-04', '#5B6654', 41.8397, -7.8026, 8.9346, 'Base'),
  ('NEO-0402', 'NEO-0402', 'FAM-04', '#8E9699', 61.4803, -2.0951, -2.4826, 'Base'),
  ('NEO-0403', 'NEO-0403', 'FAM-04', '#536A6D', 43.0506, -7.4634, -4.6424, 'Base'),
  ('NEO-0404', 'NEO-0404', 'FAM-04', '#8D7E72', 53.7202, 3.6996, 8.4557, 'Base'),
  ('NEO-0405', 'NEO-0405', 'FAM-04', '#7D808B', 53.8106, 1.0615, -5.9923, 'Base'),
  ('NEO-0406', 'NEO-0406', 'FAM-04', '#76776F', 49.6169, -1.9836, 4.2406, 'Base'),
  ('NEO-0407', 'NEO-0407', 'FAM-04', '#938780', 57.1661, 3.0384, 5.5317, 'Base'),
  ('NEO-0408', 'NEO-0408', 'FAM-04', '#625F69', 40.8539, 3.6434, -5.2877, 'Base'),
  ('NEO-0409', 'NEO-0409', 'FAM-04', '#96A19F', 65.4399, -4.7393, 0.0230, 'Base'),
  ('NEO-0410', 'NEO-0410', 'FAM-04', '#616C6C', 44.5662, -3.9273, -1.8928, 'Base'),
  ('NEO-0411', 'NEO-0411', 'FAM-04', '#867D7E', 53.1988, 3.8458, 0.7681, 'Base'),
  ('NEO-0412', 'NEO-0412', 'FAM-04', '#9E9F94', 65.1658, -2.5177, 5.8889, 'Base'),
  ('NEO-0413', 'NEO-0413', 'FAM-04', '#7D8C90', 57.1983, -4.5335, -4.1631, 'Base'),
  ('NEO-0414', 'NEO-0414', 'FAM-04', '#9B9585', 61.7343, -0.4705, 9.4079, 'Base'),
  ('NEO-0415', 'NEO-0415', 'FAM-04', '#ACA8A4', 69.1738, 0.4678, 2.5602, 'Base'),
  ('NEO-0416', 'NEO-0416', 'FAM-04', '#778473', 53.5098, -7.9594, 7.1777, 'Base'),
  ('NEO-0417', 'NEO-0417', 'FAM-04', '#8F8E8E', 59.0324, 0.8333, -0.1905, 'Base'),
  ('NEO-0418', 'NEO-0418', 'FAM-04', '#8C958D', 60.8461, -5.2046, 3.3557, 'Base'),
  ('NEO-0419', 'NEO-0419', 'FAM-04', '#90A6A6', 66.4835, -7.3012, -2.8652, 'Base'),
  ('NEO-0420', 'NEO-0420', 'FAM-04', '#61665E', 42.5571, -3.7332, 3.8085, 'Base'),
  ('NEO-0421', 'NEO-0421', 'FAM-04', '#7E7D6B', 52.0549, -2.9544, 9.8243, 'Base'),
  ('NEO-0422', 'NEO-0422', 'FAM-04', '#6C6461', 42.8693, 2.7697, 2.4779, 'Base'),
  ('NEO-0423', 'NEO-0423', 'FAM-04', '#9A9590', 62.0193, 1.0862, 3.2526, 'Base'),
  ('NEO-0424', 'NEO-0424', 'FAM-04', '#716B5C', 45.4307, -0.6686, 9.1267, 'Base'),
  ('NEO-0425', 'NEO-0425', 'FAM-04', '#677D7D', 50.7501, -7.9814, -2.3977, 'Base'),
  ('NEO-0426', 'NEO-0426', 'FAM-04', '#5F7371', 46.8546, -7.7910, -1.3222, 'Base'),
  ('NEO-0427', 'NEO-0427', 'FAM-04', '#82948F', 59.8197, -7.7901, 0.6491, 'Base'),
  ('NEO-0428', 'NEO-0428', 'FAM-04', '#6D6F61', 46.1578, -3.4402, 7.1525, 'Base'),
  ('NEO-0429', 'NEO-0429', 'FAM-04', '#8A8D81', 57.9927, -3.1158, 5.6926, 'Base'),
  ('NEO-0430', 'NEO-0430', 'FAM-04', '#6E726F', 47.5270, -2.0871, 0.7677, 'Base'),
  ('NEO-0501', 'NEO-0501', 'FAM-05', '#4A4F51', 33.2276, -1.3730, -2.1323, 'Base'),
  ('NEO-0502', 'NEO-0502', 'FAM-05', '#433A39', 25.2432, 3.8886, 2.0867, 'Base'),
  ('NEO-0503', 'NEO-0503', 'FAM-05', '#1C191D', 9.2168, 2.2358, -2.0753, 'Base'),
  ('NEO-0504', 'NEO-0504', 'FAM-05', '#3E3B38', 25.0087, 1.1446, 2.0699, 'Base'),
  ('NEO-0505', 'NEO-0505', 'FAM-05', '#302F2D', 19.4390, 0.3615, 1.2377, 'Base'),
  ('NEO-0506', 'NEO-0506', 'FAM-05', '#29201D', 13.0916, 3.8439, 3.5813, 'Base'),
  ('NEO-0507', 'NEO-0507', 'FAM-05', '#474248', 28.7155, 3.6138, -3.0234, 'Base'),
  ('NEO-0508', 'NEO-0508', 'FAM-05', '#4F4745', 30.8242, 2.9077, 2.4866, 'Base'),
  ('NEO-0509', 'NEO-0509', 'FAM-05', '#1C2024', 11.9640, -0.5467, -3.6341, 'Base'),
  ('NEO-0510', 'NEO-0510', 'FAM-05', '#48484E', 30.8356, 0.8714, -3.2154, 'Base'),
  ('NEO-0511', 'NEO-0511', 'FAM-05', '#4D4B4B', 32.0958, 0.5547, 0.5749, 'Base'),
  ('NEO-0512', 'NEO-0512', 'FAM-05', '#262B30', 17.2266, -1.2318, -3.6699, 'Base'),
  ('NEO-0513', 'NEO-0513', 'FAM-05', '#2E2A30', 17.8631, 3.3335, -3.2734, 'Base'),
  ('NEO-0514', 'NEO-0514', 'FAM-05', '#39383E', 23.9500, 1.5928, -3.2542, 'Base'),
  ('NEO-0515', 'NEO-0515', 'FAM-05', '#0C1418', 5.7714, -1.9680, -3.5940, 'Base'),
  ('NEO-0516', 'NEO-0516', 'FAM-05', '#484A45', 31.1419, -1.6429, 2.4089, 'Base'),
  ('NEO-0517', 'NEO-0517', 'FAM-05', '#3E4245', 27.8322, -0.8716, -2.3449, 'Base'),
  ('NEO-0518', 'NEO-0518', 'FAM-05', '#242622', 14.7918, -1.7904, 2.1550, 'Base'),
  ('NEO-0519', 'NEO-0519', 'FAM-05', '#323738', 22.7661, -1.9338, -1.2949, 'Base'),
  ('NEO-0520', 'NEO-0520', 'FAM-05', '#201F1E', 11.8540, 0.2090, 0.9938, 'Base'),
  ('NEO-0521', 'NEO-0521', 'FAM-05', '#3B3C35', 25.0359, -1.8391, 3.9828, 'Base'),
  ('NEO-0522', 'NEO-0522', 'FAM-05', '#18110F', 5.5666, 2.8401, 2.0722, 'Base'),
  ('NEO-0523', 'NEO-0523', 'FAM-05', '#12130D', 5.6899, -1.5448, 2.9558, 'Base'),
  ('NEO-0524', 'NEO-0524', 'FAM-05', '#544C4F', 33.1263, 3.9364, -0.8173, 'Base'),
  ('NEO-0525', 'NEO-0525', 'FAM-05', '#362F2F', 20.0415, 3.1095, 1.1726, 'Base'),
  ('NEO-0526', 'NEO-0526', 'FAM-05', '#49443F', 29.2123, 0.7509, 3.8165, 'Base'),
  ('NEO-0527', 'NEO-0527', 'FAM-05', '#141415', 6.4998, -0.1244, -0.3073, 'Base'),
  ('NEO-0528', 'NEO-0528', 'FAM-05', '#54524C', 34.9618, -0.3863, 3.9307, 'Base'),
  ('NEO-0529', 'NEO-0529', 'FAM-05', '#2A2526', 15.1152, 2.3592, 0.2986, 'Base'),
  ('NEO-0530', 'NEO-0530', 'FAM-05', '#1D1914', 9.0265, 1.3312, 3.9810, 'Base');
