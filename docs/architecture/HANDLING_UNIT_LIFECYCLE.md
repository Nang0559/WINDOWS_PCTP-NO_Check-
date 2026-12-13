# Handling Unit: vòng đời, tách/ghép, nhận diện (Giai đoạn 1)

Một định danh HU dùng chung cho thành phẩm và linh kiện. Migration: 293 (nền), 294–296 (in/in lại, nhật ký dùng chung), 297 (quy tắc dữ liệu), 298 (HU cũ, lịch sử, guard).

## Quy tắc
- Một HU = một QR, một PartNo, nhiều LOT chỉ khi là đầu ra của chứng từ SPLIT/MERGE (trigger `tr_FVN_HUContent_Guard`).
- Trạng thái vật lý (`OPEN/SEALED/SHIPPED/VOID`) tách khỏi trạng thái nghiệp vụ (`FVN_HandlingUnitLifecycle`).
- Trạng thái chỉ đổi qua `usp_FVN_HandlingUnit_Transition` (ma trận `FVN_HandlingUnitLifecycleTransition`, idempotent, ghi sự kiện bất biến).
- Tách/ghép: tem nguồn chuyển hết số lượng và thành `RETIRED`; phần còn lại và phần chuyển đi đều là HU mới với QR mới. In lại không tạo HU mới.
- Chứng từ chuẩn: `FVN_HandlingUnitOperation(+Line)`; ghi sổ bằng `usp_FVN_HandlingUnitOperation_Post`. 226/233/290 chỉ là lịch sử (`vw_FVN_HandlingUnitOperationHistory`).

## Ma trận chuyển trạng thái
| Từ | Sang | Sự kiện |
|---|---|---|
| (chưa có) | CREATED / AWAITING_RECEIPT | HU_CREATED |
| (chưa có), CREATED | IN_STOCK | SPLIT_OUTPUT_CREATED, MERGE_OUTPUT_CREATED |
| CREATED | AWAITING_RECEIPT | PRODUCTION_RELEASED |
| CREATED, AWAITING_RECEIPT | IN_STOCK | RECEIVED_INTO_STOCK |
| IN_STOCK | RESERVED / RESERVED→IN_STOCK | RESERVED / RESERVATION_RELEASED |
| IN_STOCK, RESERVED | CONSUMED | ISSUED_TO_PRODUCTION |
| IN_STOCK, RESERVED | SHIPPED | SHIPPED |
| IN_STOCK | RETIRED | SPLIT_SOURCE_RETIRED, MERGE_SOURCE_RETIRED |
| IN_STOCK, RESERVED / HOLD | HOLD / IN_STOCK | HOLD / RELEASED_FROM_HOLD |
| CREATED, AWAITING_RECEIPT, IN_STOCK, HOLD | VOID | VOIDED |
| LEGACY_UNCLASSIFIED | mọi trạng thái vận hành | STATUS_CORRECTED |

## HU cũ
`LEGACY_UNCLASSIFIED` chỉ được phân loại bằng `usp_FVN_HandlingUnit_ReclassifyLegacy`: bằng chứng khách quan (VOID/SHIPPED vật lý; thùng FG theo sổ nhận kho) tự áp dụng; còn lại cần danh sách gán tay có người duyệt, không được mâu thuẫn bằng chứng.

## Còn lại cho các giai đoạn sau
Giai đoạn 2: sinh HU/vòng đời trong phân chia sản lượng và nhận kho theo phiếu. Giai đoạn 3: màn hình tách/ghép dùng chứng từ HU, bật `BLOCK` cho luồng cũ. Giai đoạn 4: linh kiện (xuất, FIFO) và giao hàng kiểm tra vòng đời. Trước Giai đoạn 3 phải rà các module đọc `FVN_HandlingUnitContent` (xem `Diagnostics/297_PRECHECK_READONLY.sql`).
