# PCTP AI · Cài đặt và Assistant

## Mục đích

Quản lý model, kết nối SQL/mã nguồn, tài liệu kiến thức và dùng Assistant có kiểm soát.

## Điều kiện trước khi thực hiện

Chỉ admin mở trang cài đặt. Không đưa secret, token hoặc dữ liệu nhạy cảm vào prompt, tài liệu hay log.

## Ảnh giao diện thật

![Cửa sổ Help của topic PCTP AI](assets/PCTP.AI.png)

Ảnh là cửa sổ Help thật của topic; form AI cần cấu hình riêng sẽ được capture sau khi có quyền và fixture.

## Các bước thao tác

1. Cấu hình model/kết nối qua secret store được phê duyệt.
2. Chọn nguồn kiến thức đã duyệt.
3. Kiểm tra guard hands-off, timeout, retry và fallback.
4. Xác minh trích dẫn; chỉ dùng SQL read-only đã kiểm tra.

## Điều kiện xác nhận

Câu trả lời có nguồn, không bịa mã/SQL và không lộ secret/log.

## Lỗi thường gặp & cách xử lý

Model timeout hoặc thiếu nguồn: dùng fallback read-only, giới hạn retry và ghi mã lỗi không nhạy cảm. Đối chiếu source/test trước khi tin kết quả.
