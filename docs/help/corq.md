# MES · CORQ và PART theo đơn khách

## Mục đích

Quản lý request PART theo đơn khách, nhận LOT và issue PART → FG cho customer-order flow.

## Điều kiện trước khi thực hiện

Request đúng đơn/khách/Site và còn mở; người dùng có quyền thao tác; LOT và lượng có thể xác minh.

## Ảnh giao diện thật có chú thích

Chưa chụp: cần tài khoản và request/LOT test. Xem [trạng thái chụp](capture-status.md).

## Các bước thao tác

1. Tìm request theo đơn/khách.
2. Quét LOT để nhận PART, nhập lượng thực nhận và xác nhận.
3. Kiểm tra lượng BLOCKED/đã nhận và trạng thái request.
4. Tại màn issue, quét tem/LOT, kiểm lượng còn lại rồi xác nhận.
5. Đối chiếu chứng từ tiếp theo và tồn FG theo đúng kênh.

## Điều kiện xác nhận

Nhận không vượt lượng mở; issue không vượt lượng còn lại; Site/LOT/Qty và trạng thái chứng từ khớp, không retry trùng.

## Lỗi thường gặp và cách xử lý

LOT không thuộc đơn/khách, request đã đóng hoặc scan đã xử lý: dừng, kiểm trạng thái trước khi thử lại. Luồng CORQ theo đơn khách không cộng tồn vào WIP của lệnh sản xuất.
