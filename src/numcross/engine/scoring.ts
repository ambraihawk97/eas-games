import type { Difficulty, ScoreBreakdown } from './types'

const BASE_BY_DIFFICULTY: Record<Difficulty, number> = {
  Easy: 50,
  Medium: 120,
  Hard: 220,
  Expert: 360,
}

export function computeScoreBreakdown(
  difficulty: Difficulty,
  timerSec: number,
  mistakeCount: number,
  hintsUsed: number,
  levelStreak: number,
): ScoreBreakdown {
  const base = BASE_BY_DIFFICULTY[difficulty] ?? 50

  // Time bonus: full 100 pts within first 30s, halves every 60s after
  const elapsedAfterFree = Math.max(0, timerSec - 30)
  const timeBonus = Math.round(100 * Math.pow(0.5, elapsedAfterFree / 60))

  // Streak: +25% per consecutive solve, capped at +150%
  const streakPct = Math.min(6, levelStreak) * 25
  const streakBonus = streakPct > 0 ? Math.round((base + timeBonus) * streakPct / 100) : 0

  const mistakePen = mistakeCount * 10
  const hintPen = hintsUsed * 20

  const total = Math.max(0, base + timeBonus + streakBonus - mistakePen - hintPen)
  return { base, timeBonus, streakBonus, streakPct, mistakePen, hintPen, total }
}


export function formatTime(sec: number): string {
  const m = String(Math.floor(sec / 60)).padStart(2, '0')
  const s = String(sec % 60).padStart(2, '0')
  return `${m}:${s}`
}
