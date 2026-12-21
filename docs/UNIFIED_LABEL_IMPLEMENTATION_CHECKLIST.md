# Kế hoạch hoàn thiện kiến trúc tem thống nhất — checklist triển khai

- Repo: `Nang0559/WINDOWS_PCTP-NO_Check-`
- Branch: `feature/unified-carton-lifecycle`
- Baseline đã kiểm tra: `2c2f08b5e6b51d56826f0f8b438ca0d4fb6fbdbd` (20/12/2026)
- Trạng thái: kế hoạch công việc theo hiện trạng source đã rà soát; **chưa phải xác nhận nghiệm thu**.
- Quy ước: giữ LabelId là danh tính tem; HandlingUnit (HU) là đơn vị đóng gói; QR v3 do C# `FvnLabelIssuer` phát hành; SQL cấp ID, xác thực và lưu; lifecycle/operation là nguồn trạng thái và lịch sử chuẩn.

## 0. Diff review và baseline

- [ ] Tạo Pull Request cho nhánh này khi có thay đổi cần review; hiện chưa có PR mở nên chưa có GitHub PR Diff Review nào được bật/submit.
- [ ] So sánh branch với nhánh đích đã thống nhất trước khi tạo PR.
- [ ] Chụp lại SHA branch, migration đã áp dụng trên DB và kết quả build/test trước khi sửa.
- [ ] Mỗi đợt thay đổi phải có diff review theo file: C#, SQL, tests, docs; không gộp thay đổi không liên quan.

## 1. Việc chủ hệ thống cần chuẩn bị/thực hiện

### 1.1 Trước khi triển khai SQL
- [ ] Xác nhận database đích là `FVN_PCTP` và cung cấp tên môi trường: DEV / TEST / PROD.
- [ ] Backup database và kiểm tra khả năng restore trước mọi migration có thay đổi/xóa đối tượng.
- [ ] Chạy `Ops/EXPORT_LIVE_DEFINITIONS_READONLY.sql` trên đúng DB, lưu toàn bộ kết quả định nghĩa procedure/view/function/type liên quan tem.
- [ ] Xuất danh sách migration đã ghi trong `MES.FVN_SchemaMigration`; không suy đoán trạng thái chỉ từ việc file tồn tại trong repo.
- [ ] Xác nhận 380 và 381 đã chạy thành công (đã được chủ dự án báo cáo); không chạy lại tùy tiện.
- [ ] Xác nhận riêng 382 và 383 đã/chưa chạy. Nếu đã chạy, lưu kết quả và không chạy lại trước khi kiểm tra idempotency/định nghĩa thực tế.
- [ ] Chuẩn bị PO thử nghiệm, part có PackSpec hợp lệ, lot/receipt test và mã actor thử nghiệm.

### 1.2 Kiểm thử nghiệp vụ người dùng
- [ ] PO mới: release → lập kế hoạch tem → phát hành → in.
- [ ] Chạy lại release/issue/print: không sinh LabelId/HU trùng.
- [ ] Nhận đủ một HU; xác nhận HU chuyển đúng trạng thái IN_STOCK.
- [ ] Nhận một phần: HU nguồn được xử lý đúng; HU nhận và HU phần còn lại có LabelId/QR v3 riêng.
- [ ] In lại: giữ nguyên LabelId và QR payload, không phát hành tem mới.
- [ ] Split/Merge carton/pallet; xác nhận nội dung, số lượng, lịch sử operation.
- [ ] Xuất giao hàng: scan, allocate, cancel/reverse; kiểm tra tồn khả dụng và không cấp phát trùng.
- [ ] Sản xuất: cấp phát/tiêu thụ linh kiện, đóng gói đầu ra, truy xuất genealogy từ LOT/HU.
- [ ] Kiểm tra QR bằng thiết bị scan thực tế và kiểm tra khả năng giải mã độc lập theo chuẩn, không cần truy vấn PCTP để hiểu payload.

## 2. P0 — Chốt hợp đồng kiến trúc và migration

### 2.1 Chuẩn QR và LabelId
- [ ] Đối chiếu `UNIFIED_LABEL_STANDARD.md`, `HANDLING_UNIT_LIFECYCLE.md` với implementation.
- [ ] Xác nhận payload v3 có đủ dữ liệu cần cho hệ thống ngoài; tách rõ dữ liệu tự mô tả trong QR và dữ liệu cần resolve ở server.
- [ ] Xác nhận quy tắc LabelCategory COMPONENT/WIP/FG và LabelType CARTON/PALLET; không tạo grammar/prefix legacy mới.
- [ ] Kiểm tra độ dài QR 850 xuyên suốt C#, SQL column, TVP, stored procedure, print model và scanner.
- [ ] Kiểm tra allocator idempotency: PlanKey trong SQL và idempotencyKey C# phải giống tuyệt đối, cùng Site/Category/Type trả cùng LabelId.
- [ ] Bổ sung test tương thích C# codec ↔ SQL validator cho payload hợp lệ, sai schema, sai LabelId, sai category/type/site/part/contents.

### 2.2 Migration audit
- [ ] Lập dependency matrix 374/376/378/380/381/382/383 và các migration liên quan.
- [ ] Xác minh precondition và thứ tự migration trên DB thật; không dựa vào thứ tự tên file đơn thuần.
- [ ] Kiểm tra 382 không xóa hoặc thay thế nhầm canonical view `MES.vw_FVN_FgLotRegister`.
- [ ] Rà soát 383: transaction, lock, rollback, retry, partial receipt và tương thích SQL Server 2016.
- [ ] Viết migration tiếp theo riêng cho phần chưa được 383 xử lý; không nhồi thêm thay đổi vào migration đã chạy.
- [ ] Với mọi đối tượng bị drop: chứng minh không còn dependency từ SQL module, C# consumer, report, job hoặc ops script.
- [ ] Cung cấp preflight, postflight, rollback và dữ liệu kiểm thử cho mỗi migration có destructive change.

## 3. P0 — C# phát hành và in tem PO

- [ ] Sửa `ComponentPoWorkflowActions.Run()`: tích hợp release → plan → `FvnLabelIssuer.Issue` → `IssueLabels` → print theo workflow thống nhất.
- [ ] Thiết kế trạng thái trung gian/retry/reconcile để PO không bị đánh dấu RELEASED nhưng bỏ dở phát hành tem mà không có cách khôi phục.
- [ ] Không gọi SQL plan sau khi PO chưa thỏa điều kiện release; đồng bộ đúng thứ tự với contract SQL 381/383.
- [ ] Sửa `ComponentPoLabelIssueService` và repository để truyền đúng PlanKey, LotIssueDate, ActorCode và TVP QR.
- [ ] Đảm bảo lỗi một QR trong batch không tạo một phần dữ liệu; retry trả lại kết quả an toàn.
- [ ] Chuyển `ComponentPoLabelPrint.cs` và các report/catalog liên quan khỏi `ComponentPO_LabelData`, `ComponentLabel_Reserve/Release`, log tem cũ.
- [ ] Print/reprint đọc dữ liệu từ LabelId/HU; reprint không gọi issuer.
- [ ] Kiểm tra UI PO: preview số tem, cảnh báo PackSpec, kết quả issue, in lại và trạng thái lỗi có thể retry.

## 4. P0 — C# nhận hàng linh kiện

- [ ] Truy vết `ComponentLabelQr`, receiving query/service/UI và repository.
- [ ] Chỉ resolve QR v3 theo LabelId; bỏ fallback tạo/đọc QR cũ.
- [ ] Nhận đủ: chuyển HU AWAITING_RECEIPT sang IN_STOCK và cập nhật receipt/ComponentLot trong cùng transaction theo contract SQL.
- [ ] Nhận một phần: tạo hai LabelId/QR mới đúng loại, đúng nội dung và idempotency key; gửi đủ ReceivedLabelId/ReceivedQr/RemainderLabelId/RemainderQr.
- [ ] Xử lý scan lặp, submit lặp, timeout sau commit, retry sau lỗi mạng.
- [ ] Đảm bảo QR/LabelId không bị thay đổi âm thầm khi sửa số lượng nhận.
- [ ] Thêm test nhận đủ, nhận thiếu, nhận thừa, nhận một phần, quét trùng, retry và rollback.

## 5. P0 — C# HU, split/merge, WIP/FG và delivery

- [ ] Rà soát `HandlingUnitLabelService`, `HandlingUnitOperationService`, `ComponentDemandRepository`, `ComponentPackSplit`.
- [ ] Chuyển consumer khỏi `FVN_ComponentLotCombine` / `FVN_FgLotCombine` và các procedure combine đã bị loại bỏ.
- [ ] Chuẩn hóa thao tác split/merge qua `HandlingUnitOperation` và lifecycle; kiểm tra cân bằng số lượng trước/sau.
- [ ] Rà soát `FgCartonService`, `FgManualCombineService`, `FgDeliveryHuPlan`, `FgDeliveryHuMergeService`, `DeliverySessionReadModelRepository`.
- [ ] Chuyển delivery scan/allocate/cancel sang HU/LabelId và transaction session; giữ contract đọc của UI nếu chưa thể đổi đồng thời.
- [ ] Rà soát `ProductionExecutionService`, `ProductionExecutionRepository`, `ProductionLabels/*`: đầu vào component, WIP, FG output và genealogy phải dùng LabelId/HU.
- [ ] Rà soát report, badge, query grid và read model để không còn đọc lịch sử tem cũ.

## 6. P0 — SQL modules chưa hoàn thiện

- [ ] Viết lại `MES.usp_FVN_Delivery_ScanAndAllocate` theo HU/LabelId.
- [ ] Viết lại `MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit` theo HandlingUnitContent và operation.
- [ ] Viết lại `MES.usp_FVN_ProductionOutput_PackageBuild` theo HU/LabelId.
- [ ] Rà soát `usp_FVN_Delivery_CancelSession` và các procedure liên quan để reverse đúng operation, không phụ thuộc combine tables.
- [ ] Rà soát `usp_FVN_LabelPrint_Request` và lịch sử in: chỉ nhận LabelId/HU hợp lệ, audit reprint rõ ràng.
- [ ] Rà soát `vw_FVN_FgCartonBalance`, `vw_FVN_HandlingUnitOperationHistory`, `usp_FVN_ComponentHU_ListIssueCandidates`.
- [ ] Giữ các view canonical còn consumer hợp lệ, đặc biệt `MES.vw_FVN_FgLotRegister`.
- [ ] Quét toàn bộ stored procedure/view/function/trigger/job để tìm tham chiếu bảng, function, procedure legacy trước khi drop.

## 7. P1 — Dọn C# QR cũ và catalog

Rà soát tối thiểu các file được ghi nhận trong worklist hiện tại:
- [ ] `Modules/NhapKho/ComponentReceiving/ComponentLabelQr.cs`
- [ ] `Modules/KhoLinhKien/ComponentPoLabelPrint.cs`
- [ ] `Modules/KhoLinhKien/ComponentPalletLabel.cs`
- [ ] `Modules/KhoLinhKien/FormKiemKeHangVeScan.cs` (nếu tên/path còn đúng trong branch)
- [ ] `Modules/MesPlanning/WarehouseVoucherRules.cs`
- [ ] `Modules/MesPlanning/ProductionExecutionService.cs`
- [ ] `Modules/GiaoHangKhach/Services/DeliveryScanRouter.cs`
- [ ] `Modules/GiaoHangKhach/Services/PhieuService.cs`
- [ ] `Shared/Labels/MergedTemLabel.cs`
- [ ] `Modules/MesPlanning/ComponentTemSplitCombineRules.cs`
- [ ] `Shared/QrKindRegistry.cs`

Điều kiện hoàn tất:
- [ ] Không còn phát hành QR legacy.
- [ ] Không còn fallback parser legacy trong luồng nghiệp vụ đang hoạt động.
- [ ] Nếu cần tương thích dữ liệu lịch sử, có adapter/migration đọc có giới hạn và có ngày kết thúc; không được phát hành format cũ.
- [ ] Quét source không còn các chuỗi/prefix legacy trong code thực thi, ngoại trừ test, migration lịch sử hoặc tài liệu giải thích có chú thích.

## 8. P0 — Test, build và nghiệm thu

- [ ] Unit tests cho codec, issuer, allocator, normalize, idempotency và QR length.
- [ ] Service tests cho PO release/issue/print, receiving full/partial, split/merge, delivery và production.
- [ ] SQL contract tests kiểm tra tên/kiểu tham số, TVP, result set và schema.
- [ ] SQL integration tests chạy trên DB test sạch và DB nâng cấp từ trạng thái hiện tại.
- [ ] Regression tests cho các luồng nhập kho, tồn kho, sản xuất, giao hàng và report.
- [ ] Build tất cả project PCTP liên quan; không chỉ project test.
- [ ] Chạy toàn bộ test suite và lưu log/commit SHA.
- [ ] Chạy preflight/postflight; xác nhận không còn dependency legacy và không có dữ liệu HU/LabelId mồ côi.
- [ ] Chỉ bật enforcement/cutover khi toàn bộ điều kiện readiness đạt; không bật trên PROD chỉ dựa trên unit test.

## 9. Thứ tự triển khai khuyến nghị

| Đợt | Phạm vi | Kết quả bắt buộc |
|---|---|---|
| A | Baseline, live SQL export, migration matrix | Biết chính xác DB đang ở version nào |
| B | Contract QR/LabelId/HU + test codec/allocator | Hợp đồng C# ↔ SQL thống nhất |
| C | PO release/issue/print | PO phát hành và in tem idempotent |
| D | Receiving full/partial | Nhận hàng theo HU an toàn |
| E | HU split/merge + component/WIP/FG | Thao tác đóng gói thống nhất |
| F | Delivery SQL + C# | Giao hàng không phụ thuộc combine cũ |
| G | Production SQL + C# | Đóng gói thành phẩm và genealogy |
| H | Xóa consumer legacy, cleanup SQL | Không còn dependency cũ |
| I | Integration/regression/cutover | Đủ điều kiện nghiệm thu |

Không triển khai đợt H trước khi các đợt C–G đã có test pass và dependency scan sạch.

## 10. Definition of Done

Chỉ đánh dấu hoàn thành toàn bộ khi:
1. Mọi tem mới được phát hành bởi `FvnLabelIssuer` và có LabelId duy nhất.
2. QR v3 tự mô tả đủ để hệ thống ngoài parse theo chuẩn; server resolve chỉ dùng khi cần dữ liệu giao dịch/trạng thái.
3. HU, content, lifecycle và operation là nguồn sự thật cho đóng gói và truy xuất.
4. PO, receiving, inventory, production, delivery, print/reprint chạy xuyên suốt.
5. Không còn module hoạt động phụ thuộc kiến trúc combine/tem cũ.
6. Migration nâng cấp được DB hiện tại an toàn, có backup, preflight, postflight, rollback.
7. Build, unit, SQL integration và regression đều có bằng chứng.
8. Tài liệu chuẩn, worklist, runbook và kết quả kiểm thử khớp với code thực tế.

## 11. Giới hạn trạng thái tại thời điểm lập checklist

- Đã có source migration 382/383 nhưng chưa xác nhận migration 382/383 đã chạy trên DB người dùng.
- Người dùng đã báo 380/381 chạy thành công; cần đối chiếu migration ledger khi triển khai.
- Source 383 tự ghi nhận chưa hoàn thiện Delivery_ScanAndAllocate, Delivery_ScanMultiLotHandlingUnit và ProductionOutput_PackageBuild.
- Chưa có bằng chứng build/test SQL Server integration trong lần rà soát này.
- Checklist này là kế hoạch triển khai và kiểm thử; các ô chỉ được đánh dấu sau khi có bằng chứng.


## 12. Cập nhật cutover PO linh kiện / PackagingSpec (migration 392)

Ngày cập nhật source: 21/12/2026. Đây là thay đổi mới hơn baseline ở đầu tài liệu.

- [ ] Chạy đối soát migration 384/385/387/388/391 trước khi triển khai 392; migration 392 fail-closed nếu thiếu bất kỳ dependency nào.
- [ ] Xác nhận tất cả quy cách COMPONENT đang active đã được backfill vào `MES.FVN_PackagingSpec`; migration 392 sẽ dừng nếu còn cấu hình active chưa chuyển.
- [ ] Chạy migration `392_MES_ComponentPoLabelsUseUnifiedPackagingSpec.sql` trên DEV/TEST trước.
- [ ] Từ migration 392, `usp_FVN_ComponentPoLine_LabelPlanCore` chỉ đọc `MES.FVN_PackagingSpec`; không fallback sang `MES.FVN_ComponentPackSpec`.
- [ ] `UnitsPerCarton` bắt buộc; `CartonsPerPallet` / `MaxCloseQty` NULL là hợp lệ và PO vẫn phát hành tem CARTON.
- [ ] QR snapshot của tem PO ghi `PackageSpecCode` và `PackageSpecVersion`.
- [ ] Nút quản lý quy cách PO mở `FormFvnPackagingSpec` (master chung COMPONENT/WIP/FG), không mở form cũ `FormComponentPackSpec`.
- [ ] Component PO label repository dùng `SQLPROVIDER.GetConfiguredConnection()` đồng nhất với issuer/repository khác.
- [ ] Test: có pallet spec / không có pallet spec; supplier-specific / generic; thiếu UnitsPerCarton; retry cùng PlanKey; in 16 tem/A4.
- [ ] Chưa đánh dấu hoàn tất cho đến khi build và SQL integration test chạy thành công trên DB test.


- [ ] **Chưa hoàn tất:** tạo HU PALLET bằng `FvnLabelIssuer` + `usp_FVN_HandlingUnit_Create`, sau đó liên kết HU CARTON qua `usp_FVN_HandlingUnit_Pack`; cần một service dùng chung cho COMPONENT/WIP/FG. Migration 392 hiện chỉ chuyển PO COMPONENT sang nguồn quy cách chung và phát hành tem CARTON; không tự tạo tem PALLET.

**Lưu ý:** 392 chưa được xác nhận chạy trên bất kỳ database nào. Không chạy trên PROD trước backup, ledger check và test migration trên bản restore.
