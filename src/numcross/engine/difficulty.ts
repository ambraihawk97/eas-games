import { createPRNG } from './prng'
import { generateLayout } from './generator'
import type { LevelData, Difficulty } from './types'
import type { Operator } from './arithmetic'

interface DiffParams {
  label: Difficulty
  eqs: number
  ops: Operator[]
  fr: number
  maxGrid: number
}

/** Representative presets per difficulty — RNG picks one for variety. */
const DIFF_PRESETS: Record<Difficulty, DiffParams[]> = {
  Easy: [
    { label: 'Easy', eqs: 2, ops: ['+'], fr: 0.55, maxGrid: 7 },
    { label: 'Easy', eqs: 3, ops: ['+', '−'], fr: 0.40, maxGrid: 7 },
  ],
  Medium: [
    { label: 'Medium', eqs: 3, ops: ['+', '−'], fr: 0.20, maxGrid: 9 },
    { label: 'Medium', eqs: 4, ops: ['+', '−', '×'], fr: 0.10, maxGrid: 9 },
  ],
  Hard: [
    { label: 'Hard', eqs: 5, ops: ['+', '−', '×'], fr: 0.0, maxGrid: 11 },
    { label: 'Hard', eqs: 5, ops: ['+', '−', '×', '÷'], fr: 0.0, maxGrid: 11 },
  ],
  Expert: [
    { label: 'Expert', eqs: 6, ops: ['+', '−', '×', '÷'], fr: 0.0, maxGrid: 11 },
    { label: 'Expert', eqs: 7, ops: ['+', '−', '×', '÷'], fr: 0.0, maxGrid: 12 },
    { label: 'Expert', eqs: 8, ops: ['+', '−', '×', '÷'], fr: 0.0, maxGrid: 13 },
  ],
}

/** Canonical level numbers used for scoring / legacy generateLevel. */
const DIFF_LEVEL_NUM: Record<Difficulty, number> = {
  Easy: 3,
  Medium: 9,
  Hard: 15,
  Expert: 21,
}

export function getDiff(lv: number): DiffParams {
  if (lv <= 3)  return { label: 'Easy',   eqs: 2, ops: ['+'],                  fr: 0.55, maxGrid: 7  }
  if (lv <= 6)  return { label: 'Easy',   eqs: 3, ops: ['+', '−'],             fr: 0.40, maxGrid: 7  }
  if (lv <= 9)  return { label: 'Medium', eqs: 3, ops: ['+', '−'],             fr: 0.20, maxGrid: 9  }
  if (lv <= 12) return { label: 'Medium', eqs: 4, ops: ['+', '−', '×'],        fr: 0.10, maxGrid: 9  }
  if (lv <= 15) return { label: 'Hard',   eqs: 5, ops: ['+', '−', '×'],        fr: 0.0,  maxGrid: 11 }
  if (lv <= 18) return { label: 'Hard',   eqs: 5, ops: ['+', '−', '×', '÷'],  fr: 0.0,  maxGrid: 11 }
  if (lv <= 21) return { label: 'Expert', eqs: 6, ops: ['+', '−', '×', '÷'],  fr: 0.0,  maxGrid: 11 }
  const extra   = Math.floor((lv - 22) / 3)
  const eqs     = Math.min(10, 6 + extra)
  const maxGrid = Math.min(13, 11 + Math.floor(extra / 2))
  return { label: 'Expert', eqs, ops: ['+', '−', '×', '÷'], fr: 0.0, maxGrid }
}

export function getDiffByLabel(difficulty: Difficulty): DiffParams {
  const presets = DIFF_PRESETS[difficulty]
  return presets[presets.length - 1]
}

export function shapeName(lv: Pick<LevelData, 'cols' | 'rows' | 'eqCount'>): string {
  const { cols, rows, eqCount } = lv
  const ar = cols / rows
  if (eqCount <= 2) return ar > 1.5 ? 'L-Shape' : ar < 0.7 ? 'Tower' : 'Corner'
  if (eqCount === 3) return ar > 1.3 ? 'T-Shape' : ar < 0.8 ? 'T-Stack' : 'Plus'
  if (eqCount === 4) return ar > 1.5 ? 'H-Grid'  : ar < 0.7 ? 'V-Grid'  : 'Cross'
  if (eqCount === 5) return ar > 1.4 ? 'Wide Star' : 'Star'
  if (eqCount === 6) return 'Double Cross'
  if (eqCount === 7) return 'Cluster'
  if (eqCount >= 8)  return 'Web'
  return 'Grid'
}

function buildLevel(p: DiffParams, seed: number, levelNum: number): LevelData | null {
  const rng = createPRNG((seed * 0x9e3779b9 ^ levelNum * 2654435761) >>> 0)
  const layout = generateLayout(p.eqs, p.ops, p.fr, p.maxGrid, rng)
  if (layout) {
    return { ...layout, difficulty: p.label, levelNum, seed, name: shapeName(layout) }
  }
  // Guaranteed easy fallback
  const rng2 = createPRNG(seed + levelNum * 31337)
  const fb = generateLayout(2, ['+'], 0.4, 7, rng2)
  return fb ? { ...fb, difficulty: 'Easy', levelNum, seed, name: 'L-Shape' } : null
}

export function generateLevel(lv: number, seed: number): LevelData | null {
  return buildLevel(getDiff(lv), seed, lv)
}

/** Generate a random board for a chosen difficulty (Solve9-style). */
export function generateByDifficulty(difficulty: Difficulty, seed: number): LevelData | null {
  const presets = DIFF_PRESETS[difficulty]
  const rng = createPRNG((seed * 0x9e3779b9) >>> 0)
  const p = rng.pick(presets)
  return buildLevel(p, seed, DIFF_LEVEL_NUM[difficulty])
}
