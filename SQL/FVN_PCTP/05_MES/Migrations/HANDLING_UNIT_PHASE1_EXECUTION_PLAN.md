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
- Xác nhận giao hàng có thể ghi nhiều dòng phân bổ theo từng vị trí; lifecycle chỉ chuyển `SHIPPED` khi dòng cuối cùng của scan đã POSTED và tổng phân bổ bằng đủ số lượng HU.
- Không cho cập nhật/xóa trực tiếp chứng từ SPLIT/MERGE để đi vòng API POST/CANCEL; header chứng từ bất biến và chỉ API giao dịch mới được đổi trạng thái.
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
- Hoàn thiện receipt split: khi nhận một phần, HU nguồn giữ QR tem nhà cung cấp và số lượng chưa nhận ở AWAITING_RECEIPT; lượng đã nhận được cấp HU/QR FVN-HU mới, vào IN_STOCK.
- Mỗi ComponentReceiptLine được gắn ReceivedHandlingUnitId và audit append-only; receipt một phần tạo yêu cầu in COMPONENT_CARTON ORIGINAL.
- ComponentReceivingRepository trả ReceivedHandlingUnitId, QR, lifecycle và ReceivedLabelPrintId; ComponentReceivingService lấy version từ LabelLayoutStore.
- Gắn lifecycle với nhận linh kiện, nhận FG, issue/replacement issue, consume, NG return, disposition và delivery.
- Migration 300 thay thế `MES.usp_FVN_Delivery_Confirm` để cho phép xác nhận các dòng phân bổ theo từng vị trí trong một transaction; trigger không chuyển HU sang `SHIPPED` trước khi dòng cuối của scan được POSTED.
- Bổ sung `vw_FVN_HandlingUnitInventoryReconciliation` theo `SiteCode + PartNo + MaterialLotId`.
- Bổ sung `vw_FVN_HandlingUnitPhase1Readiness` và `usp_FVN_HandlingUnit_Phase1Activate`.
- Activation kiểm tra HU `FVN-HU:` đang hoạt động phải có bản in mới nhất `PRINTED`; nếu lần in/reprint mới nhất `FAILED`/`CANCELLED` hoặc còn `REQUESTED`, phải xử lý trước cutover.
- Activation gate kiểm tra lifecycle chưa phân loại, chứng từ DRAFT, yêu cầu in đang chờ, tem `FVN-HU:` mới nhất chưa `PRINTED`, chứng từ cũ OPEN, receipt thiếu mapping/audit HU, HU nguồn chờ nhận không khớp số lượng còn lại, receipt một phần chưa in tem, receipt FG lệch số lượng, WIP/NG một phần, delivery chưa SHIPPED và giao hàng POSTED thiếu số lượng HU.

## Giới hạn còn phải hoàn thiện trước khi tuyên bố Giai đoạn 1 hoàn tất

**Dữ liệu lịch sử nhận nhiều đợt cần đối soát.** Migration 300 chỉ tự ánh xạ các receipt lịch sử có đúng một dòng, đã nhận đủ và số lượng HU khớp chính xác. Các receipt lịch sử nhiều dòng/nhận một phần không được tự ghép vào cùng một HU; chúng vẫn hiện trong postcheck và chặn activation cho đến khi được tách, gắn mapping và audit bằng quy trình có kiểm soát.

Luồng mới đã hỗ trợ receipt một phần: HU nguồn giữ QR tem gốc và phần chưa nhận; mỗi lượng nhận tạo HU/QR riêng và yêu cầu in tem ORIGINAL. Form kiểm kê hàng về in tem ngay sau receipt; nếu in lỗi/hủy, thao tác quét lại cùng QR dùng lại idempotency key để xử lý đúng receipt cũ. Có màn hình In lại tem HU theo QR trong tab Kho linh kiện để reprint sau khi đóng form; lịch sử ORIGINAL/REPRINT vẫn được giữ. Activation chỉ cho phép khi có ít nhất một lần in thành công (PrintStatus=PRINTED) cho HU. Vẫn cần end-to-end test trên SQL Server 2016 và máy in thực tế; contract tests không thay thế kiểm thử tại nhà máy.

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
10. Kiểm tra mapping/audit receipt, HU nguồn AWAITING_RECEIPT và yêu cầu in tem partial; mọi dòng lịch sử nhiều đợt chưa được ánh xạ phải xử lý thủ công.
11. Sau khi migration 300 đã mở rộng vw_FVN_HandlingUnitLegacyEvidence, chạy MES.usp_FVN_HandlingUnit_ReclassifyLegacy với @ApplyCertain=1; các dòng NEEDS_REVIEW phải được đối soát thủ công.
12. Chỉ gọi MES.usp_FVN_HandlingUnit_Phase1Activate khi readiness view không còn blocker và mọi tem partial đã in thành công.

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
