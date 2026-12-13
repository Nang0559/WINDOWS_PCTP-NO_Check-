# Handling Unit – kế hoạch hoàn tất Giai đoạn 1

## Trạng thái đã được xác nhận từ database

- Migration 296 đã được ghi nhận trong `MES.FVN_SchemaMigration`.
- Kết quả `297_PRECHECK_READONLY.sql` do người vận hành cung cấp:
  - Không có HU chứa nhiều PartNo.
  - Không có HU thiếu lifecycle row.
  - Có 40 HU `AWAITING_RECEIPT` và 16 HU `LEGACY_UNCLASSIFIED`.
  - `UQ_FVN_HandlingUnitContent_OneLot` đang `PRESENT`.
  - Có nhiều module đọc `FVN_HandlingUnitContent`; chưa thể bật multi-LOT/HU an toàn.

## Quy tắc Giai đoạn 1 được khóa trong mã

- Một HU chứa đúng một `PartNo` và một `MaterialLotId`.
- Giữ nguyên unique constraint `UQ_FVN_HandlingUnitContent_OneLot`; migration 297 không được gỡ constraint này.
- Tách/gộp dùng HU/QR mới, giữ nguyên lịch sử QR cũ; HU nguồn được `RETIRED`.
- HU mới có lifecycle `CREATED` ngay khi insert.
- HU bị thiếu lifecycle trong khoảng giữa migration 297 và 300 được backfill thành `LEGACY_UNCLASSIFIED` kèm event audit.
- Xuất vào WIP, tiêu hao và NG return phải xử lý trọn HU; trường hợp một phần phải tách trước.
- NG return đưa cùng HU vào `HOLD`; disposition `RELEASE` phục hồi chính HU/QR đó về `IN_STOCK`; `SCRAP` hoặc `RETURN_SUPPLIER` chuyển HU sang `VOID`.
- Giao hàng POSTED chuyển lifecycle sang `SHIPPED`.
- In tem đầu ra được tạo cùng API phát hành HU; hủy chứng từ DRAFT sẽ VOID HU đầu ra và hủy yêu cầu in còn `REQUESTED`.
- Hỗ trợ nhiều LOT trong một HU được hoãn sang giai đoạn sau, sau khi toàn bộ reader được nâng cấp.

## Thay đổi mã nguồn

### Migration 297

- Giữ nguyên unique một LOT/HU.
- Trigger `tr_FVN_HUContent_Guard` chặn mọi HU có hơn một dòng content.
- Vẫn giữ transition matrix, immutable operation/line sau POST/CANCEL và quy tắc RETIRED.

### Migration 300

- Bổ sung API chứng từ:
  - `MES.usp_FVN_HandlingUnitOperation_Create`
  - `MES.usp_FVN_HandlingUnitOperation_AddLine`
  - `MES.usp_FVN_HandlingUnitOperation_CreateOutput`
  - `MES.usp_FVN_HandlingUnitOperation_Cancel`
- `CreateOutput` phát hành QR `FVN-HU:` và yêu cầu `LabelTemplateCode` + `LabelTemplateVersion`; đồng thời tạo yêu cầu in `ORIGINAL`.
- Cập nhật helper nhận tem linh kiện để ghi lifecycle sau khi content được đồng bộ.
- `ComponentReceivingRepository` trả thêm `ReceivedHandlingUnitId` và `ReceivedHandlingUnitQr` sau khi ghi nhận phiếu nhận.
- Gắn lifecycle với nhận linh kiện, nhận FG, issue/replacement issue, consume, NG return, disposition và delivery.
- Bổ sung `vw_FVN_HandlingUnitInventoryReconciliation` theo `SiteCode + PartNo + MaterialLotId`.
- Bổ sung `vw_FVN_HandlingUnitPhase1Readiness` và `usp_FVN_HandlingUnit_Phase1Activate`.
- Activation gate kiểm tra lifecycle chưa phân loại, chứng từ DRAFT, yêu cầu in đang chờ, chứng từ cũ OPEN, receipt không ánh xạ HU, receipt FG lệch số lượng, WIP/NG một phần, delivery chưa SHIPPED và receipt linh kiện nhiều đợt.

## Giới hạn còn phải hoàn thiện trước khi tuyên bố Giai đoạn 1 hoàn tất

**Luồng nhận linh kiện một phần chưa có API split receipt-HU hoàn chỉnh.** Migration 300 hiện chặn receipt một phần mới (`60051`) và chặn activation nếu còn LOT nhận nhiều đợt hoặc nhận một phần (`60088`). Đây là chốt an toàn, không phải giải pháp nghiệp vụ cuối cùng. Cần hoàn thiện luồng tạo HU/QR riêng cho lượng đã nhận, giữ HU nguồn cho phần chưa nhận, gắn từng `ComponentReceiptLine` với HU nhận thực tế và đưa yêu cầu in tem mới vào workflow.

Ngoài ra, các form WinForms cần được nối với API Create/AddLine/CreateOutput/Cancel và luồng in tem; contract tests chưa thay thế được kiểm thử end-to-end trên SQL Server 2016.

## Trình tự triển khai và kiểm tra

1. `297_PRECHECK_READONLY.sql` đã được chạy; kết quả hiện tại phù hợp với invariant một LOT/HU.
2. Chạy migration `297_MES_HandlingUnitMultiLotAndLifecycleRules.sql`.
3. Chạy `298_PRECHECK_READONLY.sql`; gửi kết quả để rà soát trước khi chạy migration 298.
4. Chạy migration 298.
5. Chạy `299_PRECHECK_READONLY.sql`; gửi kết quả để rà soát trước khi chạy migration 299.
6. Chạy migration 299.
7. Chạy `300_PRECHECK_READONLY.sql`; rà soát các receipt thiếu HU, receipt nhiều đợt, FG receipt lệch số lượng, WIP/NG một phần và delivery chưa SHIPPED.
8. Chỉ sau khi precheck đạt yêu cầu mới chạy migration 300.
9. Chạy `300_POSTCHECK_READONLY.sql`; xử lý mọi dòng sai lệch.
10. Sau khi migration 300 đã mở rộng `vw_FVN_HandlingUnitLegacyEvidence`, chạy `MES.usp_FVN_HandlingUnit_ReclassifyLegacy` với `@ApplyCertain=1`; các dòng `NEEDS_REVIEW` phải được đối soát thủ công.
11. Chỉ gọi `MES.usp_FVN_HandlingUnit_Phase1Activate` khi readiness view không còn blocker và luồng receipt-split đã hoàn tất.

Ví dụ chạy phân loại tự động sau khi đã xem `300_POSTCHECK_READONLY.sql`:

```sql
DECLARE @Assignments MES.FVN_HandlingUnitStateAssignment;
EXEC MES.usp_FVN_HandlingUnit_ReclassifyLegacy
    @ActorCode=N'<ma_nguoi_thao_tac>',
    @ApplyCertain=1,
    @Assignments=@Assignments;

SELECT *
FROM MES.vw_FVN_HandlingUnitLegacyEvidence
ORDER BY Confidence,HandlingUnitId;
```

Các dòng `NEEDS_REVIEW` không được tự gán. Người có thẩm quyền phải thêm từng HU vào `@Assignments` với `ToState`, `ApprovedBy` và `EvidenceNote` dựa trên chứng từ thực tế.

Khi mọi blocker đã bằng 0:

```sql
EXEC MES.usp_FVN_HandlingUnit_Phase1Activate
    @ActorCode=N'<ma_nguoi_thao_tac>',
    @Notes=N'Giai đoạn 1 đã được đối soát và nghiệm thu';
```


## Kiểm thử

- QC contract tests kiểm tra SQL API, lifecycle triggers, guards, reconciliation, activation gate và rollback guard.
- CI chưa phải bằng chứng database đã chạy thành công trên SQL Server 2016 của nhà máy.
- Không chạy rollback sau khi đã có M300 lifecycle event hoặc Phase 1 đã ACTIVE.
