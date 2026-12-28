# Rà mới Lô 4: N-xx và UAT

Mã N-xx độc lập với L4. Mức: P0 chặn luồng hoặc mất kiểm soát; P1 sai dữ liệu/lọt quy tắc; P2 đồng thời, lặp thao tác; P3 tách nhiệm vụ, định danh; P4 vận hành.
"Đọc mã" = kết luận từ file được cung cấp, chưa chạy SQL Server.

| Mã | Mức | Nội dung | Bằng chứng | Xử lý |
|---|---|---|---|---|
| N-01 | P0 | Trigger giữ thùng trên DB chỉ miễn khóa `-MERGE`: SPLIT của chính kế hoạch (và MERGE thử lại `-R…`) bị 65762, dù 365 đã ghi là đã áp | Đọc mã: file trigger xuất ra khác phần vá của 365 | 426 |
| N-02 | P0 | 425 bản 1: stub hàm trả 0, các batch không chung transaction. ALTER FUNCTION lỗi mà batch sau vẫn chạy thì four-eyes bị tắt, vẫn ghi 425 | Đọc mã 425 | 425 bản 2 |
| N-03 | P1 | Thùng kết quả 2..N của kế hoạch bị coi là rảnh | Đọc mã: view xuất ra thiếu điều kiện của 365 | 424 (giữ nguyên) |
| N-04 | P1 | `vw_FVN_LotPlanHeldHu` và trigger MaterialEvent có thể cũng bị ghi đè | Chưa xác minh, thiếu định nghĩa | precheck; 426 chỉ vá nếu cần |
| N-05 | P1 | Sau lượt đếm lại, ai cũng (kể cả người đếm đầu) sửa được số mà không phải đếm lại | Đọc mã 208/425 (`PrevPass>=2`) | 427 |
| N-06 | P2 | Khóa chống lặp bị cắt còn 180 (Create) / 150 (tìm lần thử); khóa chứa QR dài có thể trùng giữa hai thùng | Cắt chuỗi: đọc mã. Dạng khóa: cần code LotPlan | chưa sửa |
| N-07 | P2 | `ResolveAttemptKey` tự hủy bản nháp cùng khóa, không kiểm người lập; máy thứ hai có thể hủy nháp đang in tem | Đọc mã C# | chưa sửa, cần chốt quy tắc |
| N-08 | P2 | Policy `RequireFreeze=0`: tồn có thể đổi giữa kiểm drift và ghi sổ | Theo ghi chú trong proc | xem policy đang dùng |
| N-09 | P3 | Người đếm có quyền APPROVE bị chặn Reject nhưng vẫn Cancel được đợt SUBMITTED | Đọc mã 208; bản trên DB cần precheck | 427 |
| N-10 | P3 | Reopen xóa `SubmittedBy`; người nộp lần trước (không đếm) có thể duyệt | Đọc mã 208; cần proc Submit | chưa sửa |
| N-11 | P3 | `EmployeeCode` không có ràng buộc duy nhất trong 037; đổi mã cũ sang mới thì 425 không nhận ra | Đọc mã | precheck; lâu dài lưu UserId |
| N-12 | P4 | `ScriptSha256` trống ở các dòng đã xem, nên không phát hiện được script chạy lại/ghi đè | CSV | runner ghi hash |

## Thứ tự áp
424 → 425 → 426 → 427, bằng `sqlcmd -b -C`. Rollback theo thứ tự ngược. Trước đó chạy `00_PRECHECK_READONLY.sql`.

## UAT
Chỉ trên bản sao sạch. Các migration chỉ chạy khi tên DB là `FVN_PCTP`, nên restore bản sao lên **một instance khác**, giữ nguyên tên. Không chạy trên 192.168.200.14. Chụp bản gốc, restore lại trước mỗi ca.

| Ca | Phủ | Bước | Kỳ vọng |
|---|---|---|---|
| U-01 | N-01 | Trước 426: Finish kế hoạch cần tách. Sau 426: làm lại | Trước: 65762. Sau: thành công |
| U-02 | N-01 | Tách/ghép tay thùng đã quét của kế hoạch đang mở | 65762 |
| U-03 | N-01 | Kế hoạch cần ghép, làm hỏng lần đầu rồi thử lại (khóa `-R…`) | Thành công |
| U-04 | N-02 | Trên bản sao phụ, đổi tên `fn_FVN_Stocktake_ResolveActor` rồi chạy 425 | Lỗi 66253, không đối tượng nào đổi |
| U-05 | N-02 | Áp 425 bình thường; người đếm thử duyệt | 58453 |
| U-06 | N-03, N-04 | Kế hoạch ra >= 2 thùng; xem FreeHu và HeldHu; thử tách thùng 2 | Không có trong FreeHu, có trong HeldHu, tách bị 65762 |
| U-07 | N-05 | A đếm lệch vượt ngưỡng, B đếm lại, A sửa sang số khác cũng vượt ngưỡng, C duyệt | 58510 cho đến khi người khác A đếm xác nhận |
| U-08 | N-05 | B đếm lại, nhập lại đúng số đó | Không yêu cầu đếm thêm |
| U-09 | N-09 | A đếm rồi nộp; A (có APPROVE) Cancel; C Cancel | A: 58463. C: thành công |
| U-10 | N-11 | D chưa có EmployeeCode đếm; gán mã; D duyệt / Reject | 58453 / 58445 |
| U-11 | N-06 | Hai thùng QR dài, chung tiền tố > 180 ký tự, cùng kế hoạch | Hai chứng từ khác nhau |
| U-12 | N-07 | Hai máy lập cùng một thao tác | Ghi nhận máy nào bị hủy nháp |
| U-13 | N-10 | A nộp, C từ chối, mở lại, B nộp, A duyệt | Ghi nhận; kỳ vọng nên là bị chặn |
| U-14 | rollback | Rollback 427→424 rồi chạy precheck | Trùng kết quả precheck ban đầu |

## Phạm vi chưa rà
Code LotPlan (Finish), proc `HandlingUnitOperation_Post`, các proc 206, script 382. C# chỉ đọc các đoạn liên quan; chưa build, chưa chạy test.
