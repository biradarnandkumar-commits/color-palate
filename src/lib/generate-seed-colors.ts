/**
 * Generates candidate seed colors for the 150-color database.
 *
 * This implements the process described in REVISED_SPEC.md Section 3a:
 *   1. Sample candidate Lab points within each family's range.
 *   2. Reject any point outside the displayable sRGB gamut.
 *   3. Greedily keep points that are at least `minDeltaE` apart (CIEDE2000)
 *      from every color already kept in that family, so the 30 shades in
 *      a family are perceptually distinct rather than near-duplicates.
 *
 * Output still needs human review before shipping — this script produces
 * a well-distributed, gamut-valid *candidate* set, not a final named
 * product line.
 */

import { LAB, isInSrgbGamut, deltaE2000, labToRgb, rgbToHex } from "./color-engine";

interface FamilyRange {
  familyId: string;
  familyName: string;
  l: [number, number];
  a: [number, number];
  b: [number, number];
  /** Optional per-family override of MIN_DELTA_E_WITHIN_FAMILY, for families
   * (like near-whites) whose Lab range is inherently too tight to fit 30
   * shades at the global spacing. */
  minDeltaEOverride?: number;
}

const FAMILIES: FamilyRange[] = [
  {
    familyId: "FAM-01",
    familyName: "Pure Whites & Luminous Tints",
    l: [86, 99],
    a: [-3, 4],
    b: [-5, 9],
    minDeltaEOverride: 2.4,
  },
  {
    familyId: "FAM-02",
    familyName: "Warm Greiges & Architectural Taupes",
    l: [55, 85],
    a: [0, 6],
    b: [4, 14],
  },
  {
    familyId: "FAM-03",
    familyName: "Earth, Clay & Terracotta Neutrals",
    l: [35, 65],
    a: [8, 22],
    b: [12, 28],
  },
  {
    familyId: "FAM-04",
    familyName: "Muted Botanical & Atmospheric Tones",
    l: [40, 70],
    a: [-8, 4],
    b: [-6, 10],
  },
  {
    familyId: "FAM-05",
    familyName: "Obsidian & High-Contrast Accents",
    l: [5, 35],
    a: [-2, 4],
    b: [-4, 4],
  },
];

const SHADES_PER_FAMILY = 30;
// ΔE ~1 is the "just noticeable difference" threshold; ΔE 3-4 is clearly
// distinguishable to the eye without requiring an unrealistically wide Lab
// range per family. (ΔE 8+ sounds safer but doesn't actually fit 30 shades
// into a tight, architecturally-plausible neutral range — see the console
// warning this script prints if a family's range is too narrow for the
// requested spacing.)
const MIN_DELTA_E_WITHIN_FAMILY = 3.5;
const MAX_ATTEMPTS_PER_FAMILY = 20000; // safety valve against infinite loops

function randomInRange([min, max]: [number, number]): number {
  return min + Math.random() * (max - min);
}

export interface SeedColor {
  shadeCode: string;
  familyId: string;
  familyName: string;
  lab: LAB;
  hex: string;
}

export function generateSeedColors(): SeedColor[] {
  const results: SeedColor[] = [];

  for (const family of FAMILIES) {
    const familyColors: LAB[] = [];
    let attempts = 0;

    while (familyColors.length < SHADES_PER_FAMILY && attempts < MAX_ATTEMPTS_PER_FAMILY) {
      attempts++;

      const candidate: LAB = {
        l: randomInRange(family.l),
        a: randomInRange(family.a),
        b: randomInRange(family.b),
      };

      if (!isInSrgbGamut(candidate)) continue;

      const minDeltaE = family.minDeltaEOverride ?? MIN_DELTA_E_WITHIN_FAMILY;
      const tooClose = familyColors.some(
        (existing) => deltaE2000(candidate, existing) < minDeltaE
      );
      if (tooClose) continue;

      familyColors.push(candidate);
    }

    if (familyColors.length < SHADES_PER_FAMILY) {
      console.warn(
        `[generate-seed-colors] Only found ${familyColors.length}/${SHADES_PER_FAMILY} ` +
          `sufficiently distinct colors for ${family.familyName} after ${attempts} attempts. ` +
          `Consider widening its Lab range or lowering MIN_DELTA_E_WITHIN_FAMILY.`
      );
    }

    familyColors.forEach((lab, index) => {
      const hex = rgbToHex(labToRgb(lab));
      results.push({
        shadeCode: `NEO-${family.familyId.slice(-2)}${String(index + 1).padStart(2, "0")}`,
        familyId: family.familyId,
        familyName: family.familyName,
        lab,
        hex,
      });
    });
  }

  return results;
}

// Run directly with: npx tsx generate-seed-colors.ts
if (require.main === module) {
  const seeds = generateSeedColors();
  console.log(JSON.stringify(seeds, null, 2));
  console.log(`\nGenerated ${seeds.length} candidate colors. Review before use.`);
}
