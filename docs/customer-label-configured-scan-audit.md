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

## Direct legacy-form review

Reviewed the actual source files (not only commit messages):

- `YMVNDOCQRCODE.cs` calls `CustomerDeliveryProfileResolver.DemandLegacyLabelScannerDisabled(...)` in its customer constructor.
- `GIAOHANGYMN.cs` calls the same guard in its customer constructor.
- `YAMAHAQRCDE_SP.cs` calls the same guard in its customer constructor.
- `HVN_PGH.DocQrUi.cs` reads configured display text and wires UI; it does not parse the customer QR payload.
- `SubForm/FormGhepLotThuCong.cs` is a manual stock LOT merge/print utility. It accepts the legacy 4-field stock LOT QR, looks up the stored LOT in `STOCKTP`, checks stock, groups LOTs for the same YMVN Gear, and prints through the existing merge procedure. It is not a customer delivery-label scanner, so keeping it is consistent with routing customer scans to MES Session.

Important boundary: the manual merge utility still derives Gear from stored production LOT character 13 (`text[12]`). This is independent of `Delivery.Labels.GearPosition`, which configures parsing of a customer's external label. Keep this legacy LOT offset only while the internal production LOT contract continues to define Gear at character 13. If internal LOT layout itself becomes configurable, this utility and all stock LOT consumers must be migrated together.

## SQL deployment

Apply migrations in order:

1. Existing MES migrations through 161.
2. `162_MES_DeliverySessionConfiguredLabelPairing.sql`

Migration 162 is required before the new session repository sends its optional parsed-label parameters. The order adapter now retains PO/order reference columns in `SourcePayload` so SQL can validate `PO_PART`.

## Verification status

- Added parser tests plus behavior tests that parse a configured `GearSource=FIELD` label into the scan validator (and reject a quantity overrun), and verify completion uses persisted Gear rather than `LOT[12]`.
- `CustomerLabelSpec.Validate()` now rejects field keys not consumed by the scan engine instead of implying arbitrary custom keys are supported.
- The profile label tester now previews the route and reports parse-stage Gear/Qty checks. It explicitly reports that order Gear membership and delivery quantity validation are not run there because the profile editor has no active order/scan context.
- Source review of `ScanFCC`, `ScanFCC_SP`, `ScanFCC_TongTem`, `ScanFCC_YMVN`, `ScanHVN`, and `ScanYMVN_SixParts` found no consumer of the configured `Date` value (`parts[2]`). It is passed through the legacy-shaped array but currently ignored by these routes; no date-format dependency was found in this scan engine. This is source review, not an end-to-end customer-label test.
- QC now has parser-to-validator behavior tests and completion aggregation tests, but `ProcessConfiguredScan` is not yet covered by a full integration test with a repository/session fake. The source-contract test remains supplemental only.
- `EffectiveFrom`/`EffectiveTo` (inclusive dates) now select the label Format valid on a given day; `Samples[].AsOf` keeps regression samples of retired formats valid. Covered by parser tests only; the scan path uses today's date and the label tester has no date picker yet.
- Parser-level round-trip (printed production token -> `QRCodeParser.ParseQRCode`, V1/V2/V3 layouts) is covered by `LotContextTests.Printed_production_label_round_trips_through_parser_for_V1_V2_and_V3`. The label print-template -> `CustomerLabelSpec` scan round-trip (customer-label direction) remains outstanding. Remaining fixed-offset consumers are tracked in `docs/LOT_FIXED_OFFSET_CONSUMER_INVENTORY.md`.
- Canonical stock legacy-reference guard run #499 passed on code commit `9c851a3ec807a487ff113774ff16ee44cfe33893`: https://github.com/Nang0559/WINDOWS_PCTP-NO_Check-/actions/runs/46912664497. Subsequent commits after that code commit only update the audit/PR documentation; no run is associated with those documentation-only commits. This guard is not a C# build or full QC run.
- Full Windows build, full QC tests, live scan/repository integration, and migration 162 execution against SQL Server remain unverified.
## Second review — follow-up implementation

- `ParsedLabel.Pairing` is now the resolved value at construction time. Legacy `AUTO` is resolved once from `OrderNo`; `EffectivePairing` remains a compatibility alias. Engine, MES session and tester therefore read the same stored pairing result.
- Removed `ParsedLabel.ToLegacyParts()` after replacing its tests with assertions against canonical fields. The configured production engine no longer has a legacy-shaped projection to call.
- MES session label validation now queries only the selected active `FVN_DeliverySessionLine` (`LoadLine`) instead of loading the entire session read model on every scan.
- PartNo comparison removes whitespace from both the parsed label and the selected-line values, case-insensitively. Migration 162 applies matching whitespace normalization to the selected-line PartNo check.
- C# now checks PO_PART scan quantity against the label Q upper bound and the selected line's remaining quantity. LOT pairing still requires scan quantity equal to the label Q. SQL remains the transactional final authority for line remaining quantity.
- The profile label tester now has an explicit `AsOf` date picker and passes that date to `CustomerLabelSpec.TryParse`, so operators can test current and retired/future label formats without changing the system clock.
- Added `PCTP.QC.SqlIntegration/DeliverySessionConfiguredLabelScenario.cs` and CLI entry `--delivery-session-label-contract`. It requires an explicitly selected disposable OPEN/PREPARING session and active line, verifies migration 162 parameters, then invokes the real SQL procedure for valid LOT-key and PO_PART allocations, verifies returned allocation LOTs match the selected 13/20-character key, and checks PartNo mismatch (58347), PO mismatch (58350), and non-existent exact LOT key (58325). Each call is wrapped in a transaction and rolled back. This is a live SQL test harness, not a claim that it has already been run.

## Verification boundary

The SQL harness cannot be run from this environment because no SQL Server connection or isolated test session was supplied. It must be run against a disposable database with migration 162 applied and an OPEN/PREPARING test session containing a SourcePayload PO reference and remaining line quantity. Do not use a production session.

The full `ProcessConfiguredScan` / `ScanDeliverySession` repository-fake integration tests, customer label print-template workflow, Windows build, complete QC run, and SQL migration execution are still outstanding. PR remains Draft until those pass.
- Second pass found that configured PO_PART routing called a missing `ScanTemYamaha` method. Added the shared parsed-field method and refactored legacy Yamaha raw-card parsing to delegate to it; the configured path now has a concrete target method instead of an unresolved call.
- Added a source-contract regression assertion for the configured call and shared method declaration. This guards the prior missing-method failure, but it is not a repository-fake integration test.
