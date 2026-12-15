/-!
Bill status when logging a time entry.

Rails create order in `TimesheetEntry`, when a project is present:
1. `ensure_bill_status_is_set` (`before_validation`)
2. `ensure_bill_status_is_not_billed` (`before_validation`, `on: :create`)
3. `validate_billable_project` (`validate`)

`billError` and `billOf` match that outcome. A blank status is filled from
`project.billable` and is never `billed`. An explicit `billed` status is left
unchanged by step 1 and rejected by step 2.

Save Entry follows `EntryForm` `getPayload`:
`projectBillable ? "unbilled" : "non_billable"`.
-/

namespace Miru.TimeEntry

inductive BillStatus
  | nonBillable | unbilled | billed
  deriving DecidableEq, Repr

inductive LogError
  | createdBilled | unbilledOnNonBillable
  deriving DecidableEq, Repr

/-- `ensure_bill_status_is_not_billed` and `validate_billable_project`. -/
def billError (projectBillable : Bool) (requested : Option BillStatus) : Option LogError :=
  match requested with
  | some .billed => some .createdBilled
  | some .unbilled => if projectBillable then none else some .unbilledOnNonBillable
  | some .nonBillable => none
  | none => none

/-- `ensure_bill_status_is_set` on a request that already passed `billError`. -/
def billOf (projectBillable : Bool) (requested : Option BillStatus) : BillStatus :=
  match requested with
  | some status => status
  | none => if projectBillable then .unbilled else .nonBillable

theorem accepted_status_is_not_billed (b : Bool) (requested : Option BillStatus) :
    billError b requested = none → billOf b requested ≠ .billed := by
  intro h
  cases requested with
  | none =>
      cases b <;> simp [billError, billOf] at h ⊢
  | some status =>
      cases status <;> cases b <;> simp [billError, billOf] at h ⊢

theorem blank_status_follows_project (b : Bool) :
    billOf b none = if b then .unbilled else .nonBillable := by
  cases b <;> rfl

def saveEntryStatus (projectBillable : Bool) : BillStatus :=
  if projectBillable then .unbilled else .nonBillable

def serverAccepts (projectBillable : Bool) (requested : BillStatus) : Option BillStatus :=
  match requested with
  | .billed => none
  | .unbilled => if projectBillable then some .unbilled else none
  | .nonBillable => some .nonBillable

theorem server_accepts_matches_bill (b : Bool) (status : BillStatus) :
    serverAccepts b status =
      match billError b (some status) with
      | some _ => none
      | none => some (billOf b (some status)) := by
  cases status <;> cases b <;> rfl

theorem save_entry_round_trip (b : Bool) :
    serverAccepts b (saveEntryStatus b) = some (if b then .unbilled else .nonBillable) := by
  cases b <;> simp [saveEntryStatus, serverAccepts]

end Miru.TimeEntry