# MES · Sản lượng OK, tem và nhập kho FG

## Mục đích

Tách Qty OK, NG và WIP còn lại; đóng gói thành carton/pallet và nhận FG.

## Điều kiện trước khi thực hiện

Production Lot hợp lệ, Site/LOT rõ ràng; Qty OK đã chốt; có quyền output/package/receipt. WIP label là tùy chọn.

## Ảnh giao diện thật có chú thích

Chưa chụp: cần fixture output/package trên DB test. Xem [trạng thái chụp](capture-status.md).

## Các bước thao tác

1. Chốt Qty OK và nhập NG riêng; phần OK chưa phân bổ vẫn là WIP.
2. Đóng carton trong giới hạn Qty OK; có thể ghép carton/lẻ theo rule hiện hành.
3. Đóng pallet từ carton nếu luồng yêu cầu; đối chiếu WO, Part, LOT và Qty.
4. In tem HU v3 và giữ nguyên QR/LabelId gốc.
5. Nhận vào slot FG đúng một lần.

## Điều kiện xác nhận

Tổng thùng không vượt Qty OK; receipt POSTED một lần; WIP giảm/FG tăng theo cùng Site và LOT, không cộng allocated Qty lần nữa.

## Lỗi thường gặp và cách xử lý

Vượt OK, tem thiếu WO/LOT hoặc receipt đã ghi: dừng, kiểm tra package/receipt trước khi retry. Không sửa QR hay LabelId.
