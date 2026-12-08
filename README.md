# math

A number theory notebook setup

## First-time setup

1. `mkdir -p "${HOME}/Documents/math/data"`
2. `printf "UID=%s\nGID=%d\n" "$(id -u)" "$(id -g)" > "${HOME}/Documents/math/.env"`
3. `echo "SSH_ID_FILENAME=${HOME}/.ssh/${YOUR_SSH_ID_FILENAME}" >> "${HOME}/Documents/math/.env"`
4. `docker compose build --pull`

## Running

```shell
# Start the container
docker compose up -d

# Fetch URL with token. This url is bookmark-able.
docker compose logs lab | grep token
```
## Lean 4 and Mathlib

The image includes Lean 4 (v4.36.0) with [Mathlib](https://leanprover-community.github.io/) at the matching tag. Mathlib comes precompiled, so `import Mathlib` takes seconds, not hours. You can use Lean in two ways:

- **In a notebook:** the `%%lean` cell magic works in Sage and Python notebooks. It checks each cell with the Lean REPL, keeps definitions from one cell to the next, and prints errors and open goals under the cell.
- **In a terminal:** `lean-mathlib File.lean` checks a file with Mathlib on the path, and `lean-mathlib --run Main.lean` runs its `main`.

A finished version of the example below is at `/opt/lean/examples/Pythagoras.lean`. The image build compiles it, so it's known to check.

### Example: proving the Pythagorean theorem

**1. Load the magic** once per notebook:

```
%load_ext lean_magic
```

**2. State the theorem with a `sorry`.** Put two perpendicular legs `(a, b)` and `(c, d)` in coordinates. Perpendicular means their dot product is `0`. The hypotenuse runs between their tips, `(a - c, b - d)`:

```
%%lean
theorem pythagoras_coords (a b c d : ℝ) (h : a * c + b * d = 0) :
    (a - c) ^ 2 + (b - d) ^ 2 = (a ^ 2 + b ^ 2) + (c ^ 2 + d ^ 2) := by
  sorry
```

The first `%%lean` cell starts Lean and imports Mathlib, which takes a few seconds; later cells are quick. Lean accepts the statement and shows the goal the `sorry` stands for:

```
1:8 warning: declaration uses `sorry`
goal at 3:2 (sorry):
a b c d : ℝ
h : a * c + b * d = 0
⊢ (a - c) ^ 2 + (b - d) ^ 2 = a ^ 2 + b ^ 2 + (c ^ 2 + d ^ 2)
Checked, with 1 sorry left to fill.
```

**3. Prove it.** Expanding the left side gives the right side minus `2(ac + bd)`, and `ac + bd = 0` by `h`. So the goal is the hypothesis times `-2`, which is exactly what `linear_combination` checks:

```
%%lean
theorem pythagoras_coords (a b c d : ℝ) (h : a * c + b * d = 0) :
    (a - c) ^ 2 + (b - d) ^ 2 = (a ^ 2 + b ^ 2) + (c ^ 2 + d ^ 2) := by
  linear_combination -2 * h
```

```
✓ Lean accepts this cell.
```

`nlinarith [h]` finds the same proof without being told the coefficient. Over the integers, Lean's built-in `grind` does too, with no Mathlib lemmas at all.

**4. The geometric statement.** Mathlib states Pythagoras for a right angle `∠ A B C = π / 2` in any Euclidean space, as `EuclideanGeometry.dist_sq_eq_dist_sq_add_dist_sq_iff_angle_eq_pi_div_two`. Its sides are written `dist x y * dist x y`, and one leg is measured from `C` to `B`. Two small rewrites give the textbook form:

```
%%lean
open EuclideanGeometry Real

theorem pythagoras (A B C : EuclideanSpace ℝ (Fin 2)) (h : ∠ A B C = π / 2) :
    dist A C ^ 2 = dist A B ^ 2 + dist B C ^ 2 := by
  have key := (dist_sq_eq_dist_sq_add_dist_sq_iff_angle_eq_pi_div_two A B C).mpr h
  rw [dist_comm C B] at key   -- turn dist C B into dist B C
  simpa only [sq] using key   -- x ^ 2 is x * x
```

To find a lemma like this yourself, state the goal and try `exact?`, which searches Mathlib for a lemma that closes it. `apply?`, `simp?`, `aesop`, `grind` and `nlinarith` are also worth trying. Their suggestions appear under the cell as `Try this: ...`.

**5. Check it as a file.** Open a terminal (File → New → Terminal):

```
cp /opt/lean/examples/Pythagoras.lean /data/
lean-mathlib /data/Pythagoras.lean
```

No output means every proof checked. Add `#print axioms pythagoras` at the end of the file to list the axioms the proof depends on.

### Tips

- **Natural-number subtraction truncates:** `(0 - 4 : ℕ) = 0`. The 3-4-5 triangle computes as `9` on `ℕ`, so work in `ℤ` or `ℝ`.
- **Error handling:** a cell with errors fails like any failing cell, so "Run all" stops there. Later cells still see everything from before the failed cell.
- `%%lean --fresh` checks a cell against plain `import Mathlib`, ignoring earlier cells. `%lean_restart` restarts Lean. Interrupting the kernel also restarts it on the next cell.
- A cell that begins with `import` lines (for example `import Mathlib.Data.Real.Basic`) replaces `import Mathlib` as the starting point for itself and later cells.
- **Multi-file Lean projects:** for a Lake project inside your repo, require Mathlib at the same tag (`v4.36.0`) and run `lake exe cache get` in it once. It downloads its own ~5 GB copy into the project's `.lake/` folder, so keep `.lake/` out of git. For single files, `lean-mathlib` is enough.