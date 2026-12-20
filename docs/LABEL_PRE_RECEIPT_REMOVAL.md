# Loại bỏ hệ tem trước nhận hàng (FVN_ComponentLot / FVN_ProductionOrderLabel)

Căn cứ: UNIFIED_LABEL_STANDARD.md §4, §5, §14; HANDLING_UNIT_LIFECYCLE.md; `docs/LABEL_STANDARD_SQL_AUDIT.md` (mục 5).

## 1. Quyết định (chủ dự án, 2026-12-20)

Hệ tem trước nhận hàng cũ là kiến trúc tem cũ, bị **xóa**. Theo chuẩn, tem linh kiện in trước khi nhận hàng là **HU ở trạng thái `AWAITING_RECEIPT` có LabelId**, và **HU được tạo ngay khi in tem**. Không ngại dữ liệu. QR v3 do C# dựng (`FvnLabelIssuer`), SQL chỉ cấp LabelId, kiểm và lưu.

## 2. Luồng mới (migration 381)

1. `usp_FVN_ComponentPO_PlanLabels(@PurchaseOrderId,@ActorCode,@LotIssueDate)`: tính các tem còn thiếu của PO (số lượng còn lại chia theo quy cách đóng gói, LOT = yyMMdd + SupplierId5 + ItemId5), cấp LabelId idempotent theo `PlanKey = COMPPO-LINE:<dòng PO>:<số thứ tự tem>`, trả: LabelId, PartNo, LOT, số lượng, đơn vị.
2. C# gọi `FvnLabelIssuer.Issue(..., labelCategory=COMPONENT, labelType=CARTON, một LOT, idempotencyKey=PlanKey)` ⇒ đúng LabelId ở bước 1, dựng QR v3.
3. `usp_FVN_ComponentPO_IssueLabels(@PurchaseOrderId,@ActorCode,@LotIssueDate,@Labels MES.tt_FVN_LabelQr)`: **đối chiếu từng QR** với kế hoạch (LabelId, Site, PartNo, LOT, số lượng, đơn vị, loại tem) rồi trong một giao dịch tạo MaterialLot RAW (nếu chưa), `FVN_ComponentLot` (kèm `HandlingUnitId`, `LabelId`), HU `OPEN` + nội dung + vòng đời `AWAITING_RECEIPT` + sự kiện `HU_CREATED`. Thiếu hoặc sai một QR ⇒ không tạo gì.
4. In tem bằng `FvnLabelPrintTable.Build/BuildFromQr` (mẫu `FVN_CARTON`). In lại giữ nguyên LabelId và payload.

`FVN_ComponentLot` còn tồn tại như dòng "chờ nhận" của PO (IssuedQty/ReceivedQty/Status); `TemNo` chỉ là số thứ tự hiển thị trong LOT, **không phải danh tính**; `QrPayload` là bản sao QR của HU (nguồn duy nhất là `FVN_HandlingUnit.QrPayload`).

## 3. Đối tượng bị loại bỏ (migration 382, fail-closed như 379/380)

Tìm bằng quét định nghĩa cuối của 668 module trong migrations 001–380 (module bị vá bằng `REPLACE` phải đối chiếu trên DB thật bằng `Ops/EXPORT_LIVE_DEFINITIONS_READONLY.sql`).

| Loại | Đối tượng |
|---|---|
| Bảng | `FVN_ComponentLotLabelHistory`, `FVN_ComponentLabelClaim`, `FVN_ComponentTagReissue`, `FVN_ProductionOrderLabel`, `FVN_ProductionOrderLabelHistory`, `FVN_ProductionLabelProfile` |
| Thủ tục tem cũ | `ComponentLabel_Reserve`, `ComponentLabel_Release`, `ComponentLot_ReprintLabel`, `ComponentPO_LabelData`, `ComponentPO_LabelLog`, `ComponentPO_PalletLabelLog`, `ProductionOrder_LabelBuild`, `ProductionOrder_LabelContext`, `ProductionOrder_LabelData`, `ProductionOrder_LabelLog` |
| View | `vw_FVN_UiProductionOrderLabel` (và phần nhãn trong `vw_FVN_UiProductionOrder`) |

**Giữ lại** (không phải tem): `FVN_ProductionPackSpec` (quy cách đóng gói, các thủ tục `ProductionOutput_*` dùng).

## 4. Module phải viết lại trước khi xóa (đang phụ thuộc hệ cũ)

| Module | Việc |
|---|---|
| `ComponentPO_Release` | chỉ kiểm tra + đặt `RELEASED` (không tạo ComponentLot, không `ComponentLot_IssueTem` đã bị 380 xóa) |
| `ComponentPoLine_ReissueRemaining` | bỏ; việc in thêm tem phần còn lại = gọi lại `PlanLabels` + `IssueLabels` (kế hoạch tự tính phần còn thiếu) |
| `ComponentLot_Void` | hủy HU `AWAITING_RECEIPT` qua `usp_FVN_HandlingUnit_Transition` (VOID), không động tới `LabelHistory`/`Claim` |
| `ComponentPO_Transition`, `ComponentPoLine_ShortClose` | bỏ phần giải phóng `ComponentLabelClaim`; hủy/short-close void HU chờ nhận tương ứng |
| `ComponentLot_SyncTemHandlingUnit`, `ComponentPO_HuLifecycle`, `ComponentLot_EnsurePreIssueHU` | thay bằng khóa theo `ComponentLot.HandlingUnitId` (không tìm HU theo QR lot\|tem) |
| `ComponentReceipt_Post` | nhận hàng theo HU: quét QR v3 ⇒ `ComponentLot` qua `LabelId` ⇒ kích hoạt HU |
| `ComponentFlow_Grid`, `vw_FVN_UiComponentPoLot`, `ComponentHU_*`, `Report_CurrentStock` | bỏ cột/nguồn `LabelHistory`, đọc QR từ HU |
| `LabelPrint_Request`, `LabelPrint_History*` | bỏ nhánh `ComponentLotLabelHistory`/`ProductionOrderLabel` |

## 5. Việc C# đi kèm

`ComponentLabelCatalog`, `ComponentTemLabelPrinter`, `ComponentDemandRepository` (in tem PO), `ComponentPackSplit`, `ProductionExecutionRepository`: gọi `PlanLabels` → `FvnLabelIssuer.Issue` → `IssueLabels`, in bằng mẫu `FVN_CARTON`. Gỡ mọi chỗ dựng/đọc `FVN1|<lô>|<STT>`.

## 6. Thứ tự thực hiện

1. Chạy 381 trên DB test; thử `PlanLabels` + `IssueLabels` với một PO đã `RELEASED` (xem mục 7).
2. 382: viết lại các module mục 4 từ định nghĩa thật rồi xóa mục 3.
3. C# mục 5 cùng đợt với 382.
4. Reset dữ liệu test, `usp_FVN_QrCutover_Readiness`, rồi `SetEnforcement(1)`.

## 7. Kiểm thử gợi ý cho 381 (trên DB test)

- PO `RELEASED` mới (chưa có ComponentLot): `PlanLabels` trả N tem; gọi lại ⇒ cùng LabelId.
- Gửi thiếu 1 QR ⇒ lỗi 66533; sửa số lượng trong QR ⇒ lỗi 66538; `IssueLabels` đúng ⇒ N HU `AWAITING_RECEIPT`, mỗi HU một `FVN_ComponentLot` có `LabelId`.
- Gọi `PlanLabels` lần hai sau khi phát hành ⇒ rỗng.
