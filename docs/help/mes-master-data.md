# MES · Thiết lập Master và Map IFS

## Mục đích

Thiết lập các liên kết Site, Work Center, chuyền, ca/Gear, kho, Location và chính sách cần cho kế hoạch, sản xuất và kho.

## Điều kiện trước khi thực hiện

Có quyền chức năng phù hợp và Site trong phạm vi. Xác nhận dữ liệu IFS nguồn và trạng thái đồng bộ.

## Ảnh giao diện thật

![Cửa sổ Help của topic MES Master Data](assets/MES.MasterData.png)

Ảnh là cửa sổ Help thật của topic này. Ảnh form nghiệp vụ riêng cần đăng nhập/test data sẽ được capture theo menu sau.

## Các bước thao tác

1. Chọn Site.
2. Mở Trung tâm đồng bộ & Map IFS để tìm công đoạn còn thiếu.
3. Rà Site → Work Center/bộ phận → chuyền → ca/Gear → kho/Location/Area.
4. Chỉ sửa map qua form được cấp quyền; không ghi ngược IFS nếu form không hỗ trợ.
5. Refresh màn hình sử dụng master.

## Điều kiện xác nhận

Mã map cùng Site, không trùng và không còn mắt xích bắt buộc thiếu.

## Lỗi thường gặp & cách xử lý

Thiếu Site hoặc Work Center: kiểm tra scope và trạng thái đồng bộ IFS. Thiếu quyền: nhờ admin cấp đúng function; không sửa trực tiếp DB.
