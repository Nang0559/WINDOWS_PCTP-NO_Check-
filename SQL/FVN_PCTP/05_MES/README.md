# MES domain

The migration scripts here are the existing versioned MES schema foundation moved from the old `SQL/MES` location. They are committed candidates, not SQL Server runtime-tested or approved for production. Review target database/schema assumptions, PCTP vs MES ownership, stock-ledger authority and all migration dependencies before execution. `SourceReview/` and `LegacyCandidates/` are not deployment steps. The former `01_MES_Quantity_Core.sql` is retained only for comparison and must not be deployed alongside the versioned migrations.


All physical tables use the `FVN_` prefix after migration 013. IFS master and source BOM snapshots are maintained separately under the
`IFS` schema by migration 012 and are physically named `IFS.FVN_*`. The physical tables `MES.FVN_BomRevision` and
`MES.FVN_BomComponent` remain the controlled, operational BOM/approval model;
they are not overwritten by raw IFS synchronization.

## Migration 035 — per-product labels prepared at each process

Run `035_MES_PerUnitProcessLabels.sql` after migration 034. Each physical
product receives a unique MES `LabelCode`; the label references, but never
replaces, the existing 20-character production LOT. Labels are reserved for
the selected routing operation when production prepares that process. The
target quantity is the cumulative number of labels required for that LOT and
operation; increasing it creates only the additional labels.

Use `MES.usp_FVN_ProductionLabel_Prepare` before printing,
`MES.usp_FVN_ProductionLabel_Print` to authorize initial print/reprint,
`MES.usp_FVN_ProductionLabel_Apply` after scanning the label at the process,
and `MES.usp_FVN_ProductionLabel_Void` to cancel an unused label with a
mandatory reason. Applied labels cannot be voided. Reprints return the same
LabelCode and QR payload; they do not allocate another product identity.
Label reservations and print/apply/void events are audited independently of
actual production quantities and genealogy.

The WinForms print surface generates a real QR Code from the exact `QrPayload`
using the project's DevExpress barcode controls and prints one 75x50 mm label
per product. The process scan accepts either the scanned LabelCode or the full
`FVN2|LabelCode|LOT|OperationNo` QR payload.


## Canonical delivery QR / stock confirmation path (migrations 113-115)

Apply in order after the existing delivery foundation:
1. `113_MES_DeliveryCommandQrClaimPartNo.sql` — claim QR by canonical factory `PartNo`.
2. `114_MES_DeliveryOrderShortageAndMergeLot.sql` — IFS order preview/staging, shortage read, and atomic TakeLot + LOT merge.
3. `115_MES_DeliveryCommandDeliveryRowsAndQrArchive.sql` — multi-STT command links and archive of delivered QR rows.

The canonical C# path is composed in `GiaoHangKhachModuleFactory` and exposed through `PhieuService.ConfirmMesDeliveryStock(customerNo, deliveryKind, qrStream, performedBy)`. It validates staging and physical SlotLot allocations, posts through the MES inventory movement service, archives delivery rows and QR evidence, and commits them with the command ledger atomically.

4. `116_MES_CanonicalDeliveryQrScannerBridge.sql` — canonical QR insert/pair/delete/quantity procedures and upgrade of the installed TakeLot customer-part filter.

**Cutover:** the standard IFS MP/SP QR session stages the exact filtered order rows with their existing scanner STT, mirrors QR scan writes to canonical FVN QR storage while retaining the legacy grid row in the same transaction, and routes the old `CapNhapKho` button to the MES command/stock movement handler. Gear/YMVN, uploaded/table-order and Giao DB sessions remain on their separate legacy workflows. Migrations 113-116 do not directly update STOCKTP or SlotLot; stock posting remains through `IStockMovementService`.
