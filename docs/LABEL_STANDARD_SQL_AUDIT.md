# Rà soát SQL theo chuẩn tem duy nhất (be29fc4 → migration 378/379)

Căn cứ: UNIFIED_LABEL_STANDARD.md §4, §7, §11.3, §14; HANDLING_UNIT_LIFECYCLE.md; quyết định chủ dự án: không ngại dữ liệu, loại bỏ kiến trúc cũ.

Phương pháp: quét 470 file SQL (migrations 001–377), lấy định nghĩa CUỐI của 662 thủ tục/hàm/view/trigger, đối chiếu token QR cũ (`FVN-HU:`, `FVN1|`, `FVNFG|`, `FVNWIP|`, `FVN2|`, `FVNG|`), bộ đếm tem, mã lô ghép, rồi đếm nơi C# còn gọi.

**Giới hạn:** không có SQL Server để chạy; nhiều thủ tục bị vá bằng `OBJECT_DEFINITION`+`REPLACE` qua các migration (350, 353, 370, 377) nên định nghĩa thật phải đối chiếu bằng 378 (kết quả chỉ đọc) trên DB thật.

## 1. Lệch kiến trúc đã sửa trong 378

| Thủ tục | Lệch | Sửa |
|---|---|---|
| `MES.usp_FVN_HandlingUnit_Create` | tự dựng `FVN-HU:<GUID>` / QR `lot|tem` bằng `Tem_NextTemNo` + `BuildTemQr` | nhận `@LabelId` + QR v3 từ C#, kiểm `ufn_FVN_QrV3Check`, Site/loại nhãn, một nhãn một HU |
| `MES.usp_FVN_HandlingUnitOperation_CreateOutput` | tự dựng `FVN-HU:<GUID>`, ghi `MergedLotCode`, `@QrPayload` bị xóa đầu thủ tục | nhận `@LabelId` + QR v3, INSERT kèm `LabelId`; giữ nguyên mọi kiểm tra LOT/ProductionLotCode của 300 |

## 2. Kiến trúc cũ bị xóa trong 379 (fail-closed)

379 dừng (THROW 66790) nếu còn module khác nhắc tới đối tượng sắp xóa; đặt `MES.FVN_PurgeControl.IgnoreDependents=1` để xóa bất chấp. Bảng và dữ liệu bị xóa không khôi phục được; module có backup trong `MES.FVN_Purge379Backup`.

| # | Loại | Đối tượng | C# còn tham chiếu (tên tệp) |
|---|---|---|---|
| 1 | trigger | `MES.tr_FVN_MaterialLot_NoMergedPrefix` | — |
| 2 | trigger | `MES.tr_FVN_MergedLot_NoRealLotClash` | — |
| 3 | view | `MES.vw_FVN_LotTemLedger` | Modules/MesPlanning/LotAllocationService.cs |
| 4 | view | `MES.vw_FVN_HandlingUnitLegacyEvidence` | — |
| 5 | proc | `MES.usp_FVN_Tem_NextTemNo` | — |
| 6 | proc | `MES.usp_FVN_ComponentLot_NextTemNo` | — |
| 7 | proc | `MES.usp_FVN_HandlingUnit_AllocateQr` | — |
| 8 | proc | `MES.usp_FVN_MergedLot_Issue` | — |
| 9 | proc | `dbo.usp_FVN_QrPrefix_SetEmit` | — |
| 10 | proc | `MES.usp_FVN_ComponentLot_SyncTemHandlingUnit` | — |
| 11 | proc | `MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit` | — |
| 12 | proc | `MES.usp_FVN_HandlingUnit_ReclassifyLegacy` | — |
| 13 | proc | `MES.usp_FVN_HandlingUnit_SetLegacyTransformMode` | — |
| 14 | proc | `MES.usp_FVN_LabelPrint_RegisterLegacyComponentCombine` | Shared/Labels/HandlingUnitLabelService.cs |
| 15 | proc | `MES.usp_FVN_ComponentLot_IssueTem` | — |
| 16 | function | `MES.ufn_FVN_BuildTemQr` | — |
| 17 | function | `dbo.ufn_FVN_QrKind` | Shared/QrKindRegistry.cs |
| 18 | function | `MES.ufn_FVN_HandlingUnitLabelMerge` | Modules/MesPlanning/UI/FormHandlingUnitPacking.cs |
| 19 | table | `dbo.FVN_QrPrefixChangeLog` | — |
| 20 | table | `dbo.FVN_QrPrefix` | Modules/MesPlanning/HandlingUnitOperationService.cs, Program.cs, Shared/QrKindRegistry.cs |
| 21 | table | `MES.FVN_MergedLotSeq` | — |
| 22 | table | `MES.FVN_MergedLot` | — |
| 23 | trigger | `MES.tr_FVN_ComponentLotCombine_Retired` | — |
| 24 | trigger | `MES.tr_FVN_ComponentLotCombine_LegacyGuard` | — |
| 25 | trigger | `MES.tr_FVN_ComponentLotCombineLine_Immutable` | — |
| 26 | trigger | `MES.tr_FVN_FgLotCombine_LegacyGuard` | — |
| 27 | trigger | `MES.tr_FVN_HuSplitMerge_LegacyGuard` | — |
| 28 | trigger | `MES.tr_FVN_HuFeatureFlag_LegacyModeLocked` | — |
| 29 | trigger | `MES.tr_FVN_DeliveryAllocation_FgLotCombineIssue` | — |
| 30 | trigger | `MES.tr_FVN_DeliveryAllocation_FgManualCombineIssue` | — |
| 31 | trigger | `MES.trg_FVN_FgLotCombineLine_LotPlanHold` | — |
| 32 | trigger | `MES.tr_FVN_HandlingUnitMaterialEvent_CombineHold` | Modules/MesPlanning/ComponentDemandRepository.cs |
| 33 | view | `MES.vw_FVN_FgLotRegister` | Infrastructure/Repositories/DocQRRepository.cs, Infrastructure/Stock/StockReceivingRepository.cs, Modules/BaoCao/Infrastructure/Repositories/ComponentBomTraceRe |
| 34 | proc | `MES.usp_FVN_ComponentHU_Split` | Modules/KhoLinhKien/ComponentPackSplit.cs, Modules/MesPlanning/ComponentDemandRepository.cs, Modules/MesPlanning/ComponentTemSplitCombineRules.cs, Modules/MesPl |
| 35 | proc | `MES.usp_FVN_ComponentHU_SplitMulti` | Modules/MesPlanning/ComponentDemandRepository.cs, Modules/MesPlanning/ComponentTemSplitCombineRules.cs |
| 36 | proc | `MES.usp_FVN_ComponentHU_Merge` | Modules/MesPlanning/ComponentDemandRepository.cs |
| 37 | proc | `MES.usp_FVN_ComponentHU_LabelData` | Modules/MesPlanning/ComponentDemandRepository.cs, Modules/MesPlanning/IComponentDemandService.cs, Modules/MesPlanning/UI/ComponentTemLabelPrinter.cs |
| 38 | proc | `MES.usp_FVN_ComponentTem_Split` | — |
| 39 | proc | `MES.usp_FVN_FgHU_SplitMulti` | Modules/GiaoHangKhach/Services/FgCartonService.cs |
| 40 | proc | `MES.usp_FVN_FgManualCombine` | Modules/GiaoHangKhach/Services/FgManualCombineService.cs |
| 41 | proc | `MES.usp_FVN_FgManualCombine_List` | Modules/GiaoHangKhach/Services/FgManualCombineService.cs |
| 42 | proc | `MES.usp_FVN_FgCombine_Pick` | — |
| 43 | proc | `MES.usp_FVN_FgCombine_Targets` | — |
| 44 | proc | `MES.usp_FVN_FgLotCombine_Void` | Modules/GiaoHangKhach/Services/FgManualCombineService.cs |
| 45 | proc | `MES.usp_FVN_FgLotCombine_CartonQrs` | Modules/GiaoHangKhach/Services/FgCartonService.cs |
| 46 | proc | `MES.usp_FVN_FgLotCombine_MarkPrinted` | Modules/GiaoHangKhach/Services/FgCartonService.cs |
| 47 | proc | `MES.usp_FVN_FgLotCombine_ReleaseSession` | — |
| 48 | proc | `MES.usp_FVN_FgLotCombine_SetPrintQr` | Modules/GiaoHangKhach/Services/FgCartonService.cs |
| 49 | proc | `MES.usp_FVN_Delivery_FgCombinePlan` | Modules/GiaoHangKhach/Services/FgCartonService.cs |
| 50 | proc | `MES.usp_FVN_Delivery_RecordFgLotCombine` | Modules/GiaoHangKhach/Services/FgCartonService.cs |
| 51 | proc | `MES.usp_FVN_Delivery_FgCombinePicks` | Modules/GiaoHangKhach/Services/FgDeliveryHuMergeService.cs, Modules/GiaoHangKhach/Services/FgDeliveryHuPlan.cs |
| 52 | proc | `MES.usp_FVN_ComponentLotCombine_Create` | Modules/MesPlanning/ComponentDemandRepository.cs, Modules/MesPlanning/ComponentTemSplitCombineRules.cs |
| 53 | proc | `MES.usp_FVN_ComponentLotCombine_Get` | Modules/MesPlanning/ComponentDemandRepository.cs |
| 54 | proc | `MES.usp_FVN_ComponentLotCombine_MarkIssued` | Modules/MesPlanning/ComponentDemandRepository.cs |
| 55 | proc | `MES.usp_FVN_ComponentLotCombine_Void` | Modules/MesPlanning/ComponentDemandRepository.cs |
| 56 | proc | `dbo.usp_FVN_Report_MergeLotLabel` | Domain/Interfaces/ISqlRepository.cs, Infrastructure/Repositories/SqlRepository.cs, Modules/GiaoHangKhach/Repositories/DeliverySessionReadModelRepository.cs, Mod |
| 57 | proc | `dbo.usp_FVN_Report_SplitLotLabel` | Modules/GiaoHangKhach/Services/TachLotPrintService.cs, Modules/GiaoHangKhach/SubForm/FormTachLotGiaoHang.cs |
| 58 | proc | `dbo.usp_FVN_Delivery_StageGhepLotPrint` | Domain/Interfaces/ISqlRepository.cs, Infrastructure/Repositories/SqlRepository.cs, Modules/GiaoHangKhach/Repositories/DeliverySessionReadModelRepository.cs, Mod |
| 59 | table | `MES.FVN_FgLotCombineLine` | — |
| 60 | table | `MES.FVN_FgLotCombine` | Modules/GiaoHangKhach/Services/FgCartonService.cs, Modules/GiaoHangKhach/Services/FgDeliveryHuMergeService.cs, Modules/GiaoHangKhach/Services/FgManualCombineSer |
| 61 | table | `MES.FVN_ComponentLotCombineLine` | Modules/MesPlanning/ComponentDemandRepository.cs |
| 62 | table | `MES.FVN_ComponentLotCombine` | Modules/MesPlanning/ComponentDemandRepository.cs, Modules/MesPlanning/ComponentTemSplitCombineRules.cs |
| 63 | table | `dbo.FVN_DeliveryGhepLotPrintTmp` | Domain/Interfaces/ISqlRepository.cs |

## 3. Không xóa trong 379 — phải viết lại / quyết định (danh sách việc kế tiếp)

| Đối tượng | Lý do |
|---|---|
| `MES.usp_FVN_Delivery_MergeLot` | luồng FIFO giao hàng, gộp LOT (114) |
| `MES.usp_FVN_Delivery_TakeLotAndMerge` | luồng FIFO giao hàng, lấy LOT và ghép (114) |
| `MES.usp_FVN_Delivery_RecordHuMerge` | ghi nhận ghép HU khi giao hàng (312) |
| `MES.usp_FVN_ProductionOutput_PackageBuild` | tạo HU rỗng qua HandlingUnit_Create: phải nhận danh sách LabelId/QR đã phát hành |
| `MES.usp_FVN_Delivery_ScanAndAllocate` | reader quét: bỏ phân tích FVN-HU:/lot|tem, so khớp QrPayload chính xác |
| `MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit` | reader quét (312) |
| `MES.usp_FVN_HandlingUnit_Phase1Activate` | kiểm tra kích hoạt còn dùng literal FVN-HU: |
| `MES.usp_FVN_HandlingUnit_ResolveQr` | reader HU theo QR (297) |
| `MES.usp_FVN_ProductionLabel_Prepare` | tem công đoạn/palet FVN2| (35) - cần quyết định riêng |
| `MES.usp_FVN_ComponentPallet_Lots` | palet linh kiện FVN2| (63) |

## 4. Quy trình cutover SQL
1. Chạy 378 (tắt cưỡng chế). Đọc result set cuối: module còn gọi writer cũ hoặc còn literal QR cũ.
2. Viết lại các module ở mục 3 + module do 379 báo (phụ thuộc). C# chuyển sang `FvnLabelIssuer` → `usp_FVN_Label_Allocate` → writer v3 (`@QrPayload` là InputOutput).
3. Reset dữ liệu test (`SQL/FVN_PCTP/05_MES/FVN_PCTP_RESET_BUSINESS_DATA_DEV.sql`), rồi chạy 379.
4. `EXEC MES.usp_FVN_QrCutover_Readiness`; khi sạch: `EXEC MES.usp_FVN_QrCutover_SetEnforcement @Enforce=1,@ActorCode=N'...'`.

## 5. Cập nhật sau quyết định chủ dự án (migration 379 mới, purge đổi thành 380)

Quyết định: (1) tem công đoạn và pallet linh kiện `FVN2|` **xóa hẳn**; (2) quét tay LOT trần ở `Delivery_ScanAndAllocate` **bỏ hẳn**.

| Migration | Nội dung |
|---|---|
| 379 (mới) | Sửa 3 module phụ thuộc bằng cách cắt đoạn theo mốc trên định nghĩa thật (`ProductionWorkflow_Transition`, `ComponentLabel_Reserve`, `LabelPrint_Request`), rồi xóa trigger `LabelGate`, 4 thủ tục `ProductionLabel_*`, 3 thủ tục `ComponentPO_Pallet*`, `ComponentPallet_Lots` và 4 bảng FVN2. Mốc lệch hoặc còn module khác phụ thuộc thì dừng, không ghi gì. |
| 380 (số cũ 379) | Purge kiến trúc cũ, thêm nhóm công cụ chuyển kiến trúc cũ: `Phase1Activate`, `vw_..Phase1Readiness`, `ComponentLot_LockTemNo`, `vw_ComponentTemStatus`, `Delivery_PreflightLegacyDependencies`. |

Việc còn lại trước khi chạy 380 (module khác còn phụ thuộc, phải viết lại từ định nghĩa thật; xem `Ops/EXPORT_LIVE_DEFINITIONS_READONLY.sql`):
`ComponentPo_Release`, `ComponentPoLine_ReissueRemaining`, `ComponentReceipt_Post`, `Delivery_ScanAndAllocate` (bỏ nhánh LOT trần), `Delivery_ScanMultiLotHandlingUnit`, `Delivery_RecordHuMerge`, `Delivery_MergeLot`, `Delivery_TakeLotAndMerge`, `ProductionOutput_PackageBuild`, `ComponentHU_ListIssueCandidates`, `Report_CurrentStock`, `vw_FgCartonBalance`, `vw_HandlingUnitOperationHistory`, 3 trigger lifecycle còn literal `FVN-HU:`.
Chưa có thay thế nên chưa xóa: `usp_FVN_HandlingUnit_ResolveQr` (cần `usp_FVN_Label_Resolve` theo LabelId), `usp_FVN_HandlingUnit_SetMultiLotMode` (cờ chặn multi-LOT trái chuẩn mới nhưng các guard 308+ còn đọc cờ này).
Còn là kiến trúc tem cũ nhưng chưa nằm trong danh sách xóa: hệ tem trước nhận hàng của `FVN_ComponentLot` (QR lot|tem, `FVN_ComponentLotLabelHistory`, `FVN_ComponentLabelClaim`, `FVN_ComponentTagReissue`) và `FVN_ProductionOrderLabel`; cần quyết định riêng.
C# phải gỡ cùng đợt với 379: `ProductionExecutionRepository`, `ComponentPalletLabel`, `ComponentPalletLabelReport`, `ComponentLabelCatalog`, `ComponentPackSplit`.

## 6. Rà soát lại ở d190d72 và xử lý trong 382

Phương pháp: dựng lại định nghĩa cuối của 627 đối tượng SQL từ migrations 001–381, mô phỏng điều kiện chặn của 380 (tham chiếu theo tên) và quét C#. Không có SQL Server nên định nghĩa bị vá bằng `OBJECT_DEFINITION`+`REPLACE` chưa được tính; đối chiếu bằng 378 trên DB thật.

### 6.1 Đã xử lý (382 + C#)
| Điểm | Xử lý |
|---|---|
| C# `HandlingUnitOperationService.CreateOutput` chưa gửi `@LabelId` / QR v3 nên mọi tách/ghép sẽ lỗi 66410 sau 378 | Phát hành qua `FvnLabelIssuer` + `SqlLabelIdAllocator`, khóa idempotency `HUOP|operation|dòng`; QR liệt kê đủ mọi LOT; Uom lấy từ snapshot QR nguồn (QR nguồn không phải v3 bị từ chối) |
| C# đọc `dbo.FVN_QrPrefix` (380 xóa bảng) | Bỏ `RefreshQrEmitState` và lời gọi ở `Program.cs` |
| Cờ `MULTILOT_HU_MODE` / `IsMultiLotEnabled` / `IsComponentMultiLotEnabled` trái §2.2 | Bỏ khỏi C#; SQL: cờ khóa ALLOW (ràng buộc), xóa `SetMultiLotMode` |
| `IsPhase1Active` / `FVN_HandlingUnitPhase1Control` | Bỏ cổng; chỉ còn đường chứng từ HU chung |
| `FgCartonService.SplitCarton` (gọi `FgHU_SplitMulti`, 380 xóa) | Xóa |
| `RequireQrMatchesLotType` đoán theo tiền tố, nhận alias cũ | So `labelCategory` của QR v3 đã giải mã |
| LotPlan (357): QR `nvarchar(120)` cắt cụt QR v3; `MergedLotCode`; cấp trùng giữa các kế hoạch; race khi lập kế hoạch | Rộng 850, `ResultLabelId`, tem đã quét bị giữ, `sp_getapplock`, hủy được kế hoạch LINKED |
| `vw_FVN_LotTemLedger` (380 xóa) | `vw_FVN_LotLabelLedger` trên HU/LabelId; C# `LotAllocationService.LabelLedger` |
| 3 trigger lifecycle còn `LIKE N'FVN-HU:%'` | Đổi điều kiện sang `FVN|%` (tự tìm theo định nghĩa, dừng nếu còn literal khác) |

### 6.2 Còn lại, theo thứ tự chặn 380
380 hiện sẽ DEFER 13 đối tượng vì các module sau còn nhắc tới chúng (sau 382 chạy lại 380 để xóa phần đã hết bị tham chiếu):
`vw_FVN_HandlingUnitOperationHistory`, `ComponentHU_ListIssueCandidates`, `vw_FVN_FgCartonBalance` (nhắc bảng `*LotCombine*`); `ComponentPO_Release`, `ComponentPoLine_ReissueRemaining`, `ComponentReceipt_Post` (nhắc `ComponentLot_IssueTem` / `SyncTemHandlingUnit`: đổi sang `ComponentPO_PlanLabels` / `IssueLabels` của 381); `dbo.usp_FVN_377_WidenQr` (công cụ migration, nhắc thủ tục cũ).

Chưa viết lại vì cần định nghĩa thật trên DB: `Delivery_ScanAndAllocate` (162) và `Delivery_ScanMultiLotHandlingUnit` (312) còn tách `FVN-HU:`; `ProductionOutput_PackageBuild` (335) tạo HU không qua LabelId; `HandlingUnit_ResolveQr` cần thay bằng resolve theo LabelId; chưa có `usp_FVN_Label_Resolve`/API (§10).

C# còn gọi thủ tục sẽ bị 380 xóa: `ComponentDemandRepository`, `FgCartonService`, `FgManualCombineService`, `TachLotPrintService`, `SqlRepository`/`ISqlRepository`, `ComponentTemLabelPrinter`, `MergeLotChainRules`, `HuLabelData`, `FgDeliveryHuPlan`, `FgDeliveryHuMergeService`, `FormTachLotGiaoHang`, `DeliverySessionReadModelRepository`, `ComponentPackSplit`. C# còn đọc/ghi grammar cũ qua `QrKindRegistry` (`FVN1|`, `FVNFG|`, `FVN-HU:`, `FVN2|`, `FVNG|`, `lot|tem`, `GH-`): `ComponentLabelQr`, `ComponentPoLabelPrint`, `FormKiemKeHangVeScan`, `WarehouseVoucherRules`, `ProductionExecutionService`, `DeliveryScanRouter`, `PhieuService`, `MergedTemLabel`, `ComponentPalletLabel`, `ComponentTemSplitCombineRules`. Các nhóm này gắn với nhập hàng theo PO (381) và giao hàng FG, cần làm cùng nhau.

## 7. Xử lý ở 383 (và sửa lỗi 382)

**Lỗi 382 (Msg 207 `schema_id`)**: `sys.triggers` không có cột `schema_id`; đổi sang `OBJECT_SCHEMA_NAME(object_id)`. Các batch trước đó của 382 đã chạy nên chạy lại 382 là an toàn.

Migration `383_MES_FvnUnblockPurgeAndReceiptByHandlingUnit.sql` (yêu cầu 374, 376, 378, 381, 382; định nghĩa cũ được lưu vào `MES.FVN_Purge379Backup`). Sau 383 chạy lại 380.

| Mục 6.2 | Trạng thái | Cách xử lý |
|---|---|---|
| `vw_FVN_HandlingUnitOperationHistory`, `vw_FVN_FgCartonBalance` | xong | bỏ nhánh/điều kiện `*LotCombine*` (định nghĩa cuối không bị vá) |
| `ComponentHU_ListIssueCandidates` | xong, **có mốc cắt** | bị vá 237/241 nên cắt khối `hold`/`lotHold` trên định nghĩa thật; cột `HeldByOpenCombineQty`/`PartFreeQty`/`OpenCombineNo`/`LotHeldQty` giữ tên, giá trị 0/NULL; lệch mốc thì dừng (66631–66636) |
| `ComponentPO_Release` | xong | chỉ kiểm tra + đặt `RELEASED`; không tạo ComponentLot |
| `ComponentPoLine_ReissueRemaining` | xóa | in thêm = `PlanLabels` + `IssueLabels` (381) |
| `ComponentReceipt_Post` | xong | QR 850; nhận một phần cần thêm `@ReceivedLabelId/@ReceivedQr/@RemainderLabelId/@RemainderQr`; gọi `ComponentLot_ReceiveHandlingUnit` |
| `ComponentLot_ReceiveHandlingUnit` (mới, thay `SyncTemHandlingUnit`) | xong | nhận đủ/cuối: HU nguồn -> IN_STOCK; nhận một phần: hủy HU nguồn, HU phần đã nhận IN_STOCK và HU phần còn lại AWAITING_RECEIPT, mỗi HU một LabelId/QR v3; vết ở `FVN_ComponentReceiptHandlingUnitAllocation.RemainderHandlingUnitId` (thay `ComponentTagReissue`) |
| `ComponentLot_Void`, `ComponentPO_Transition`, `ComponentPoLine_ShortClose`, `ComponentPO_HuLifecycle` | xong | bỏ `ComponentLabelClaim`/`ComponentLotLabelHistory`/`ComponentTagReissue` (bảng xóa ở migration sau) |
| `usp_FVN_377_WidenQr` | xóa | công cụ một lần |
| `HandlingUnit_ResolveQr` / `usp_FVN_Label_Resolve` | xong | ResolveQr nhận 850; `Label_Resolve(@LabelId)` theo LabelId |
| `ComponentPO_IssueLabels` (381) | siết | kiểm bằng `ufn_FVN_QrV3SingleLotMatches` (JSON thiếu khóa = từ chối) |

**Hợp đồng C# cho nhận một phần** (nhận đủ không cần thêm gì): C# tính `RemainingAfter = IssuedQty - (ReceivedQty + Quantity)`; nếu > 0, cấp 2 LabelId qua `usp_FVN_Label_Allocate` với khóa `COMPREC:<IdempotencyKey>:RECEIVED` và `COMPREC:<IdempotencyKey>:REMAINDER` (COMPONENT/CARTON, Site của PO), dựng QR v3 một LOT (LOT = LOT nội bộ của ComponentLot, số lượng = `Quantity` và `RemainingAfter`, đơn vị = đơn vị dòng PO) bằng `FvnLabelIssuer`, rồi gọi `ComponentReceipt_Post` kèm 4 tham số. SQL từ chối nếu khóa, Site, loại tem hoặc nội dung QR không khớp (66601–66606).

### Còn lại sau 383
- **SQL cần định nghĩa thật trên DB (bị vá 6–11 lần, không dựng lại được từ file):** `Delivery_ScanAndAllocate`, `Delivery_ScanMultiLotHandlingUnit`, `ProductionOutput_PackageBuild`. Chạy `Ops/EXPORT_LIVE_DEFINITIONS_READONLY.sql` và gửi đúng 3 module này.
- **Xóa nhóm tem trước nhận hàng cũ** (`FVN_ComponentLotLabelHistory`, `FVN_ComponentLabelClaim`, `FVN_ComponentTagReissue`, `FVN_ProductionOrderLabel*`, `FVN_ProductionLabelProfile`, 10 thủ tục tem): sau khi 383 đã gỡ các tham chiếu ở trên; còn `LabelPrint_Request` và `ProductionOrder_Label*` cần viết lại trước.
- **C# (mục 5 và 6 của 6.2):** chưa sửa trong 383. Gồm các lớp gọi thủ tục sắp bị 380 xóa và các lớp còn đọc/ghi QR cũ qua `QrKindRegistry`; phải làm cùng đợt với luồng nhận hàng PO (PlanLabels → `FvnLabelIssuer` → IssueLabels; nhận một phần theo hợp đồng trên) và giao hàng FG.

