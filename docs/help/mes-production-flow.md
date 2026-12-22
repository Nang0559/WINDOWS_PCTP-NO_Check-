# MES Control Tower · Dòng chảy sản xuất

## Mục đích

Theo dõi tiến độ plan → cấp linh kiện → lệnh → thực tế → hoàn thành theo Site, ngày và stage.

## Điều kiện trước khi thực hiện

Có quyền `MES.PRODUCTION_FLOW/VIEW` và Site/department scope phù hợp. FIRM, issue và execution cần quyền riêng.

## Ảnh giao diện thật có chú thích

Chưa chụp: cần đăng nhập DB test. Xem [trạng thái chụp](capture-status.md); không dùng ảnh giả.

## Các bước thao tác

1. Chọn Site và khoảng ngày; dùng 5 thẻ stage để lọc grid.
2. Plan chưa FIRM nằm ở `01 Kế hoạch`. Mở `KẾ HOẠCH`; người có quyền validate/approve xác nhận FIRM.
3. Làm mới. Khi Demand đã sinh, dòng chuyển sang `02 Cấp linh kiện`; rà thiếu/đủ rồi đi theo luồng request/review/issue.
4. Sau khi đủ linh kiện, sang tạo lệnh/LOT và điều hành công đoạn.
5. Kiểm tra `05 Hoàn thành` sau khi workflow kết thúc.

## Điều kiện xác nhận

KPI và grid cùng Site/ngày/scope; plan chưa FIRM không bị đếm nhầm ở stage cấp linh kiện; Control Tower không ghi nghiệp vụ.

## Lỗi thường gặp và cách xử lý

- Grid rỗng: kiểm tra ngày, Site scope và bỏ `Chỉ việc của tôi`.
- Không có Demand: xác nhận plan FIRM và refresh.
- Nút bị khóa: kiểm tra quyền và điều kiện stage; không sửa trạng thái trực tiếp trong DB.
