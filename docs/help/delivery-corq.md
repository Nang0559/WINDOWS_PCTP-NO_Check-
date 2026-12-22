# Giao hàng khách / CORQ

## Mục đích

Đối chiếu phiếu giao, request/issue CORQ, LOT và lượng xuất kho theo Site.

## Điều kiện trước khi thực hiện

Chứng từ khách đúng Site/ngày; có quyền giao hàng; tồn FG và LOT đủ; biết kênh legacy có thể chỉ liên kết LOT/location.

## Ảnh giao diện thật có chú thích

Chưa chụp: cần chứng từ và tồn FG test. Xem [trạng thái chụp](capture-status.md).

## Các bước thao tác

1. Mở đúng chứng từ/kênh giao và kiểm customer, Site, Part, LOT, Qty.
2. Nếu dùng CORQ, đối chiếu request và issue line.
3. Quét HU/pallet nếu kênh hỗ trợ; giữ liên kết chứng từ hiển thị.
4. Xác nhận giao một lần rồi đối chiếu trạng thái/phiếu/FG balance.

## Điều kiện xác nhận

Site + LOT + Qty + HU/Pallet (nếu có) + chứng từ khớp; đã giao không bị cộng vào tồn lần nữa.

## Lỗi thường gặp và cách xử lý

Lệch Site/LOT, vượt tồn hoặc chứng từ đã post: dừng trước khi retry. Kênh legacy thiếu HU FK cần đối soát tay theo LOT/location; không tự ép pallet bắt buộc.
