# Delivery Adapter naming — physical table names are adapter-owned

Customer Delivery Profile = business rules. Physical object names = Delivery Adapter.

## Rule
- A profile may **leave blank** `Delivery.TmpTable`, `IfsTable`, `DocQRTable`, `ViewTablePrefix`.
- The adapter then derives `<PREFIX>_<CUSTOMER>`:

| Key | Derived name |
|---|---|
| `TmpTable` | `TMPPHIEUGIAOHANG_<CUSTOMER>` |
| `IfsTable` | `IFSPHIEUGIAOHANG_<CUSTOMER>` |
| `DocQRTable` | `DOCQRCODE_<CUSTOMER>` |
| `ViewTablePrefix` | `TMPPHIEUGIAOHANGView_<CUSTOMER>` (legacy, no host table is created) |

- `<CUSTOMER>` is upper-case `[A-Z0-9_]`. If a character had to be replaced (e.g. `HVN-PGH`),
  an 8-hex FNV-1a hash of the original is appended (`HVN_PGH_1A2B3C4D`) so `A-B` and `A_B` never collide.
- **A name written in the profile always wins** (100001/100002/100003 keep their legacy names; migration 150 JSON is unchanged by this rule).
- SP / Giao DB / `OrderTable` / `OrderTableGiaoDacBiet` / `GearHistoryColumn` are **never derived**:
  their presence switches behavior (`CoConfigSP`, `CoConfigGiaoDB`, `LoadTuBangRieng`, gear history).

## Where it runs
- `CustomerDeliveryProfileResolver.NormalizeConfigJson` — called by `BuildIdentity` and `ResolveCore`
  before validation. The normalized JSON is also what is passed to
  `MES.usp_FVN_DeliveryProfile_ProvisionConfiguredObjects`, so **no SQL change** is required.
- `FormDeliveryCustomerProfile` — "KIỂM TRA / DỰNG OBJECT" normalizes first, shows the filled JSON in the editor,
  saves exactly that JSON, then provisions it.
- Stored profile JSON is not rewritten at read time; derivation is deterministic.

## Not covered (still open)
- Fence 147 only activates when the session already has a scan/ALLOCATED reservation.
- `DeliveryKind='DB'` is fenced as MP.
- Host-scoped objects in legacy repositories (`GetTmpViewTable`, `EnsureTablesExist`) are not removed here.
