# Cấu hình hệ thống và công cụ dùng chung

## Mục đích

Quản trị tài khoản, menu/chứng từ, nguồn dữ liệu, LOT, FIFO, tem HU và vòng đời dữ liệu theo quyền.

## Điều kiện trước khi thực hiện

Có quyền admin tương ứng. Thay đổi EDIT/APPROVE được service và SQL kiểm tra lại.

## Ảnh giao diện thật

![Cửa sổ Help của topic cấu hình hệ thống](assets/System.Configuration.png)

Ảnh là cửa sổ Help thật của topic này; màn hình quản trị nghiệp vụ cần data/account riêng sẽ được capture riêng.

## Các bước thao tác

1. Mở đúng công cụ.
2. Kiểm tra Site/phạm vi, phiên bản và trạng thái publish.
3. Lưu qua form/service được cung cấp.
4. Refresh hoặc đăng nhập lại theo hướng dẫn.
5. Kiểm tra trạng thái và audit.

## Điều kiện xác nhận

Thay đổi có quyền/audit phù hợp và không làm thay đổi định danh QR/LabelId hay số lượng tồn.

## Lỗi thường gặp & cách xử lý

Nút bị khóa: kiểm tra role/function/Site. Layout chưa hiện: kiểm tra publish state rồi refresh. Không sửa DB trực tiếp.
