# Bàn giao Linh kiện PART

- Nhánh: `ai/auto-fix-review`. Trạng thái trước file bàn giao: sạch; không có DLL tracked. Artifact `bin`/`obj` không được dọn khỏi máy, đang bị `.gitignore` loại khỏi Git.
- Đã hoàn tất: chuẩn hóa Tab 0–4; sửa truy vấn `MaterialLotId`; đồng bộ `FvnGridLocalizer`; sửa `IssuedQty`/PO trên tem HU; chuyển `Kiểm tra QR / JSON tem HU FVN v3` sang `Cấu hình hệ thống > Công cụ MES dùng chung`, giữ `menuFvnHuQrInspector` và `REPORT.COMPONENT_TRACEABILITY`; có script reset DEV.
- Hands-off: không sửa migration 386–394; không chạm KhoCore/ReceiptComplete; giữ `@PalletQr`/`PalletQr` và `UQ_FVN_HandlingUnit_Qr`.
- Còn lại: kiểm chứng `FVN_PackagingSpec` cho WIP/FG; cấu hình danh sách mẫu tem HU v3; chạy `SQL/FVN_PCTP/05_MES/FVN_PCTP_RESET_COMPONENT_DEV.sql` sau khi điền đúng `@@SERVERNAME` vào `@ConfirmServer` và đặt `@NoTransactionAfterUtc`; bắt đầu rà Sản xuất MES theo luồng BOM → Kế hoạch SX → yêu cầu linh kiện → xuất kho/HU, rồi dọn tài liệu/SQL/code cũ sai.
- Build gần nhất: `PCTP\bin-menu-qr-check\` thành công, 0 lỗi. Trước build chuẩn, đóng `PCTP.exe` để tránh khóa DLL/apphost.

## Chốt thay đổi

Đã chạy `git diff --check`. Chỉ đưa file bàn giao vào commit khi danh sách `git status --short` không có artifact/rác. Lệnh commit gọn:

```powershell
git add HANDOVER_COMPONENT_MES.md
git commit -m "docs(mes): add component handover"
```

## MES production / delivery review update

- User reports migrations 403 then 402 completed on DB test. No production deployment is asserted.
- Review now records ADL-01…ADL-07. Migration 404 was added after identifying a gap on changing an IFS plan line with common request/review rows to MANUAL. Take a verified backup, inspect the DB test 402/403 ledger/schema, then apply 404 after 402 with the batch-aware runner and verify its ledger/trigger. Do not change migration 337.
- Production and delivery source tests were updated, but QC test execution is blocked before compile by restricted NuGet access (NU1301). See `MES_PRODUCTION_PART_REVIEW.md` and `CHANGELOG_AI.md` for build and UAT status.
