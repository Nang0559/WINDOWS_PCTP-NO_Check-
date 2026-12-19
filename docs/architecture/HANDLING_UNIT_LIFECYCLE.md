# Handling Unit: vòng đời, tách/ghép, nhận diện (Giai đoạn 1)

## Phạm vi và nguyên tắc bất biến

Giai đoạn 1 sử dụng một mô hình HU thống nhất cho thành phẩm và linh kiện.

- Một HU có đúng một QR định danh, một Site, một PartNo và một MaterialLotId.
- Một LOT có thể được chia thành nhiều HU; mỗi HU có số lượng độc lập và QR riêng.
- Không trộn nhiều LOT vào cùng một HU. Quy tắc này áp dụng cho cả SPLIT và MERGE, không có ngoại lệ theo loại chứng từ.
- Nếu một nhu cầu cần số lượng từ nhiều LOT, hệ thống phân bổ nhiều HU (mỗi HU thuộc một LOT) vào cùng chứng từ/phiếu xử lý. Không tạo một HU đa LOT để gom số lượng.
- FIFO được thực hiện trên LOT/HU theo thứ tự nhập kho; khi cần tách một phần HU, phải tạo HU mới trước. Không sửa giảm số lượng trực tiếp trên HU nguồn.
- In lại tem giữ nguyên HU ID và QR; chỉ tạo lịch sử/yêu cầu in REPRINT. Tem rách, mờ hoặc hỏng không phải lý do cấp định danh HU mới.

## Định danh và số lượng

- `MaterialLot` là định danh LOT nội bộ; `InventoryBalance` là nguồn số lượng tồn chuẩn.
- `FVN_HandlingUnitContent` mô tả nội dung của HU và phải tuân thủ duy nhất một dòng nội dung cho mỗi HU trong phạm vi mô hình Giai đoạn 1.
- Ràng buộc `UQ_FVN_HandlingUnitContent_OneLot` và trigger bảo vệ một LOT/HU phải được giữ. Không thêm `MULTILOT_ENABLED`, không gỡ unique constraint và không cho phép trigger ngoại lệ SPLIT/MERGE.
- Khi cần chuyển số lượng giữa các HU, phải ghi nhận chứng từ và sự kiện bất biến; không cập nhật trực tiếp để né quy trình.

## Vòng đời

Trạng thái vật lý (`OPEN/SEALED/SHIPPED/VOID`) tách biệt với trạng thái nghiệp vụ trong `FVN_HandlingUnitLifecycle`.

- Mọi chuyển trạng thái nghiệp vụ đi qua `usp_FVN_HandlingUnit_Transition` và ma trận `FVN_HandlingUnitLifecycleTransition`; sự kiện lịch sử không bị xóa hoặc ghi đè.
- `RETIRED`, `CONSUMED`, `SHIPPED`, `HOLD` và `VOID` là các trạng thái nghiệp vụ khác nhau. Không diễn giải `HandlingUnitStatus='VOID'` như bằng chứng duy nhất rằng HU đã bị hủy.
- Báo cáo và nghiệp vụ mới phải đọc `LifecycleState` để phân biệt HU đã thay thế, đã tiêu thụ, đang giữ, đã giao hoặc bị hủy. Trạng thái vật lý chỉ phục vụ tương thích/kỹ thuật.
- Tách/ghép (nếu được phép theo nghiệp vụ) phải chuyển toàn bộ số lượng LOT của HU nguồn sang HU đầu ra mới, cùng PartNo và MaterialLotId; HU nguồn được đánh dấu `RETIRED`. Không tái sử dụng QR.
- Hủy chứng từ chỉ được phép khi chứng từ còn ở trạng thái DRAFT và chưa phát sinh bút toán/sự kiện không thể đảo ngược. Hoàn tác nghiệp vụ đã ghi sổ phải dùng sự kiện đảo có liên kết, không xóa lịch sử.

## Chứng từ

Chứng từ chuẩn là `FVN_HandlingUnitOperation(+Line)`; ghi sổ qua `usp_FVN_HandlingUnitOperation_Post`.

Các thao tác Create/AddLine/Cancel/Post phải có kiểm tra trạng thái, Site, PartNo, MaterialLotId, số lượng và quyền. Một chứng từ MERGE chỉ được nhận các HU có cùng Site, PartNo và MaterialLotId. Một chứng từ SPLIT chỉ được tạo các HU đầu ra mang cùng Site, PartNo và MaterialLotId với HU nguồn.

Các luồng legacy (bao gồm 226/233/290) phải bị chặn sau khi cổng Giai đoạn 1 chuyển ACTIVE; không được để chế độ WARN tiếp tục cho phép ghi biến đổi HU cũ. Việc chuyển PhaseStatus sang ACTIVE và LEGACY_HU_TRANSFORM_MODE sang BLOCK phải diễn ra nguyên tử trong cùng giao dịch kích hoạt. Nếu thiếu precondition hoặc còn lỗi phân loại HU, kích hoạt phải rollback toàn bộ.

## HU cũ và phân loại

- HU không có bằng chứng khách quan phải giữ `LEGACY_UNCLASSIFIED`; không tự gán trạng thái vận hành.
- Phân loại tự động chỉ dựa trên bằng chứng khách quan, có thể truy nguyên. Các trường hợp cần quyết định nghiệp vụ phải có danh sách HU, bằng chứng, người duyệt và thời điểm duyệt.
- Không xóa QR, nội dung HU, lịch sử in, lịch sử lifecycle hoặc nguồn dữ liệu legacy trong quá trình backfill.
- Backfill tem linh kiện cũ phải là luồng riêng, có tính idempotent và đối chiếu được nguồn tem cũ với HU đích. Không gọi helper tạo HU cho receipt mới nếu helper đó từ chối receipt đã có HU; không bypass kiểm tra này bằng cách sửa trạng thái receipt.

## Điều kiện nghiệm thu Giai đoạn 1

1. Mỗi HU có đúng một PartNo và một MaterialLotId; không có HU đa LOT.
2. Mỗi HU có lifecycle row; các trạng thái legacy chưa đủ bằng chứng được giữ nguyên là `LEGACY_UNCLASSIFIED`.
3. Tạo, thêm dòng, hủy DRAFT và ghi sổ chứng từ có kiểm soát; QR HU được cấp duy nhất và không tái sử dụng.
4. In ORIGINAL và REPRINT bảo toàn QR, ghi lịch sử; backfill tem cũ đối chiếu được và chạy lặp an toàn.
5. Xác nhận giao hàng có cả chế độ cho phép partial và chế độ chặt; chế độ chặt không được bỏ qua preflight.
6. Cổng kích hoạt Phase 1 thực sự được các đường ghi legacy tôn trọng; ACTIVE và BLOCK được cập nhật nguyên tử.
7. Rollback 294/295/296/299/300 hiện là fail-closed: không thực hiện DDL/DML vì repo không lưu snapshot đầy đủ các procedure trước migration. Chỉ restore từ backup đã xác minh hoặc dùng forward-fix; không đoán trạng thái cũ.
8. Chuỗi migration hiện có 293–300 (repo chưa có migration 301) phải được chạy trên bản sao DB57 theo PRECHECK → APPLY → POSTCHECK; kết quả SQL Server thực tế và danh sách HU cần duyệt được lưu làm bằng chứng.

## Nội dung hoãn sau Giai đoạn 1

- HU chứa nhiều LOT: không nằm trong Giai đoạn 1 và không tự động mở ở Giai đoạn 3. Chỉ xem xét lại nếu có yêu cầu nghiệp vụ mới, thiết kế dữ liệu riêng, rà soát toàn bộ reader/writer và bộ kiểm thử tích hợp.
- Màn hình điều hành tách/ghép thủ công cần sử dụng tồn HU/FIFO MES và chứng từ chuẩn; không khôi phục đường ghép legacy.
- Hoàn tất chuyển đổi mọi reader/writer legacy và báo cáo trạng thái vật lý sang lifecycle là công việc tiếp theo, không phải lý do để nới invariant một LOT/HU.

## Giai đoạn 4 – phần 1: tách tem linh kiện qua chứng từ HU chung

- `HandlingUnitOperationService` (C#) là cổng duy nhất tới `usp_FVN_HandlingUnitOperation_Create/AddLine/CreateOutput/Post/Cancel`.
- Màn "Tách tem linh kiện" (`FormTachTemLinhKien`) không còn gọi `usp_FVN_ComponentHU_SplitMulti` (233, bị khóa khi Giai đoạn 1 ACTIVE). Luồng: lập DRAFT (nguồn + N thùng mới, mỗi thùng có QR `FVN-HU:` mới và yêu cầu in ORIGINAL) → in tem mới → ghi sổ. Không in xong thì hủy DRAFT, thùng gốc giữ nguyên. Ghi sổ mới đưa tem gốc sang RETIRED.
- Chỉ tách thùng `IN_STOCK`, tách toàn bộ số lượng thùng (tổng các phần = SL thùng). Thử lại cùng khóa idempotency không tạo thùng thứ hai và không in lại tem đã PRINTED.
- Phần 2: màn xuất linh kiện (`FormXuatLinhKienSanXuat`) tách theo số lượng xuất và ghép thùng cùng LOT cũng đi qua `DraftSplit`/`DraftMerge`; `ComponentTemLabelPrinter.PrintAndPostDraft` in tem mới rồi ghi sổ, không in xong thì hủy chứng từ. Khi tách để xuất, phần xuất và phần còn lại đều là thùng mới.
- Ghép khác LOT (tem `FVNG|`) bị trigger 298 chặn khi `LEGACY_HU_TRANSFORM_MODE=BLOCK` và Giai đoạn 1 chưa cho HU nhiều LOT: cần quyết định nghiệp vụ riêng, chưa triển khai.
- Giao hàng và tiêu hao: khóa vòng đời nằm ở SQL (trigger 300), thùng RETIRED có trạng thái vật lý VOID nên không vào luồng quét giao.

## Chuẩn tem và định danh thống nhất

Quy định có thẩm quyền về LabelId, QR Hybrid/FVN3, payload, tem CARTON/PALLET, API, legacy QR, print, split/merge và acceptance tests được quản lý tập trung tại:

- `docs/architecture/UNIFIED_LABEL_STANDARD.md`

Tài liệu lifecycle này chỉ quy định vòng đời HU và chứng từ. Mọi nội dung liên quan định dạng QR/LabelId phải tuân thủ tài liệu chuẩn trên; không tạo thêm payload, prefix hoặc quy tắc tem riêng trong module.
