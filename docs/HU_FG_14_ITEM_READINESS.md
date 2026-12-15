# Thành phẩm HU nhiều LOT: trạng thái 14 hạng mục và thứ tự kích hoạt

Ba mức trạng thái, không gộp:
- **Code**: chức năng / điều kiện đã có trong mã nguồn.
- **Migration**: có SQL triển khai quy tắc.
- **DB**: đã chạy và kiểm tra trên cơ sở dữ liệu thực tế. Mức này chỉ đạt khi `Diagnostics/HuFg14ItemReadiness_READONLY.sql` cho `DbResult = DB_CHECKS_OK` **và** ca thao tác tương ứng (cột "Ca thử") đã chạy đạt. Hiện chưa hạng mục nào ở mức DB.

| # | Hạng mục | Code | Migration | DB | Kiểm tra bằng | Ca thử | Việc còn lại |
|---|---|---|---|---|---|---|---|
| 1 | Kích hoạt Giai đoạn 1 | có | 300 | chưa | script mục 1 + `HandlingUnitPhase1ActivationReadiness.sql` | - | Xử lý HU chưa phân loại, phiếu DRAFT/OPEN, yêu cầu in dở, lỗi 60081-60099 |
| 2 | Reader nhiều LOT | - | 308, 313, 316 | chưa | script mục 2 | - | Chấm từng reader `MULTILOT_READY`/`NOT_USED` với Evidence là kết quả thử trên bản sao DB (14 dòng FG còn REVIEW theo mục 316) |
| 3 | Bật `ALLOW_FG` | có | 313 | chưa | script mục 3 | - | Chỉ sau mục 1 và 2; không dùng `ALLOW` thay `ALLOW_FG` |
| 4 | Hàng có thùng HU | có (màn hình) | - | chưa | script mục 4 (số tham khảo) | - | Gắn HU và lifecycle cho tồn cũ; hàng NO_TRACK / không theo HU là hợp lệ nên số này chỉ để xem |
| 5 | Một LOT / HU | có | 297, 308 | chưa | script mục 5 | - | Giữ khi cờ `BLOCK`; HU nhiều LOT chỉ xuất hiện sau `ALLOW_FG` |
| 6 | Tách thùng nhiều LOT | có (`DraftSplitByLot` / `DraftSplit`) | API HU chung 293-303; 314/315 chỉ là FIFO giao hàng và guard nguồn | chưa | thao tác | T1-T4 | Thử tích hợp: tách, in tem, ghi sổ |
| 7 | Quét QR thùng | có | - | chưa | thao tác | G1-G2 | Hai HU nguyên khác LOT: số lượng và trạng thái sau quét |
| 8 | Chọn số lượng ghép | có | - | chưa | thao tác | G3-G4 | Quy cách `MinCloseQty`, số nhỏ hơn quy cách, phần còn lại |
| 9 | FIFO | một phần | 314 (thứ tự LOT), 317 (cổng giao 61710) | chưa | script mục 9 (số mã EnforceFifo) | G8 | Màn ghép chỉ cảnh báo; chặn nằm ở giao hàng; chạy thử thực tế |
| 10 | Kiểm cờ trước khi lập chứng từ | có | - | chưa | thao tác | G5 | Nút theo cờ và vai trò |
| 11 | In tem mới trước khi ghi sổ | có | guard 59954 | chưa | script mục 11 | G6 | Chưa PRINTED thì bị 59954; in xong ghi sổ đạt |
| 12 | Ghi sổ và RETIRED nguồn | có | 299, 302 | chưa | script mục 12 | G7 | Ghi sổ lại sau lỗi, khóa lặp, lifecycle khớp tồn kho |
| 13 | Phiếu ghép kiểu cũ (305) | có (nút hủy → `usp_FVN_FgLotCombine_Void`, 290) | 290, 305 | chưa | script mục 13 | - | Dọn phiếu OPEN còn tồn |
| 14 | Chặn phiếu cũ khi cutover | có | 300 (60086) | chưa | script mục 14 | - | Xác nhận không còn phiếu OPEN trên DB |

Ghi chú mục 6: chức năng tách nhiều LOT không đến từ migration 314. Form và dịch vụ dùng bộ API HU chung (`usp_FVN_HandlingUnitOperation_*`, 293-303); 314 chỉ đặt thứ tự FIFO khi chọn và phân bổ LOT trong giao hàng, 315 là guard LOT nguồn khi ghép.

## Ca thử thao tác (chạy trên bản sao DB, ghi kết quả vào Evidence)
- **T1** Tách HU 2 LOT thành 2 HU (mỗi LOT một HU): in tem, ghi sổ; nguồn RETIRED, 2 HU mới IN_STOCK, tồn kho không đổi.
- **T2** Tách HU một LOT (`DraftSplit`): cùng kết quả như T1.
- **T3** Gọi lại ghi sổ cùng idempotency key sau lỗi giữa chừng: không ghi đôi.
- **T4** Tách khi HU đang HOLD / RESERVED hoặc đã RETIRED: bị từ chối.
- **G1** Ghép hai HU nguyên khác LOT, cùng mã hàng: ra một HU hai LOT, tem nguồn RETIRED.
- **G2** Ghép HU khác mã hàng, hoặc quét lại HU nhiều LOT: bị từ chối.
- **G3** Số lượng theo quy cách (`MinCloseQty`).
- **G4** Bỏ tick, nhập số nhỏ hơn quy cách: phần còn lại đúng.
- **G5** Cờ `BLOCK`: nút GHÉP & IN TEM bị khóa, xem trước vẫn chạy; đổi cờ sau khi mở màn hình thì bấm nút vẫn bị chặn; kiểm theo từng vai trò.
- **G6** In lỗi / chưa PRINTED: ghi sổ bị 59954; in lại rồi ghi sổ đạt.
- **G7** Ghi sổ lại sau lỗi; hai người cùng ghi sổ một chứng từ: một người thắng, không ghi đôi.
- **G8** Giao HU nhiều LOT khi còn LOT cũ hơn của mã `EnforceFifo=1`: bị 61710.

## Thứ tự kích hoạt (thống nhất)
Hai cổng quyết định thứ tự: `Phase1Activate` (300) đòi dữ liệu sạch; `SetMultiLotMode('ALLOW_FG')` (313) đòi Phase 1 ACTIVE **và** mọi reader FG là `MULTILOT_READY`/`NOT_USED`.

1. Làm sạch dữ liệu HU cũ: lifecycle, `LEGACY_UNCLASSIFIED`, DRAFT/OPEN, tem in dở. Đạt khi script mục 1 không còn BLOCKER.
2. Kích hoạt Giai đoạn 1 (300). Việc này đồng thời đặt `LEGACY_HU_TRANSFORM_MODE = BLOCK`. DB thật chỉ làm bước này sau khi WP5/WP6/WP7 đạt trên bản sao.
3. Thử và chấm reader FG (313, 316) bằng Evidence là kết quả ca thử ở trên.
4. Bật `ALLOW_FG`. Chỉ HU nhiều LOT của thành phẩm; không tự mở cho linh kiện.
5. Thử FIFO và luồng giao (314, 315, 317) trên luồng quét / giao thực tế.

Điểm cần bạn duyệt: để có HU nhiều LOT phục vụ bước 3, cổng của `SetMultiLotMode` chưa cho bật (reader chưa READY). Trên **bản sao DB** có thể đặt `MULTILOT_HU_MODE` trực tiếp trong `MES.FVN_HandlingUnitFeatureFlag` để thử; trên DB thật chỉ dùng `SetMultiLotMode`. Đây là đề xuất của tôi, chưa kiểm chứng trên SQL Server.
