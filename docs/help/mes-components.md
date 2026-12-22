# MES · Linh kiện PART và cấp phát

## Mục đích

Rà BOM/Demand, review request và đối chiếu issue PART → WIP theo Site, Part, LOT và HU.

## Điều kiện trước khi thực hiện

Plan IFS đã FIRM; người dùng có quyền xem demand/request và quyền issue tương ứng. Plan MANUAL không được dùng common request/review/issue.

## Ảnh giao diện thật có chú thích

Chưa chụp: cần login và dữ liệu Demand/LOT test. Xem [trạng thái chụp](capture-status.md).

## Các bước thao tác

1. Chọn dòng plan, kiểm tra BOM/version và Demand.
2. Rà required, issued, outstanding và phân loại PART/WIP.
3. Review/chuyển request qua màn đúng quyền.
4. Kho chọn LOT/HU theo FIFO và xác nhận issue.
5. Đối chiếu phiếu và tồn sau issue.

## Điều kiện xác nhận

PART giảm và WIP tăng đúng một lần; Site, Part và LOT khớp; không issue vượt thiếu hoặc vào nhầm Site.

## Lỗi thường gặp và cách xử lý

Plan chưa FIRM thì quay lại `01 Kế hoạch`. Nếu thiếu LOT/tồn hoặc request đã xử lý, dừng retry và kiểm tra ledger/trạng thái.
