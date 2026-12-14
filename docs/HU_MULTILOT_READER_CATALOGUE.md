# Danh mục nơi đọc nội dung HU và an toàn khi một HU có nhiều LOT (WP1)

Căn cứ: quét các định nghĩa mới nhất trong `SQL/FVN_PCTP/05_MES/Migrations` (41 đối tượng tham chiếu `FVN_HandlingUnitContent`) và đọc
trực tiếp những thủ tục nguy hiểm nhất. **Định nghĩa trên DB có thể khác file** vì 196, 226, 232, 236, 237 vá một số thủ tục tại chỗ bằng
`OBJECT_DEFINITION`. Vì vậy migration 307 sửa trên định nghĩa đang chạy chứ không sao chép lại thân thủ tục. Đối chiếu bằng DB thật:
`Diagnostics/HandlingUnitContent_ReaderWriterInventory_READONLY.sql` (đã có trong repo) và `Diagnostics/MultiLotHuReaderAudit.sql`.

Ràng buộc `UQ_FVN_HandlingUnitContent_OneLot` vẫn còn nên **chưa có HU nhiều LOT**. Mục tiêu của WP1 là khi WP2 gỡ ràng buộc thì không có nơi nào
âm thầm làm sai.

## A. Đọc một dòng bằng phép gán vô hướng — nguy hiểm nhất (đã xử lý ở 307, theo kiểu chặn)
`SELECT @HuId=...,@LotId=c.MaterialLotId,...,@PackedQty=c.PackedQty FROM HU h JOIN Content c ...` lấy **dòng cuối** nếu có nhiều dòng.
| Thủ tục | Nguồn |
|---|---|
| `usp_FVN_ComponentIssue_PostHandlingUnit` | 186 |
| `usp_FVN_ProductionMaterial_ConsumeHandlingUnit` | 186 (192 vá tại chỗ) |
| `usp_FVN_HandlingUnit_WipOpeningBalance` | 186 |
| `usp_FVN_ComponentNgReturn_ReceiveWip` | 192 |
| `usp_FVN_ComponentReplacement_IssueHandlingUnit` | 192 |
| `usp_FVN_WhVoucher_PostCarton` | 196 |
Sau 307: HU nhiều LOT bị từ chối bằng lỗi 60710. Nâng cấp thật (ghi sổ từng LOT, FIFO) thuộc WP2.
Ngoài ra `WipOpeningBalance` nối `FVN_HandlingUnitContent` một lần cho mỗi dòng nội dung khi cộng sự kiện WIP, sẽ nhân đôi tổng trên HU nhiều LOT; 307 thay bằng danh sách HU phân biệt (kết quả y hệt với HU một LOT).

## B. Trả về hoặc nối nhiều dòng trên HU nhiều LOT (chưa sửa; cần quyết định hiển thị)
| Đối tượng | Hậu quả khi nhiều LOT |
|---|---|
| `usp_FVN_ComponentIssue_ResolveHandlingUnit` (186) | trả một dòng cho mỗi dòng nội dung; màn hình xuất linh kiện có thể chỉ đọc dòng đầu |
| `vw_FVN_HandlingUnitLabel` (155) → `FormHandlingUnitPacking` (C#, dòng 222, 325) | nhiều dòng cho một tem; in và liệt kê lặp tem |
| `vw_FVN_ProductionOutputPackagePrint` (256), `vw_FVN_FgCartonBalance` (290), `vw_FVN_ProductionOutputReceiptStatus` (252) | một dòng mỗi LOT; thùng thành phẩm hiện luôn một LOT |
| `usp_FVN_ProductionOutput_ReceiptClaim` (252) | nối theo LOT và `hc.PackedQty = ct.PlannedQty`: thùng nhiều LOT không khớp, nên bị từ chối (an toàn) |
| `usp_FVN_Delivery_Confirm` (302) | dùng `EXISTS`: không nhân dòng |

## C. Lõi Giai đoạn 1 (297 đến 303) — sửa ở WP2 cùng lúc gỡ ràng buộc
`tr_FVN_HUContent_Guard`, `usp_FVN_HandlingUnitOperation_AddLine / CreateOutput / Post`, `usp_FVN_HandlingUnit_Phase1Activate / Transition`,
`vw_FVN_HandlingUnitCurrent` (đã gộp theo HU, có `LotCount`), `vw_FVN_HandlingUnitPhase1Readiness`, `vw_FVN_HandlingUnitInventoryReconciliation`,
`vw_FVN_HandlingUnitWipBalance`, `vw_FVN_HandlingUnitLegacyEvidence`, 301/303 (`BackfillLegacyTemHandlingUnit`, `SyncTemHandlingUnit`) và các trigger
`tr_FVN_*_HULifecycle`. **Mới phân loại theo mẫu truy cập, chưa đọc từng dòng.**
C#: `HandlingUnitOperationService` đọc nội dung HU và đã yêu cầu đúng một dòng (`content.Rows.Count == 1`, ném lỗi nếu khác); WP2 phải đổi thành từng LOT một dòng chứng từ.

## D. Đường cũ sẽ bị gỡ, không nâng cấp
`usp_FVN_ComponentHU_Merge / Split / SplitMulti`, `usp_FVN_ComponentLotCombine_Create` (226, 233), `usp_FVN_FgHU_SplitMulti` (290),
`tr_FVN_HUSplitMergeLine_AppendOnly`: nhóm mà migration 298 chặn ở chế độ BLOCK.

## E. Ghi
`usp_FVN_HandlingUnit_AddLot`, `usp_FVN_HandlingUnit_Seal` (155): ghi từng dòng LOT; không nhân dòng.
