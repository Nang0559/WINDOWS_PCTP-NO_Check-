# Data Lifecycle — Giai đoạn 2: kết quả đo và việc cần làm tiếp

**Trạng thái:** ghi nhận kết quả nhận được ngày 2026-12-12. Không có migration chuyển dữ liệu nào được phép từ tài liệu này.
**Phạm vi giai đoạn 2:** đo tuổi dữ liệu, phân bố theo năm, tình trạng staging (xem `MES_DATA_LIFECYCLE_ARCHITECTURE.md`, mục 10–12).
**Nguồn:** kết quả `DataLifecycle_DataProfile.sql` chạy lúc 2026-12-12 16:08 UTC (SQL Server 13.0.1742.0 Standard, compatibility 130, chế độ READ_ONLY) và bảng số liệu ở mục 10 của tài liệu kiến trúc. Bản dán kết quả bị cắt giữa chừng nên các số bên dưới chỉ gồm phần đã nhận.

## 1. Số liệu đã nhận (không suy diễn)

| Đối tượng | Số liệu |
|---|---|
| `IFS.FVN_SyncBatch` | 25 dòng; bắt đầu 2026-11-18 06:50 → 2026-12-12 15:49 UTC; hoàn tất 2026-11-18 06:51 → 2026-12-12 15:51 UTC |
| `IFS.FVN_SyncStageRow` | 82.334 dòng; `StagedAtUtc` 2026-11-18 07:24 → 2026-12-12 15:51 UTC; không có dòng tương lai / trước năm 2000 |
| `MES.FVN_DeliverySession` | 49 dòng; `CreatedAtUtc` 2026-12-02 → 2026-12-11; 41 có `ClosedAtUtc` (2026-12-03 → 2026-12-08), 8 NULL |
| Bảng có 0 dòng | `dbo.FVN_InspectionLog`, `dbo.FVN_StockHistory`, `MES.FVN_DeliveryAllocation`, `MES.FVN_DeliveryScan` |
| Từ mục 10 tài liệu kiến trúc | 49 giao dịch tồn; 635 LOT (13 AVAILABLE, 622 BLOCKED); 14 dòng tồn (VN2W, 8 mã, 13 LOT, on-hand 58.110, reserved 0); 448 dòng session; 9 lỗi sync |

Nhận xét trực tiếp từ số liệu trên:
- Toàn bộ dữ liệu IFS và giao hàng trong phần đã nhận mới tồn tại dưới 1 tháng. Chưa có dữ liệu nào đủ tuổi để thử bất kỳ ngưỡng HOT/WARM/COLD nào, và "phân bố theo năm" chỉ có một năm (2026); cần phân bố theo tháng (phần A).
- `FVN_DeliveryScan` và `FVN_DeliveryAllocation` có 0 dòng trong khi có 49 phiên và 448 dòng phiên: phiên đã tạo nhưng luồng quét/cấp phát chưa được dùng trên database này. Số liệu giao hàng không đại diện cho tải thực.
- `dbo.FVN_StockHistory` có 0 dòng nên báo cáo đọc bảng này (`FormBaoCaoStockHistory`) không có dữ liệu trên database này.

## 2. Ước tính tăng trưởng staging (suy ra từ hai lần đo, KHÔNG phải dự báo)

- 82.334 dòng trong khoảng 25 ngày (2026-11-18 → 2026-12-12) ≈ 3.290 dòng/ngày.
- Audit trước ghi 78.328 dòng ≈ 301,89 MB ≈ 3,95 KB/dòng. Với tốc độ trên: ≈ 12,7 MB/ngày ≈ 4,5 GB/năm nếu không dọn và nhịp đồng bộ không đổi.
- Hai lần đo cùng ngày chênh 4.006 dòng; cần xác nhận kích thước mỗi batch và có phải mỗi batch nạp lại toàn bộ thực thể không (kết quả B5 của `DataLifecycle_StagingStatus.sql`).
- Chính sách dọn staging vẫn là việc của Gate B; chưa có thủ tục nào được viết để xóa. Staging không thuộc luồng archive nghiệp vụ MES (mục 5 tài liệu kiến trúc).

## 3. Các phần của giai đoạn 2 và patch tương ứng

| Phần | Việc | Patch | Chạy gì và gửi lại gì |
|---|---|---|---|
| A. Tuổi dữ liệu + phân bố theo năm/tháng | Nâng `DataLifecycle_DataProfile.sql`: bỏ cảnh báo NULL, thu hẹp cột mô tả, thêm bảng ứng viên mới (LOT, sản xuất, công đoạn, thùng/HU, tách/ghép, pallet, yêu cầu PART), thêm `AgeProfile` (0-7 / 8-30 / 31-90 / 91-365 / >365 ngày) và `MonthProfile` (24 tháng) | `p2a-profile-age-month.patch` | Chạy lại script; gửi `DateProfile`, `YearProfile`, `AgeProfile`, `MonthProfile` (dùng `sqlcmd -W`) |
| B. Tình trạng staging | `DataLifecycle_StagingStatus.sql` (mới, chỉ đọc): kích thước thật, payload, hàng theo trạng thái batch, tăng trưởng theo ngày, kích thước mỗi batch theo thực thể, ước tính GB/năm, batch chưa hoàn tất, thủ tục nào đã `DELETE`/`TRUNCATE` staging | `p2b-staging-status.patch` | Chạy; gửi toàn bộ result set (đặt `@MeasurePayloadBytes = 0` nếu muốn tránh đọc LOB) |
| C. Trạng thái LOT | `DataLifecycle_LotStatusReview.sql` (mới, chỉ đọc): tách 622 LOT BLOCKED thành "đăng ký chưa nhận" (tem PO đã in, `FVN_ComponentLot.ReceivedQty = 0`), "BLOCKED nhưng có tồn", "BLOCKED có sổ cái nhưng hết tồn", v.v. | `p2c-lot-status-review.patch` | Chạy; gửi C1–C4 |
| D. Phiên giao hàng | `DataLifecycle_DeliverySessionReview.sql` (mới, chỉ đọc): tách 8 phiên NULL `ClosedAtUtc` thành phiên đang hoạt động bình thường / quá hạn / phiên kết thúc thiếu giờ đóng, kèm số dòng, quét, cấp phát | `p2d-delivery-session-review.patch` | Chạy; gửi D1–D5 |

Bốn patch độc lập (A sửa một file hiện có; B, C, D chỉ thêm file mới), áp dụng theo thứ tự bất kỳ. Cả bốn đều chỉ đọc, tương thích SQL Server 2016, không đổi cấu trúc hay dữ liệu.

## 4. Vì sao phần C quan trọng

Theo migration 032, một LOT linh kiện được ghi vào `MES.FVN_MaterialLot` với `LotStatus = 'BLOCKED'` ngay khi tem PO được phát hành (`SourceReference = 'COMPONENT_PO:<ComponentLotId>'`), và chuyển `AVAILABLE` khi nhận hàng (migration 062/224/300). Vì vậy 622/635 LOT BLOCKED với chỉ 14 dòng tồn có thể chủ yếu là LOT đã đăng ký tem nhưng chưa nhận hàng, không phải lỗi chất lượng. Đây là giả thuyết từ code; script C kiểm chứng bằng dữ liệu. Kết quả quyết định cách lifecycle đối xử với nhóm LOT này (không thể coi BLOCKED = "hết hạn dùng" hay "đã khóa chất lượng").

## 5. Quyết định hiện hành (không đổi)

Giữ HOT-only cho dữ liệu nghiệp vụ MES. Không tạo database theo năm, không partition, không chuyển 8 phiên giao hàng chưa có `ClosedAtUtc`, không archive LOT chỉ dựa vào trạng thái BLOCKED, không xóa staging / lỗi sync. Gate A (kết quả đầy đủ `DataLifecycle_SchemaAudit.sql`) và Gate B (phê duyệt chính sách) vẫn chặn mọi DDL archive.
