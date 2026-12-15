# Vòng đời tem HU linh kiện theo PO

## 1. Danh tính gốc

- Mỗi thùng dự kiến giao theo PO được cấp một ComponentLot.QrPayload trước khi giao.
- Khi PO chuyển sang RELEASED, hệ thống bảo đảm có một FVN_HandlingUnit mang đúng QR đó và lifecycle AWAITING_RECEIPT.
- Bộ tem ORIGINAL 16 tem/A4 được in để gửi nhà cung cấp. Không tạo QR mới khi in lại.
- HandlingUnitId + QrPayload là danh tính của HU; ComponentLotId là nguồn PO/LOT. Không dùng mã in, số lần in hoặc ReceiptNo làm danh tính HU.

## 2. Nhận đủ và nhận một phần

### Nhận đủ (FULL)

1. Kho quét QR gốc nhà cung cấp.
2. Receipt được ghi vào FVN_ComponentReceiptLine, tồn kho được ghi một lần vào FVN_InventoryTransaction, và HU được chuyển AWAITING_RECEIPT -> IN_STOCK.
3. Receipt allocation dùng SourceHandlingUnitId = ReceivedHandlingUnitId.
4. LabelPrintId trỏ tới bản in ORIGINAL/REPRINT gần nhất đã có trạng thái PRINTED của chính HU/QR đó.
5. Không tạo thêm yêu cầu in ORIGINAL ở thời điểm nhận hàng.

Nếu không có bằng chứng in tem nhà cung cấp đã thành công, transaction nhận hàng bị rollback. Không được coi một QR chưa phát hành là tem nhà cung cấp hợp lệ.

### Nhận một phần (PARTIAL)

1. Kho quét QR gốc nhà cung cấp.
2. HU gốc giữ nguyên QR, giữ phần số lượng còn lại và vẫn AWAITING_RECEIPT.
3. Phần đã nhận được tạo một HU nội bộ con với QR mới, lifecycle IN_STOCK, và yêu cầu in ORIGINAL cho HU con.
4. FVN_ComponentReceiptHandlingUnitAllocation ghi SourceHandlingUnitId -> ReceivedHandlingUnitId, số lượng nhận, số lượng còn trước/sau và SplitMode=PARTIAL.
5. Khi nhận phần cuối (FINAL), HU gốc chuyển IN_STOCK, dùng lại bản in tem nhà cung cấp đã xác nhận; không in ORIGINAL lần hai.

Vì vậy một QR nhà cung cấp vẫn định danh phần hàng còn chờ. HU con chỉ định danh phần hàng đã được tách ra để quản lý nội bộ.

## 3. Tách/ghép sau nhận

- Chỉ HU đã nhận mới được đưa vào thao tác split/merge.
- Split/Merge tạo HU đầu ra mới; HU nguồn chuyển RETIRED, không tái sử dụng QR nguồn.
- Read model đi theo các cạnh receipt-partial và operation source/output để truy ra toàn bộ descendants của QR gốc.
- Không được hiểu HU_SPLIT/HU_MERGE là một lần in lại. Mỗi HU đầu ra có QR riêng.

## 4. PO hủy hoặc đóng

- Khi PO chuyển CANCELLED hoặc CLOSED, các HU còn AWAITING_RECEIPT chuyển VOID qua usp_FVN_HandlingUnit_Transition, ghi VOIDED event với nguồn chứng từ PO.
- HU đã nhận và giao dịch tồn kho đã ghi sổ không bị thay đổi.
- Không cho tạo receipt mới hoặc sửa thông tin nhận trọng yếu sau trạng thái PO terminal.
- Không cho in/in lại QR của HU VOID, RETIRED, CONSUMED hoặc SHIPPED. HU HOLD vẫn có thể in tem nhận diện.

## 5. In lại

- In lại luôn giữ QrPayload, không tạo HU mới.
- ReprintReason lưu mã: DAMAGED, FADED, UNREADABLE, LOST, PRINT_ERROR, OTHER.
- PreviousLabelDisposition lưu mã xử lý tem cũ: REMOVED, DESTROYED, LOST, NOT_PRESENT.
- LEGACY_UNKNOWN chỉ được chọn khi bản in bị thay thế có LegacySourceType đã xác định. UI chỉ hiển thị lựa chọn này khi toàn bộ tem được chọn đều có nguồn legacy hợp lệ.
- Mỗi lần in có một record FVN_HandlingUnitLabelPrint; bản in được thay thế phải trỏ tới ReplacesLabelPrintId.

## 6. Tab 8 – Tra cứu vòng đời từng tem

Nút VÒNG ĐỜI TỪNG TEM HU mở hai vùng:

1. Sổ HU: QR hiện tại, QR gốc nhà cung cấp, QR cha, vai trò HU, mã hàng/LOT, số lượng hiện tại, lifecycle, lần in gần nhất, receipt, giao dịch kho, Slot và Location IFS.
2. Timeline: sự kiện lifecycle, ORIGINAL/REPRINT, receipt allocation, split/merge, giao dịch kho và bối cảnh trả/giao bù.

Chọn một HU sẽ lọc timeline theo toàn bộ lineage của QR nhà cung cấp. Bối cảnh trả/giao bù từ vw_FVN_ComponentSupplierReplacementLink là MaterialLot-level: view hiện có không phân bổ trực tiếp số lượng trả/giao bù cho từng HU. UI và timeline phải giữ rõ giới hạn này, không gán nhầm số lượng LOT thành số lượng HU.

Vị trí hiển thị trong sổ HU là **Slot nhận hàng ban đầu** lấy từ receipt line, không được coi là vị trí hiện tại sau các lần di chuyển tồn kho. Bảng HU lõi và operation line hiện chưa lưu SlotId đích theo từng HU cho mọi lần move; vì vậy không suy luận vị trí hiện tại từ số dư LOT chung. Muốn có current location chính xác cần một ledger chuyển vị trí gắn trực tiếp HandlingUnitId và InventoryTransactionId trong một phần triển khai riêng.

## 7. Migration

Theo thứ tự số migration sau các prerequisite hiện có:

- 327_MES_ComponentPoHuLifecycleAndReleaseTrigger.sql: cấp HU đúng thời điểm RELEASED và read model lineage.
- 328_MES_HuLabelLegacyDisposition.sql: đồng bộ constraint LEGACY_UNKNOWN với nguồn legacy.
- 329_MES_ComponentPoTerminalHuLifecycle.sql: void HU chưa nhận khi PO terminal và khóa receipt mới.
- 330_MES_HuTerminalLabelPrintGuard.sql: chặn in lại HU terminal.
- 331_MES_ComponentReceiptReuseSupplierHuPrint.sql: FULL/FINAL receipt dùng lại bản in nhà cung cấp; chỉ PARTIAL tạo tem ORIGINAL cho HU con.

Không chạy các migration này trên DB57 hoặc DB14 khi chưa có phê duyệt triển khai và kết quả kiểm thử SQL đầy đủ.

## 8. Xác nhận trước khi merge

- Build ứng dụng PCTP WinForms thật, không chỉ TestRunner.
- Chạy unit/regression và contract tests mới.
- Chạy migration chain tới 331 trên database disposable đã có đủ baseline/prerequisite objects.
- Kiểm thử FULL, PARTIAL, FINAL; in lại; PO CANCELLED/CLOSED; split/merge; receipt idempotency; và đối chiếu InventoryTransactionId.
- Xác nhận một FULL/FINAL receipt không tạo thêm ORIGINAL print; LabelPrintId allocation phải trỏ tới bản in nhà cung cấp đã PRINTED.
- Không hạ canonical stock guard để làm xanh CI; xử lý tăng tham chiếu FVN_SlotLot riêng.
