# Tổng hợp chuẩn hóa tem FVN v3 — Migrations `384` → `386` & đồng bộ C#

Căn cứ chuẩn: [UNIFIED_LABEL_STANDARD.md](architecture/UNIFIED_LABEL_STANDARD.md), [TEM_STANDARD.md](TEM_STANDARD.md), [HANDLING_UNIT_LIFECYCLE.md](architecture/HANDLING_UNIT_LIFECYCLE.md).
Nguồn định nghĩa SQL live: `SQL/FVN_PCTP/05_MES/Diagnostics/Result/EXPORT_LIVE_DEFINITIONS_READONLY*.csv`.

---

## 1. Các file SQL đã tạo

| File | Vai trò | Rollback / An toàn |
|---|---|---|
| `SQL/FVN_PCTP/05_MES/Migrations/384_MES_FvnLabelConfigAlignmentAndFixes.sql` | Vá lỗi review `296`/`382`/`383`; thêm chuẩn cấu hình tem (`FVN_PackagingSpec`, `FVN_HandlingUnitRelation`, `HUContent.Uom`, `HU.PackageSpecCode/Version`, `usp_FVN_Label_ResolveV1`, `usp_FVN_Label_History`); vá các module live từ export (3 trigger lifecycle, `Delivery_CancelSession`, `LabelPrint_Request`, `Delivery_ScanAndAllocate`, `Delivery_ScanMultiLotHandlingUnit`). | Sao lưu 19 đối tượng vào `MES.FVN_Backup384`. Rollback: `Rollback/384_ROLLBACK.sql` (fail-closed). |
| `SQL/FVN_PCTP/05_MES/Migrations/385_MES_BackfillPackagingSpecFromComponentPackSpec.sql` | Chuyển đổi idempotent `MES.FVN_ComponentPackSpec` → `MES.FVN_PackagingSpec` (giữ nguyên bảng cũ). Hỗ trợ `@DryRun = 1`, `SpecCode` deterministic ≤ 40 ký tự (hash SHA-256 nếu vượt), lấy `Uom` từ `IFS.FVN_InventoryPart.UnitMeas` (fallback `'PCS'` có báo cáo), tính `CartonsPerPallet` khi chia hết. | Additive, không sửa/xóa bảng nguồn. |
| `SQL/FVN_PCTP/05_MES/Migrations/386_MES_ProductionOutputPackageV3AndLabelCleanup.sql` | Bổ sung `LabelId` (filtered unique, FK `MES.FVN_LabelIdentity`) và nới `QrPayload nvarchar(850)` cho `FVN_ProductionOutputPalletVoucher` / `FVN_ProductionOutputPallet`; tạo `usp_FVN_ProductionOutput_PackagePlan`; viết lại `usp_FVN_ProductionOutput_PackageBuild` sang v3 (`@Labels MES.tt_FVN_LabelQr`, bỏ `FVN-PALLET:`/`FVN-PALLET-UNIT:`, gọi `usp_FVN_HandlingUnit_Create` v3); nới `usp_FVN_ProductionOutput_VoucherCartons` `@QrPayload nvarchar(850)`; gỡ kiểm `FVN_ComponentLotLabelHistory` khỏi `usp_FVN_LabelPrint_Request`. | Sao lưu 3 đối tượng vào `MES.FVN_Backup386`. Rollback: `Rollback/386_ROLLBACK.sql` (fail-closed). |

### Chi tiết vá lỗi chính trong `384`
1. `FVN_LotPlan.ResultLabelId` chuẩn `COLLATE Latin1_General_100_BIN2`; `usp_FVN_LotPlan_Link` kiểm `SiteCode`, `PartNo` và chặn HU terminal (`VOID`/`RETIRED`/`SHIPPED`/`CONSUMED`).
2. `ufn_FVN_QrV3SingleLotMatches` từ chối khóa JSON thiếu (`NULL`) và kiểm `quantity` đúng kiểu JSON number (`OPENJSON` `type = 2`).
3. `usp_FVN_HandlingUnit_ResolveQr` & `usp_FVN_LabelPrint_HistoryByQr`: sửa `HASHBYTES` từ `varbinary(1000)` → `varbinary(1700)` khớp cột computed `QrPayloadHash` (`375`); nới `@QrPayload` của `HistoryByQr` lên `nvarchar(850)`.
4. `usp_FVN_Label_Resolve`: siết kiểm UUID hex chữ thường `[0-9a-f]` theo `CK_FVN_LabelIdentity_Format` (`374`).
5. `usp_FVN_ComponentPO_Release`: dùng `@own` transaction để không rollback transaction cha khi gọi từ `ComponentPO_Transition`.
6. `usp_FVN_ComponentLot_ReceiveHandlingUnit`: chặn `@IdempotencyKey > 162` ký tự ở nhánh nhận một phần (tránh cắt cụt `:RECEIVED`/`:REMAINDER`); gỡ comment nhắc `SyncTemHandlingUnit`.
7. `usp_FVN_ComponentReceipt_Post`: trim và gán lại các tham số chuỗi; đối chiếu thêm `ReceiptNo`/`TargetSlotId` khi replay idempotency.
8. `usp_FVN_ComponentPO_HuLifecycle`: sửa `JOIN` nhánh `RECEIPT_SPLIT` sang `FVN_ComponentLot` + `FVN_ComponentPurchaseOrderLine` (giữ đủ lineage khi nhận một phần nhiều lần).
9. `ComponentLot_Void`, `ComponentPO_Transition` (`50`/`900`), `ComponentPoLine_ShortClose`: chuyển HU `AWAITING_RECEIPT` liên quan sang `VOID`.
10. 3 trigger lifecycle (`tr_FVN_DeliveryAllocation_HULifecycle`, `tr_FVN_HandlingUnitMaterialEvent_Lifecycle`, `tr_FVN_ProductionOutputReceipt_HULifecycle`): gỡ `OR h.QrPayload LIKE N'FVNFG|%'`, đổi thông báo `HU FVN-HU` → `HU FVN`.
11. `Delivery_CancelSession`: gỡ khối gọi `usp_FVN_FgLotCombine_ReleaseSession`.
12. `LabelPrint_Request`: gỡ nhánh `COMPONENT_PALLET`, `COMPONENT_LOT_COMBINE`, `FG_LOT_COMBINE` (mốc cắt nhánh `COMPONENT_PALLET` dừng ngay trước `ELSE IF @LabelSubjectType='PRODUCTION_ORDER_LABEL'` vì không có dấu `;` sau `END`).
13. `Delivery_ScanAndAllocate` & `Delivery_ScanMultiLotHandlingUnit`: bỏ `FVN-HU:`, `FVNFG|`, chặn `FVN_FgLotCombine`; kiểm bắt buộc `FVN|` + `ufn_FVN_QrV3Check(@QrPayload, h352.LabelId) = 1`.

### Chi tiết `usp_FVN_ProductionOutput_PackagePlan` & `PackageBuild` (`386`)
- `PackagePlan(@DistributionLineId, @ActorCode)` yêu cầu `HandedOverAtUtc IS NOT NULL` (`61835`), giữ nguyên `RunNo`, `LocationNo`, `sp_getapplock('PKGNO|...')`, `PalletOffset` (`335`), cấp `LabelId` idempotent cho:
  - Voucher (`FG`/`PALLET`): `OUTPKG-VOUCHER:<DistributionLineId>`
  - Pallet (`FG`/`PALLET`): `OUTPKG-PALLET:<DistributionLineId>:P<PalletNo>`
  - Carton (`FG`/`CARTON`): `OUTPKG-LINE:<DistributionLineId>:P<PalletNo>:C<CartonNo>`
- Trả các cột: `PlanKey`, `LabelId`, `LabelType`, `TargetKind`, `SiteCode`, `PartNo`, `LotNo`, `Quantity`, `Uom`, `PalletNo`, `CartonNo`.
- `PackageBuild(@DistributionLineId, @ActorCode, @IdempotencyKey, @Labels MES.tt_FVN_LabelQr READONLY)` kiểm từng QR v3 bằng `ufn_FVN_QrV3SingleLotMatches`, kiểm tổng số QR gửi lên khớp kế hoạch (`67026`), và gọi `usp_FVN_HandlingUnit_Create` theo chữ ký v3.

---

## 2. Các file C# đã đồng bộ

| File | Thay đổi |
|---|---|
| `PCTP/Modules/MesPlanning/UI/FormProductionOutputDistribution.cs` | `IssueCartonLabels`: đọc cột `LabelType` từ `PackagePlan` (fallback `CARTON`) khi gọi `FvnLabelIssuer.Issue` để cả Voucher, Pallet và Carton đều nhận QR v3 đúng loại. |
| `PCTP/Modules/MesPlanning/UI/FormHandlingUnitPacking.cs` | `CreateContainer`: yêu cầu nhập `PartNo`, `LotNo`, `Qty`, lấy `MaterialLotId`/`LotType`/`UnitMeas`, phát hành `LabelId` + QR v3 qua `FvnLabelIssuer`, gọi `usp_FVN_HandlingUnit_Create` với `@LabelId` + `@QrPayload` (`InputOutput`), sau đó gọi `usp_FVN_HandlingUnit_AddLot` ngay để snapshot QR khớp nội dung HU. |
| `PCTP/Modules/KhoLinhKien/ComponentPoShortfall.cs` | `LotSql`: thay `MES.FVN_ComponentLotLabelHistory` bằng `MES.FVN_HandlingUnitLabelPrint` (`LabelSubjectType='HU'`, `LabelSubjectId=c.HandlingUnitId`, `PrintStatus='PRINTED'`). `ReissueRemaining`: bỏ gọi thủ tục đã xóa `usp_FVN_ComponentPoLine_ReissueRemaining`, chuyển sang `ComponentPoLabelIssueService.IssueAll` (chặn các cờ legacy `replaceUnreceived`/`reopenShortClosed`/`extraQty`/`packQty` bằng thông báo rõ ràng). |
| `PCTP/Modules/KhoLinhKien/ComponentPoStatus.cs` | `LotReceiptSql`: bỏ `OUTER APPLY` vào `MES.FVN_ComponentLotLabelHistory`, dùng `plannedPrint.PrintStatus` / `plannedPrint.PrintedAtUtc` từ `MES.FVN_HandlingUnitLabelPrint`. |
| `PCTP/Modules/NhapKho/ComponentReceiving/ComponentReceivingQuery.cs` | `LotSql`: thay `MES.FVN_ComponentLotLabelHistory` bằng tổng `CopyCount` từ `MES.FVN_HandlingUnitLabelPrint` (`LabelSubjectType='HU'`, `PrintStatus='PRINTED'`). |

---

## 3. Kết quả kiểm tra & giới hạn

- **Mô phỏng Python trên bản live export**:
  - `384` (C1–C5): khớp 100% các mốc cắt/thay trên `EXPORT_LIVE_DEFINITIONS_READONLY2.csv`; sạch `FVNFG|`, `FVN-HU:`, `FVN_FgLotCombine`, `FVN_ComponentLotCombine`.
  - `386` (bước 5 trên `LabelPrint_Request` sau `384`): xác nhận mốc neo sau `DECLARE @LegacyPrinted bit=0;` cắt đúng nhánh `FVN_ComponentLotLabelHistory` và giữ nguyên các khối kiểm `59624`/`59625`/`59658` và `PRODUCTION_ORDER_LABEL`.
- **Kiểm tra cú pháp SQL Server 2016** trên `384`, `385`, `386`, `384_ROLLBACK`, `386_ROLLBACK`: không có `CREATE OR ALTER`, không có `STRING_AGG`, toàn bộ `THROW` ≥ `50000`, `386` không còn literal `N'FVN-PALLET:'` / `N'FVN-PALLET-UNIT:'`.
- **Build/test .NET**: `dotnet test PCTP.QC.Tests\PCTP.QC.Tests.csproj --no-restore` bị chặn bởi lỗi compile có sẵn từ commit trước tại `PCTP.QC.Tests/HuDomainFvnV3Tests.cs` (`The type or namespace name 'HuDomain' could not be found`, không liên quan các file đã sửa đợt này).
- **Chưa chạy SQL Server thực tế**: không có instance SQL Server trong môi trường này.

---

## 4. Thứ tự triển khai khuyến nghị

1. Backup full database `FVN_PCTP`.
2. Chạy `384_MES_FvnLabelConfigAlignmentAndFixes.sql` và kiểm kết quả cuối (danh sách module còn literal cũ, số dòng `FVN_ComponentPackSpec` chưa chuyển đổi).
3. Chạy `385_MES_BackfillPackagingSpecFromComponentPackSpec.sql` với `@DryRun = 1` để rà soát `SkippedRows` và `DefaultedToPcsCount`, sau đó đặt `@DryRun = 0` và chạy lại.
4. Chạy `386_MES_ProductionOutputPackageV3AndLabelCleanup.sql`.
5. Chạy lại `380_MES_FvnPurgeLegacyLabelArchitecture.sql` để purge thêm các đối tượng đã hết tham chiếu.
6. Sửa lỗi có sẵn `HuDomainFvnV3Tests.cs`, build & chạy toàn bộ test, rồi kiểm thử end-to-end trên môi trường TEST (PO release/issue/print, nhận đủ/một phần, đóng gói đầu ra sản xuất, scan giao hàng, pack/unpack pallet).
7. Xem xét bước tiếp theo: dọn nốt `PRODUCTION_ORDER_LABEL` (hiện không còn nơi gọi trong `PCTP`), và hoàn tất nhóm `6.2-A`/`6.2-B` trong [LABEL_CUTOVER_WORKLIST.md](LABEL_CUTOVER_WORKLIST.md).
