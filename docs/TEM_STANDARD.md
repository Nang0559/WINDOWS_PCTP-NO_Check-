# Chuẩn tem FVN — trang điều hướng chính thức

> **Chỉ có một chuẩn tem dùng chung:** [FVN Universal Label Standard — QR Hybrid](architecture/UNIFIED_LABEL_STANDARD.md). FVN độc lập với PCTP; PCTP, MES, WMS, ERP và consumer được cấp quyền đều có thể sử dụng.

## Phân biệt chuẩn tem và dịch vụ phân giải

- **FVN** là contract QR/LabelId dùng chung, không phải format riêng của PCTP.
- **FVN Label Service** là dịch vụ API dùng chung, chịu trách nhiệm cấp phát/định danh và xác thực trạng thái tem hiện tại.
- **PCTP** là một ứng dụng consumer và có thể là nơi host service ở giai đoạn đầu; điều đó không biến FVN thành chuẩn phụ thuộc PCTP.
- Consumer có thể tự giải mã snapshot QR offline. Khi cần trạng thái hiện tại, lịch sử, vị trí hoặc command nghiệp vụ, consumer gọi FVN Label Service API.
- Consumer không truy cập trực tiếp database PCTP/service và không tự cấp LabelId hoặc tự thay đổi lifecycle.

## Quy định bắt buộc

- Chỉ phát hành và chấp nhận QR theo dạng `FVN|<Base64URL(JSON)>`, với `schema: "FVN"` và `version: 3` như tài liệu chuẩn.
- Không duy trì tương thích tem/QR PCTP cũ; không fallback parser, không phát hành grammar cũ, không chuyển đổi/mapping QR cũ.
- CARTON và PALLET dùng chung contract, phân biệt bằng LabelType. Linh kiện/WIP/FG được phân biệt bằng LabelCategory (`COMPONENT`/`WIP`/`FG`).
- LabelId toàn cục, bất biến, không tái sử dụng. ORIGINAL cấp ID mới; REPRINT giữ nguyên LabelId và payload.
- Một HU có một Site + PartNo và có thể chứa nhiều LOT qua các dòng content riêng; CARTON/PALLET multi-LOT được phép khi PackagingSpec/khách hàng cho phép.
- QR dùng `contents[]` để lưu từng LOT/Quantity/Uom; không dùng một `lotNo` đơn lẻ đại diện cho HU nhiều LOT.
- Pallet chứa carton; pack/unpack chỉ đổi quan hệ cha-con. Split/merge tuân theo lifecycle và lineage trong chuẩn.
- Inventory là ledger/balance theo Site + Location + LOT; tem/carton không phải nguồn tồn độc lập. Quantity trong HU phải đối soát riêng từng LOT.
- Mọi module phải dùng chung allocator, lifecycle, operation, packaging spec và print service thông qua FVN Label Service; không tạo logic định danh/lifecycle riêng.

## Tài liệu được phép dùng

1. **[UNIFIED_LABEL_STANDARD.md](architecture/UNIFIED_LABEL_STANDARD.md)** — nguồn chuẩn duy nhất về nghiệp vụ và contract tem/QR.
2. **[HANDLING_UNIT_LIFECYCLE.md](architecture/HANDLING_UNIT_LIFECYCLE.md)** — tài liệu triển khai lifecycle HU; chỉ bổ sung chi tiết kỹ thuật, không được tạo contract tem khác.

Không dùng tài liệu kế hoạch/đánh giá/cutover/prefix cũ làm căn cứ thiết kế hoặc code. Nếu phát hiện tài liệu khác mâu thuẫn, cập nhật hoặc xóa tài liệu đó; không tạo thêm biến thể chuẩn.
