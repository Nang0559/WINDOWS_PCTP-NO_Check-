# Checklist E2E - console linh kiện NG (chạy trên FVN_PCTP_QA)

## Triển khai
1. Backup DB, chạy migration 448, triển khai app cùng lúc (app cũ sẽ lỗi ở SCRAP vì thiếu @IdempotencyKey).
2. Build solution, chạy PCTP.QC.Tests (ComponentNgFlowTests, SupplierReplacementContractTests).

## Layout / mã phiếu
- [ ] 100% / 125% / 150% DPI, 1366x768, thu nhỏ cửa sổ: không mất nút; xuất hiện thanh cuộn.
- [ ] Ô mã phiếu không gõ được. Tạo phiếu: mã NGyyyyMMdd-xxxxx. Tạo lại khi phiếu còn rỗng: trả đúng phiếu đó.
- [ ] Phiếu gắn đúng ProductionOrderId / ProductionLotId. Mở từ màn Xử lý hàng lỗi: giữ mã của khung.

## Nhóm 1 (WIP -> PART quarantine)
- [ ] Quét QR v3 dài (nhiều LOT / >120 ký tự) và nhập mã tem: resolve đúng, tự điền slot WIP, số lượng.
- [ ] Thùng đã tiêu hao một phần / không ở WIP: nút khóa, có lý do.
- [ ] Bấm đúp: chỉ 1 dòng, 1 InventoryTransaction. HU chuyển HOLD.

## Nhóm 2 (scrap genealogy)
- [ ] Chỉ hiện lần tiêu hao đúng lệnh/LOT, còn số lượng > 0.
- [ ] SL > còn lại bị chặn ở UI và SP (59834); event lệnh khác bị SP chặn (70022).
- [ ] Gọi SP hai lần cùng key: 1 dòng. Không phát sinh tồn kho.

## Nhóm 3 (disposition)
- [ ] Chưa chọn dòng / dòng đã xử lý: nút khóa. RELEASE bắt buộc slot PART.
- [ ] RETURN_SUPPLIER / SCRAP / RELEASE: đúng movement, đúng lifecycle HU.
- [ ] Đã có yêu cầu giao bù: RELEASE bị chặn (70023).

## Nhóm 4 (giao bù)
- [ ] Tạo yêu cầu từ phiếu; sau đó không thêm được dòng NG vào phiếu (70020).
- [ ] Quét thùng sai part / lớn hơn số thiếu / không còn nguyên ở PART: nút khóa, có lý do.
- [ ] Cấp đủ -> ISSUED; phát lại cùng key không ghi thêm; ĐÓNG YÊU CẦU cập nhật net demand.
- [ ] User chỉ có MES.COMPONENT_ISSUE: dùng được mục 4.

## Rollback
- [ ] Thử Rollback/448_ROLLBACK.sql trên QA.
