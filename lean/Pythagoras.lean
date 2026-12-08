import Mathlib

/-!
# The Pythagorean theorem, three ways

1. In coordinates: if the legs `(a, b)` and `(c, d)` are perpendicular (dot product 0),
   the hypotenuse `(a - c, b - d)` squares to the sum of the squared legs.
2. The same identity over the integers, found by Lean's built-in `grind` tactic.
3. Euclidean geometry: a right angle `∠ A B C = π / 2` in the plane, via Mathlib's theorem.

The image's build compiles this file, so a Mathlib upgrade that breaks it fails loudly.
-/

open EuclideanGeometry Real

/-- Perpendicular legs `(a, b)` and `(c, d)`: `|hypotenuse|² = |leg₁|² + |leg₂|²`. -/
theorem pythagoras_coords (a b c d : ℝ) (h : a * c + b * d = 0) :
    (a - c) ^ 2 + (b - d) ^ 2 = (a ^ 2 + b ^ 2) + (c ^ 2 + d ^ 2) := by
  linear_combination -2 * h

/-- The same proof found by `nlinarith`, without being told the coefficient `-2`. -/
theorem pythagoras_coords' (a b c d : ℝ) (h : a * c + b * d = 0) :
    (a - c) ^ 2 + (b - d) ^ 2 = (a ^ 2 + b ^ 2) + (c ^ 2 + d ^ 2) := by
  nlinarith [h]

/-- The same identity over `ℤ`, proved by `grind` (no Mathlib lemmas needed). -/
theorem pythagoras_int (a b c d : ℤ) (h : a * c + b * d = 0) :
    (a - c) ^ 2 + (b - d) ^ 2 = (a ^ 2 + b ^ 2) + (c ^ 2 + d ^ 2) := by
  grind

/-- Pythagoras in the Euclidean plane: a right angle at `B` gives `AC² = AB² + BC²`. -/
theorem pythagoras (A B C : EuclideanSpace ℝ (Fin 2)) (h : ∠ A B C = π / 2) :
    dist A C ^ 2 = dist A B ^ 2 + dist B C ^ 2 := by
  have key := (dist_sq_eq_dist_sq_add_dist_sq_iff_angle_eq_pi_div_two A B C).mpr h
  rw [dist_comm C B] at key
  simpa only [sq] using key

-- The 3-4-5 triangle: legs (3, 0) and (0, 4). Work in ℤ: on ℕ, `0 - 4 = 0`.
example : ((3 : ℤ) - 0) ^ 2 + (0 - 4) ^ 2 = 5 ^ 2 := by norm_num
