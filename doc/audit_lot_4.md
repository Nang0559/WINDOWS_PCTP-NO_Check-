# Audit lô 4: Nhập kho, xuất linh kiện/WIP, kiểm kê (FVN_PCTP)

## Tóm tắt
- **CHƯA AUDIT.** 3 file upload chỉ chứa danh sách đường dẫn (12 App, 14 SQL, 3 Test), không có mã nguồn.
- Chưa có phát hiện nào. Điều này **không** có nghĩa lô 4 đạt.
- Cần gửi nội dung 29 file để đối chiếu SQL <-> App <-> Test và đề xuất patch.

## Bảng phát hiện
| Mã | File/Object | Mức độ | Vấn đề | Dòng/Bằng chứng | Fix ngắn |
|---|---|---|---|---|---|
| (trống) | | | Chưa đọc được mã nguồn | | |

## Điểm cần kiểm tra (suy từ tên file, chưa phải lỗi)
- Danh sách test không có file nào mang tên LotPlanHold (358-359) hay 321/360/397/410. Cần mở 3 test để biết thực sự phủ gì.

## Đóng gói mã nguồn (PowerShell, chạy tại gốc repo, đặt 3 file .txt ở đó)
```powershell
$files = Get-Content files_app.txt, files_sql.txt, files_test.txt -Encoding UTF8 |
    Where-Object { $_.Trim() }
foreach ($f in $files) {
    $dst = Join-Path lo_4 $f
    New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
    Copy-Item -LiteralPath $f -Destination $dst
}
Compress-Archive -Path lo_4\* -DestinationPath lo_4.zip -Force
```

## 3 ca UAT trên bản sao FVN_PCTP
Đây là ca nghiệp vụ chung, chưa dựa trên code. Câu SQL cụ thể sẽ viết sau khi đọc schema.

1. **Nhận trùng pallet/HU (248, 252, 333):** hai phiên cùng nhận một pallet. Kỳ vọng: chỉ một phiên thành công, tồn đích tăng đúng một lần, WIP giảm tương ứng, không có phiếu dở dang.
2. **Giữ lot rồi xuất (358, 359):** giữ một phần lot plan, thử xuất HU đang giữ, sau đó nhả giữ. Kỳ vọng: HU đang giữ bị chặn; SL giữ + SL khả dụng + SL đã xuất khớp SL lot trước và sau.
3. **Kiểm kê chen giao dịch (204-206):** chốt snapshot, xuất một HU, rồi duyệt và post điều chỉnh hai lần. Kỳ vọng: giao dịch xuất không bị tính thành chênh lệch thêm lần nữa; lần post thứ hai không tạo thêm điều chỉnh.
