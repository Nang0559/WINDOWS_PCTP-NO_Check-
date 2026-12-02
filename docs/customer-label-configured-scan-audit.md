# Customer label configured scan audit

Branch: `fix/customer-label-scan-routing`

## Supported configured path

- `DocQrPresenter` parses configured labels once, validates parsed FCC PartNo/Gear/Qty against the order and already-scanned quantity, then passes the same `ParsedLabel` through `IDocQRService` to `DocQRScanEngine`. Legacy raw-label validation remains active when no formats are configured.
- Completion aggregates the persisted `Gear` value on scanned QR rows; it only falls back to legacy `LOT[12]` for rows without a Gear value. This supports configured `GearSource=FIELD` and configured LOT character positions without assuming character 13.
- `DocQRScanEngine.ProcessConfiguredScan` consumes parsed fields and explicit customer `Pairing`; configured labels are not round-tripped through `ToLegacyParts()` or raw QR split.
- `DeliverySessionExecutionForm` continues to submit through the session service. `PhieuService` parses configured CUSTOMER labels, verifies selected-line PartNo and LOT scan quantity, and sends normalized PartNo/LOT/PO/Pairing to the repository.
- Migration 162 updates `MES.usp_FVN_Delivery_ScanAndAllocate` to validate selected-line PartNo, validate PO_PART against the order reference retained in `SourcePayload`, and constrain LOT pairing to the normalized LOT key.

## Legacy screen disposition

- `YMVNDOCQRCODE` and `GIAOHANGYMN` still contain legacy fixed-format QR/LOT parsing. They now fail closed when the active customer profile has configured `Delivery.Labels`, directing the user to the MES Delivery Session flow.
- `YAMAHAQRCDE_SP` is guarded when opened from `GIAOHANGYMN` with the customer context.
- `FormGhepLotThuCong` remains a legacy FCC stock-LOT selection/printing utility. It is not a customer-label delivery scanner; it intentionally accepts the legacy FCC 4-field QR and must not be used as the customer label scan entry point.
- `HVN_PGH.DocQrUi.cs` is UI/event wiring; it does not parse customer QR payloads itself.

The legacy forms are not deleted because they still contain legacy delivery/printing functions and their full removal requires confirming all menu and historical workflow dependencies. The configured-profile guard prevents those fixed parsers from silently handling new customer labels.

## SQL deployment

Apply migrations in order:

1. Existing MES migrations through 161.
2. `162_MES_DeliverySessionConfiguredLabelPairing.sql`

Migration 162 is required before the new session repository sends its optional parsed-label parameters. The order adapter now retains PO/order reference columns in `SourcePayload` so SQL can validate `PO_PART`.

## Verification status

- Added parser tests plus behavior tests that parse a configured `GearSource=FIELD` label into the scan validator (and reject a quantity overrun), and verify completion uses persisted Gear rather than `LOT[12]`.
- `CustomerLabelSpec.Validate()` now rejects field keys not consumed by the scan engine instead of implying arbitrary custom keys are supported.
- GitHub workflow currently reports the canonical stock legacy-reference guard successful; this is not a C# build or full QC test run.
- Build, full unit tests, and SQL execution against a test database still need to be run in the Windows development environment.
