# Audit Lô 2: Gộp/tách HU (FVN_PCTP)

## Tóm tắt
**CHƯA AUDIT ĐƯỢC.** Ba file đính kèm chỉ chứa danh sách đường dẫn (11 app, 15 SQL, 3 test), không có mã nguồn.
Chưa có kết luận nào về bug, đối chiếu SQL/App/Test hay patch. Đây **không** phải kết quả "pass".
Cần nội dung của 29 file trong danh sách, không cần file ngoài lô.

## Bảng
| Mã | File/Object | Mức độ | Vấn đề | Dòng/Bằng chứng | Fix ngắn |
|---|---|---|---|---|---|
| L2-00 | files_app.txt, files_sql.txt, files_test.txt | Chặn audit (chưa phải bug) | Thiếu mã nguồn của Lô 2 | Mỗi dòng chỉ là một đường dẫn | Gửi lo_2.zip |

## Đóng gói file (PowerShell, chạy ở thư mục gốc repo, đặt 3 file danh sách tại đó)
```powershell
Get-Content files_app.txt, files_sql.txt, files_test.txt |
  Where-Object { $_.Trim() } |
  ForEach-Object { $_.Trim().Replace('\','/') } |
  Set-Content lo2.lst -Encoding ascii
tar -a -cf lo_2.zip -T lo2.lst
```

## 3 ca UAT trên bản sao FVN_PCTP
Soạn theo yêu cầu nghiệp vụ, chưa đối chiếu với mã. Với mỗi ca, chụp HU, dòng lô, số lượng, QrPayload, trạng thái vật lý/hold và posting trước và sau thao tác.

1. **Gộp hai lô:** gộp một phần HU A và B, rồi thử xuất riêng HU/QR nguồn đã gộp. Kỳ vọng: phần đã gộp không xuất độc lập được, HU đích giữ đủ cả hai lô, tổng số lượng không đổi.
2. **Tách HU nhiều lô:** tách một phần, rồi thử xuất HU nguồn và HU con. Kỳ vọng: QrPayload giữ đúng quy tắc, từng lô bảo toàn số lượng, không HU nào xuất được quá phần còn lại của nó.
3. **Chặn sai luồng:** lần lượt thử gộp, tách, top-up với HU đang hold, HU đã CORQ issued và top-up nguyên thùng, qua cả UI lẫn gọi thẳng stored procedure. Kỳ vọng: các thao tác bị quy tắc cấm đều bị từ chối ở DB, dữ liệu không đổi.
