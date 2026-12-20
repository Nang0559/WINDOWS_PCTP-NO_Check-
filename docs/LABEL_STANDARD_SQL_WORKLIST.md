# Việc SQL còn lại theo chuẩn tem duy nhất (quét tĩnh, commit 2f78f77 + vá 379/380)

Phương pháp: dựng lại định nghĩa CUỐI của module từ migrations 001–381 (bỏ 379/380), tìm module còn nhắc đối tượng/token của kiến trúc cũ.
**Giới hạn:** không chạy được SQL Server; module bị vá bằng `OBJECT_DEFINITION`+`REPLACE` (350, 353, 362, 369–371, 377) chỉ chính xác khi đối chiếu bằng `Ops/EXPORT_LIVE_DEFINITIONS_READONLY.sql` trên DB thật.

## 0. Đã sửa trong đợt này
| Mục | Sửa |
|---|---|
| 379 | Kiểm tra TRƯỚC toàn bộ và gom mọi vấn đề vào một result set (mốc lệch, module còn nhắc FVN2, module phụ thuộc), THROW 66819, chưa ghi gì. Kiểm tra DB/378 chuyển vào trong khối TRY (THROW ở batch riêng không chặn các batch sau). Đã đối chiếu 7 mốc với định nghĩa cuối dựng từ migration (036, 296): cả 7 khớp đúng 1 lần, và sau khi cắt không còn `FVN_ProductionLabel`/`FVN_ComponentPallet`. |
| 380 | Tên trigger sai `tr_FVN_MergedLot_NoReLotClash` → đúng `tr_FVN_MergedLot_NoRealLotClash` (349). Với tên sai, trigger không bị xóa và chính nó bị báo là module phụ thuộc (THROW 66790). Cùng lỗi đã sửa ở `Ops/` và `Diagnostics/EXPORT_LIVE_DEFINITIONS_READONLY.sql`, và ở `LABEL_STANDARD_SQL_AUDIT.md`. |

## 1. Chặn 380 (còn nhắc đối tượng sắp xóa) — phải viết lại trước khi chạy 380
| Module | Nhắc | Việc |
|---|---|---|
| `dbo.usp_FVN_Report_CurrentStock` (230) | `vw_FVN_FgLotRegister` | đọc tồn FG từ HU/LOT balance |
| `MES.tr_FVN_HuLabelPrint_QrSnapshot` (296) | `FVN_ComponentLotCombine`, `FVN_FgLotCombine`, `FVN_ProductionOrderLabel` | bỏ nhánh subject combine/production order label |
| `MES.usp_FVN_LabelPrint_Request` (296 + 379) | `FVN_ComponentLotCombine`, `FVN_FgLotCombine`, `FVN_ProductionOrderLabel`, `ComponentLotLabelHistory` | chỉ còn subject `HU` |
| `MES.usp_FVN_ComponentHU_ListIssueCandidates` (236) | `FVN_ComponentLotCombine(Line)` | bỏ ghép LOT cũ khỏi ứng viên cấp phát |
| `MES.usp_FVN_ComponentPO_Release` (221) | `usp_FVN_ComponentLot_IssueTem` | chỉ kiểm tra + đặt RELEASED (381 PlanLabels/IssueLabels) |
| `MES.usp_FVN_ComponentPoLine_ReissueRemaining` (221) | `usp_FVN_ComponentLot_IssueTem` | bỏ; in thêm = gọi lại PlanLabels + IssueLabels |
| `MES.usp_FVN_ComponentReceipt_Post` (300) | `usp_FVN_ComponentLot_SyncTemHandlingUnit` | nhận hàng theo HU qua `LabelId` |
| `MES.usp_FVN_QrCutover_Readiness` (376) | `ufn_FVN_BuildTemQr` | chỉ nhắc tên trong kiểm tra; đổi sang đọc token từ bảng cấu hình hoặc đặt `IgnoreDependents` có chủ đích |
| `MES.vw_FVN_FgCartonBalance` (372) | `FVN_FgLotCombine(Line)` | bỏ join bảng combine; giữ lọc theo HU/LOT |
| `MES.vw_FVN_HandlingUnitOperationHistory` (298) | `FVN_ComponentLotCombine(Line)`, `FVN_FgLotCombine(Line)` | chỉ lịch sử từ `HandlingUnitOperation` |

## 2. Còn literal QR cũ / bóc QR kiểu `lot|tem`
`FVN-HU:`: `tr_FVN_deliveryallocation_hulifecycle`, `tr_FVN_handlingunitmaterialevent_lifecycle`, `tr_FVN_productionoutputreceipt_hulifecycle`, `usp_FVN_delivery_scanandallocate`, `usp_FVN_delivery_scanmultilothandlingunit`, `usp_FVN_qrcutover_readiness`, `usp_FVN_qrcutover_setenforcement`.
Bóc `lot|tem` bằng `|`: `fvn_fn_deliverykey`, `usp_FVN_delivery_confirmstock`, `ufn_fvn_lotnolayout_checksum`, `usp_FVN_ai_ngrisk_generate`, `usp_FVN_ai_ngrisk_score`, `usp_FVN_customerorderpartrequest_import`, `usp_FVN_deliverygenealogy_timeline`, `usp_FVN_fgflow_grid`, `usp_FVN_lotplan_create`, `usp_FVN_lotplan_recordscan`, `usp_FVN_productionoutput_packagebuild`.
(`usp_FVN_QrCutover_*` chứa token cũ có chủ đích để kiểm tra.) Quy tắc thay: so khớp `QrPayload` chính xác hoặc tra `LabelId`; không tách chuỗi.

## 3. Hệ tem trước nhận hàng (doc `LABEL_PRE_RECEIPT_REMOVAL.md`, migration 382 chưa có)
Còn đọc/ghi `ComponentLotLabelHistory`: `usp_FVN_componentflow_grid`, `usp_FVN_componentlabel_reserve`, `usp_FVN_componentlot_reprintlabel`, `usp_FVN_componentlot_void`, `usp_FVN_componentpo_labeldata`, `usp_FVN_componentpo_labellog`, `usp_FVN_componentpoline_reissueremaining`, `usp_FVN_labelprint_request`.
Còn dùng `FVN_ProductionOrderLabel`: `tr_FVN_hulabelprint_qrsnapshot`, `usp_FVN_labelprint_request`, `usp_FVN_productionorder_labelbuild`, `usp_FVN_productionorder_labelcontext`, `usp_FVN_productionorder_labeldata`, `usp_FVN_productionorder_labellog`, `vw_FVN_uiproductionorder`, `vw_FVN_uiproductionorderlabel`.
Module nhắc `FVN_ComponentLot` (một phần là hợp lệ vì đây là dòng "chờ nhận" của PO; chỉ phần LabelHistory/Claim/QR `lot|tem` phải bỏ): 30 module.

## 4. Thứ tự đề xuất (từng phần)
1. Chạy lại 379 mới; nếu THROW 66819, gửi result set để vá đúng mốc.
2. 381 → viết lại nhóm mục 1 (từng module từ định nghĩa thật) → chạy 380 → 382.
3. C# cùng đợt: `QrKindRegistry` (đọc `dbo.FVN_QrPrefix` đã bị xóa), `ComponentLabelCatalog`, `ComponentPackSplit`, `ProductionExecutionRepository`, `FgManualCombineService`, form tách/ghép FG và linh kiện dùng `FvnLabelIssuer` + HU operation.
