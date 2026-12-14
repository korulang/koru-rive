import Lean.Data.Json

def clipped (lo hi dx : Int) (width : Nat) : Nat :=
  let left := (lo + dx).toNat
  let right := min width (hi + dx).toNat
  if right ≤ left then 0 else (2 ^ (right - left) - 1) <<< left

theorem visible (lo hi dx : Int) (width x : Nat) :
    (clipped lo hi dx width).testBit x = true ↔
      x < width ∧ lo ≤ (x : Int) - dx ∧ (x : Int) - dx < hi := by
  unfold clipped
  dsimp only
  split <;> simp <;> omega

#print axioms visible

structure Span where
  lo : Nat
  hi : Nat
  width : Nat
  dx : Int
  deriving Lean.FromJson

def main : IO Unit := do
  let some raw ← IO.getEnv "KORU_REPLAY" | throw (IO.userError "missing KORU_REPLAY")
  let json ← IO.ofExcept (Lean.Json.parse raw)
  let spans : List Span ← IO.ofExcept (Lean.fromJson? json)
  for s in spans do
    if s.width < 1 || s.width > 63 || s.lo > s.hi || s.hi > s.width || s.dx < -64 || s.dx > 64 then
      throw (IO.userError "invalid span")
    IO.println (clipped s.lo s.hi s.dx s.width)
