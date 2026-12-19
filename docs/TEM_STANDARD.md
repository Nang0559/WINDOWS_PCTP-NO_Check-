# Chuẩn tem QR PCTP — trang điều hướng

> **Tài liệu chuẩn duy nhất:** [PCTP Unified Label Standard — QR Hybrid](architecture/UNIFIED_LABEL_STANDARD.md).

Toàn bộ quy định có thẩm quyền về LabelId, QR Hybrid/FVN3, payload, tem CARTON/PALLET, quy cách đóng gói, quan hệ pallet-carton, split/merge, tồn kho, lifecycle, API, legacy compatibility, security và acceptance tests nằm trong tài liệu trên.

## Quyết định hiện hành

- PCTP sử dụng QR Hybrid: QR chứa snapshot cơ bản có thể đọc offline; API cung cấp trạng thái động và lịch sử.
- LabelId duy nhất toàn cục, bất biến; ORIGINAL cấp ID mới, REPRINT giữ nguyên ID và payload.
- CARTON và PALLET dùng chung schema/payload contract, phân biệt bằng LabelType.
- Mỗi HU hiện tại chỉ có một Site + PartNo + MaterialLotId. Không cho phép HU/pallet multi-LOT.
- Split/Merge tạo identity mới cho HU đầu ra; HU nguồn RETIRED. Pack/Unpack chỉ thay quan hệ cha-con và giữ LabelId carton.
- Tồn kho lấy từ inventory ledger/balance theo Site + Location + LOT; tem không phải nguồn tồn.
- `FVN3|` là canonical envelope được phê duyệt về kiến trúc, nhưng **chưa được coi là đã bật phát hành trên production**. Chỉ cutover sau khi parser, writer, printer, API và acceptance tests đạt.

## QR legacy cần tiếp tục tương thích

Các grammar cũ được mô tả và quy định chi tiết trong tài liệu chuẩn:

- `FVN1|`, `FVN|`, `FVNFG|`, `FVNWIP|`
- `FVN-HU:<GUID>`
- `FVN2|` (pallet / operation có grammar riêng)
- `FVNG|` (tham chiếu bản ghi ghép cũ; chỉ đọc)
- `GH-` (giá trị LOT, không phải prefix)
- Tem khách hàng theo cấu hình riêng

Không tự suy đoán hoặc chuyển đổi QR legacy khi chưa có mapping được xác minh.

## Tài liệu trạng thái triển khai

`docs/QR_PREFIX_CUTOVER_STATUS.md` chỉ ghi tình trạng code/migration/cutover và blocker; không được dùng để định nghĩa một chuẩn tem khác. `docs/architecture/HANDLING_UNIT_LIFECYCLE.md` mô tả lifecycle HU và phải tuân thủ các invariant trong tài liệu chuẩn.
