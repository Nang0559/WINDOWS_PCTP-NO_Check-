# Lô 4 — trạng thái (đợt 2). Repo: nhánh ai/auto-fix-review @ eee1400c (khớp 29/29 file lo_4.zip)

## Rút lại migration 411 của đợt 1
KHÔNG áp `411_MES_LotPlanHoldOwnSplitMergeKeys.sql` / `411_ROLLBACK.sql` đã gửi trước:
số 411 đã dùng (`411_MES_CorqIssuedHuSplitMergeGuard.sql`) và 365 đã vá đúng hai trigger đó.
Nếu đã lỡ chạy trên bản sao: restore snapshot.

## Mức DB đã export (BRAVO)
Trigger khớp đúng 359; view khớp 358/382, không có `FVN_LotPlanResult`. Kiểm:

    SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration
    WHERE MigrationVersion IN('363','365','382','410','411','423') ORDER BY 1;

- Chưa có 365: áp theo đúng chuỗi repo trên bản sao (365 cần 363; app cũng chặn Finish khi thiếu 365).
- Đã ghi 365 mà trigger vẫn so `<>...-MERGE`: 358/359 đã bị chạy lại sau 365; 365 sẽ tự bỏ qua. Báo lại trước khi sửa.
- Repo có số trùng (335, 412, 413): runner phải theo tên file, không chỉ theo số.

## Trạng thái
| Mục | Trạng thái |
|---|---|
| P0 L4-01, L4-02 | CHƯA làm: thiếu mô tả lỗi |
| P1 thùng kết quả 2..N | Migration 424 (382 làm mất điều kiện của 365) |
| P1 trigger chặn SPLIT/MERGE (65762) | Đã có trong 365; không cần code mới |
| P3 so chuỗi ActorCode (nghi thuộc L4-09) | Migration 425 |
| Cursor ghi sổ từng dòng | Giữ nguyên: một transaction, chưa có bằng chứng lỗi/chậm |
| P2, P4, các mục P3 còn lại | CHƯA làm: thiếu mô tả lỗi |
| UAT-1 | Chưa có bằng chứng (không có kịch bản, không có log) |
| UAT-2, UAT-3 | Chưa chạy sau patch |

Cả 424 và 425 CHƯA chạy trên SQL Server.

Chưa kiểm: `HandlingUnitOperationService` cắt khóa còn 180 ký tự; khóa `LOTPLAN-<id>-SPLIT-<QR>` với QR dài
có thể bị trùng giữa hai thùng.

## Chạy UAT (bản sao FVN_PCTP sạch, không chạy trên 192.168.200.14)
- [ ] Restore bản sao, áp chuỗi migration đến 423, rồi 424, 425. Chụp snapshot gốc; mỗi ca restore lại.

UAT-1: [ ] cần kịch bản baseline.

UAT-2:
- [ ] Kế hoạch cần tách + ghép: Finish không báo 65762/65763.
- [ ] Tách/ghép tay thùng đã quét của kế hoạch đang mở: 65762.
- [ ] Kế hoạch ra >= 2 thùng kết quả: thùng thứ 2 không có trong `vw_FVN_LotPlanFreeHu`.

UAT-3 (tài khoản A, B, C):
- [ ] A đếm lệch vượt ngưỡng rồi đếm lại: 58511. B đếm lại: thành công.
- [ ] A, B duyệt: bị từ chối. C duyệt: thành công.
- [ ] D chưa có EmployeeCode đếm; gán EmployeeCode cho D; D duyệt: 58453. D từ chối đợt: cũng bị chặn.
