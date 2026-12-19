# Chuẩn tem PCTP — trang điều hướng chính thức

> **Chỉ có một hướng triển khai:** [PCTP Unified Label Standard — QR Hybrid](architecture/UNIFIED_LABEL_STANDARD.md).

## Quy định bắt buộc

- Chỉ phát hành và chấp nhận QR theo envelope `FVN3|` và schema/version được định nghĩa trong tài liệu chuẩn.
- Không duy trì tương thích tem/QR PCTP cũ; không fallback parser, không phát hành grammar cũ, không chuyển đổi/mapping QR cũ.
- CARTON và PALLET dùng chung contract, phân biệt bằng LabelType.
- LabelId toàn cục, bất biến, không tái sử dụng. ORIGINAL cấp ID mới; REPRINT giữ nguyên LabelId và payload.
- Một HU chỉ chứa một Site + PartNo + MaterialLotId. Không multi-LOT HU/pallet.
- Pallet chứa carton; pack/unpack chỉ đổi quan hệ cha-con. Split/merge tuân theo lifecycle và lineage trong chuẩn.
- Inventory là ledger/balance theo Site + Location + LOT; tem/carton không phải nguồn tồn độc lập.
- Mọi module phải dùng chung allocator, lifecycle, operation, packaging spec và print service.

## Tài liệu được phép dùng

1. **[UNIFIED_LABEL_STANDARD.md](architecture/UNIFIED_LABEL_STANDARD.md)** — nguồn chuẩn duy nhất về nghiệp vụ và contract tem/QR.
2. **[HANDLING_UNIT_LIFECYCLE.md](architecture/HANDLING_UNIT_LIFECYCLE.md)** — tài liệu triển khai lifecycle HU; chỉ bổ sung chi tiết kỹ thuật, không được tạo contract tem khác.

Không dùng tài liệu kế hoạch/đánh giá/cutover/prefix cũ làm căn cứ thiết kế hoặc code. Nếu phát hiện tài liệu khác mâu thuẫn, cập nhật hoặc xóa tài liệu đó; không tạo thêm biến thể chuẩn.
