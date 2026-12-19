# Lịch sử kế hoạch tách / ghép HU (SUPERSEDED)

> **Tài liệu lịch sử, không còn là chuẩn kiến trúc hiện hành.** Các đề xuất cũ về HU nhiều LOT/ghép khác LOT trong tài liệu này đã bị thay thế. Quyết định hiện tại là một HU = một Site + PartNo + MaterialLotId; QR Hybrid và quy tắc split/merge có thẩm quyền nằm tại `docs/architecture/UNIFIED_LABEL_STANDARD.md`. Giữ file này để truy vết quyết định và migration lịch sử; không dùng làm hướng dẫn triển khai mới.

## Quyết định đã chốt
1. **Ghép khác LOT**: dùng **HU nhiều LOT** (một HU có nhiều dòng nội dung, mỗi dòng một LOT).
2. **Giao một phần thùng**: **bắt buộc tách thành HU mới** rồi giao nguyên HU. Không giao một phần.
3. **Kích hoạt Giai đoạn 1** (`FVN_HandlingUnitPhase1Control`) trước khi chuyển thành phẩm sang chứng từ chung.
4. Áp dụng cho **cả thành phẩm và linh kiện**, gồm tách và ghép thủ công.

Nguyên tắc: tem đã dùng bị khóa, không dùng lại; tách = HU mới, QR mới; ghép = tem nguồn `RETIRED`, chỉ dùng HU mới;
một nghiệp vụ chung, khác nhau chỉ ở nội dung tem.

## Hiện trạng đã đối chiếu với code (commit 8d1f42e9)
| Nhận định | Kiểm tra |
|---|---|
| Linh kiện đã đi qua chứng từ HU chung | `HandlingUnitOperationService` chỉ được dùng bởi `FormXuatLinhKienSanXuat`, `FormTachTemLinhKien`, `ComponentTemLabelPrinter`. |
| Thành phẩm vẫn dùng đường riêng | `FgCartonService`, `FgManualCombineService`, `FormGhepLotThuCong`, `FormTachLotGiaoHang`, `PhieuPresenter` (43 tham chiếu / 8 file, xem baseline). Không form thành phẩm nào gọi `HandlingUnitOperationService`. |
| DB sẽ chặn đường cũ khi bật BLOCK | Migration 298: `THROW 59820` cho tách/ghép HU cũ, ghép LOT linh kiện và thành phẩm kiểu giữ chỗ. |
| Giao một phần bị chặn | Migration 300: `THROW 60071` "giao hàng phải xuất toàn bộ HU; cần tách HU/QR trước". |
| Phase 1 còn ràng buộc một LOT / HU | Migration 297 và 300 giữ `UQ_FVN_HandlingUnitContent_OneLot`; ghi rõ multi-LOT hoãn "cho tới khi mọi reader cũ được nâng cấp". |
| Lược đồ đã chừa chỗ cho nhiều LOT | `FVN_HandlingUnitOperationLine` có `MaterialLotId` trên từng dòng, `UNIQUE(OperationId, LineRole, HandlingUnitId, MaterialLotId)`; `vw_FVN_HandlingUnitCurrent` có `LotCount`. |

## Việc trong bản vá này (không đổi hành vi nghiệp vụ)
- **Migration 306**: `vw_FVN_HandlingUnitReplacementLink` + `usp_FVN_HandlingUnit_ReplacementLookup @QrPayload, @SiteCode`.
  Quét tem đã `RETIRED` thì tra ra tem mới đang hiệu lực (đi tối đa 10 bước chuỗi tách/ghép). Chỉ đọc.
  Chỉ theo dõi chứng từ trong `FVN_HandlingUnitOperation`; chứng từ FG cũ (226, 233, 290, 304, 305) giữ QR gốc nên không có "tem thay thế".
- **`Diagnostics/MultiLotHuReaderAudit.sql`** (chỉ đọc): liệt kê ràng buộc một LOT, cờ `LEGACY_HU_TRANSFORM_MODE`, trạng thái điều khiển Phase 1,
  HU đã có nhiều dòng nội dung, và mọi module SQL đọc `FVN_HandlingUnitContent` / `vw_FVN_HandlingUnitCurrent`.
- **Guard `check-hu-legacy-transform-calls.ps1`** + baseline + workflow: không cho thêm tham chiếu mới tới đường tách/ghép FG cũ.

## Chưa làm (cần từng patch riêng, có thử trên bản sao DB)
| # | Việc | Điều kiện / rủi ro |
|---|---|---|
| WP1 | **Đã làm ở bản vá này (WP1a):** migration 307 chặn HU nhiều LOT ở 6 thủ tục gán vô hướng và sửa phép cộng WIP nhân dòng; danh mục đầy đủ ở `docs/HU_MULTILOT_READER_CATALOGUE.md`. **Còn lại:** nhóm B (hiển thị / tem) và nhóm C (lõi Phase 1) thuộc WP2. | Chạy `Diagnostics/307_POSTCHECK_READONLY.sql` sau khi áp 307; chạy `HandlingUnitContent_ReaderWriterInventory_READONLY.sql` trên DB thật để so với danh mục. |
| WP2 | Migration gỡ `UQ_FVN_HandlingUnitContent_OneLot`, thay bằng `UNIQUE(HandlingUnitId, MaterialLotId)`; sửa kiểm tra ở 299/300 để MERGE cân bằng **theo từng LOT** với HU đích nhiều LOT | Quyết định kỹ thuật cần duyệt: xuất / tiêu thụ nguyên HU nhiều LOT phải ghi sổ **từng LOT** (FIFO, từng dòng nội dung). |
| WP3 | Thành phẩm: chuyển `FgCartonService` (tách) sang SPLIT nguyên thùng của `HandlingUnitOperationService` | Tem gốc `RETIRED`, mọi phần là HU mới. In tem xong mới ghi sổ. |
| WP4 | Thành phẩm: `FormGhepLotThuCong` và kế hoạch ghép 304/305 đổi thành **DRAFT** chứng từ MERGE (giữ logic chọn thùng của `usp_FVN_FgCombine_Targets/_Pick`) | Ghép khác LOT phụ thuộc WP2. |
| WP5 | Giao hàng: thùng thiếu → màn hình tách HU mới rồi giao nguyên (thay `FormTachLotGiaoHang`) | Hết đường giao một phần sau khi bật chế độ chặt. |
| WP6 | Hiển thị "tem này đã thay bằng …" khi quét tem `RETIRED` (gọi `usp_FVN_HandlingUnit_ReplacementLookup`) | Cần thêm vào chỗ xử lý lỗi quét ở C#. |
| WP7 | Bật `FVN_HandlingUnitPhase1Control` sau khi WP1–WP6 đạt; chuyển `LEGACY_HU_TRANSFORM_MODE` WARN → BLOCK | Chạy thử toàn bộ trên bản sao DB có dữ liệu thật. |
| WP8 | Khi baseline = rỗng, nâng guard thành "0 tham chiếu"; xóa đường FG cũ | |

Thứ tự đề xuất: 306 + audit (patch này) → WP1 → WP6 → WP2 → WP3 → WP4 → WP5 → WP7 → WP8.
Mỗi WP phải có test SQL tích hợp: tách/ghép hai lần cùng idempotency key, quét lại tem cũ, hai người thao tác cùng lúc, giao khi HU đang bị giữ.

## Cập nhật WP2 (migration 308 + `HandlingUnitOperationService`)
- Đã làm: lõi HU nhiều LOT **sau cờ** `MULTILOT_HU_MODE` (mặc định BLOCK) và `DraftMerge` khác LOT / `DraftSplitByLot` ở C#. Post và trigger chứng từ (297) đã cân bằng theo từng LOT nên không sửa.
- Chưa bật được ALLOW: `usp_FVN_HandlingUnit_SetMultiLotMode('ALLOW')` bị khóa cho tới khi Phase 1 ACTIVE **và** mọi reader trong `FVN_HandlingUnitMultiLotReader` là `MULTILOT_READY` / `NOT_USED` (kèm Evidence).
- **WP2b (việc kế tiếp, cần định nghĩa thật trên DB):** nâng cấp 6 thủ tục nhóm A (xuất, tiêu thụ, WIP, NG return, thay thế, phiếu kho) ghi sổ **từng LOT theo FIFO**; rà nhóm B (tem / package / receipt) và nhóm C còn `REVIEW`. Mỗi reader xong: `usp_FVN_HandlingUnit_MultiLotReaderSet` với Evidence là kết quả test trên bản sao DB.

## Cập nhật WP5 (migrations 312 + 314 và C#)
- Đường in tem ghép tại phiếu giao: khi Phase 1 ACTIVE đi qua chứng từ HU chung (`PhieuPresenter.InGhepLotThroughHuOperations`); trước ACTIVE vẫn giữ đường cũ, vì vậy **không được kích hoạt Phase 1 trước khi WP5 được kiểm chứng trên DB thử nghiệm**. Kế hoạch kiểm tra thiếu thùng, dòng đã quét và chế độ multi-LOT được chạy trước khi tách bất kỳ thùng nào.
- Giao HU nhiều LOT: `DeliveryScanRouter` nhận QR `FVN-HU:` như định danh FCC MES; `PhieuService` chỉ nhận cặp với tem CUSTOMER `Pairing=PO_PART` và yêu cầu nhập Scan Qty chính xác. SQL `usp_FVN_Delivery_ScanMultiLotHandlingUnit` bắt buộc `PO_PART` + PartNo/OrderNo, xác minh QR/Site/PartNo/tổng Qty và giữ chỗ từng LOT; trigger so số lượng giao với tổng nội dung HU. QR HU không được giả làm một LOT đơn.
- `HandlingUnitOperationService.IsMultiLotEnabled` nhận cả `ALLOW` và `ALLOW_FG`; mọi giới hạn FG-only vẫn do guard SQL migration 313 thực thi. Không đổi trạng thái cờ trong code.
- Migration 314 áp FIFO 240 bằng `MES.ufn_FVN_FgLotFifoKey` cho cả cursor chọn LOT/thùng trong `usp_FVN_Delivery_FgCombinePicks` và cursor giữ chỗ LOT của HU nhiều LOT; giữ nguyên số lượng từng LOT, backup nguyên bản + định nghĩa sau áp dụng của cả hai thủ tục và có rollback kiểm tra không ghi đè thay đổi về sau.
- `FormTachLotGiaoHang` hỗ trợ tách HU nhiều LOT theo từng LOT: người vận hành nhập lượng lấy cho từng LOT; mỗi LOT có lượng giao tạo một HU giao riêng; nếu còn lượng dư thì tạo thêm một HU phần còn lại (có thể vẫn nhiều LOT); in/xác nhận tem trước khi POST; lỗi POST được tiếp tục từ chứng từ đang chờ trong cùng phiên form, không in hoặc lập lại chứng từ; nếu ứng dụng đóng trước khi POST lại thì cần đối soát DRAFT trên server.
- Vị trí: read model từ migration 143 đã gom danh sách các `LocationNo` khác nhau thành chuỗi vị trí, không ép một HU nhiều LOT về một slot duy nhất. Các allocation vẫn lưu theo từng vị trí.
- Ghép cặp: tem FCC cấu hình thông thường tiếp tục qua `DeliveryLabelPairComparer`. QR `FVN-HU:` là định danh MES nên đi nhánh riêng; tem CUSTOMER được kiểm theo `Delivery.Labels`, mã khách/dòng đơn và SQL kiểm QR/PartNo/Qty. Với HU còn nhiều LOT, Pairing=LOT bị từ chối vì không thể đại diện một LOT duy nhất; màn tách tạo HU giao riêng từng LOT để khách dùng Pairing=LOT.
- Trạng thái WP5: **đã hoàn thiện phần code và migration 314; chưa xác nhận runtime**. Cần áp migration 314, build/test QC, rồi chạy SQL integration trên bản sao DB cho: idempotent retry, quét lại QR cũ, hai người scan đồng thời, hold/claim conflict, partial rollback, split multi-LOT in lỗi/POST lỗi và delivery theo HU có nhiều slot. Chỉ sau khi các test đạt mới đánh dấu WP5 hoàn tất.
- Reader giao vẫn cần Evidence thực tế và trạng thái `MULTILOT_READY` trước khi bật `ALLOW_FG`; migration 313 không tự chuyển trạng thái reader.
- Baseline guard HU: đã hiệu chỉnh số tham chiếu `FormGhepLotThuCong.cs` từ 13 lên 14 theo hiện trạng đã có từ trước; guard HU legacy-transform chạy PASS ở commit c2a7f189. Guard canonical stock vẫn là vấn đề toàn nhánh riêng (`FVN_SlotLot` +92), không phát sinh từ WP5.
- Migration 317 chèn cổng FIFO 240 (THROW 61710, chỉ mã có `EnforceFifo=1`) vào `usp_FVN_Delivery_ScanMultiLotHandlingUnit`, vì HU nhiều LOT không đi qua `usp_FVN_Delivery_ScanAndAllocate` nên trước đó bỏ qua cổng này. Rollback gỡ đúng khối `/* 317 */`.
- Migration 290 và 312 đổi `STUFF(... CHARINDEX('CREATE') ...)` thành tìm `CREATE...PROC` / `CREATE...TRIGGER` trong 400 ký tự đầu (hoặc chấp nhận dạng ALTER, không thì dừng): định nghĩa đọc từ `OBJECT_DEFINITION` có thể bắt đầu bằng ALTER, khi đó cách cũ trả NULL hoặc sửa nhầm một chữ CREATE nằm trong thân.

## Cập nhật định danh tem thống nhất (migrations 348–351)
Quyết định: mọi tem (linh kiện, bán thành phẩm, thành phẩm) cùng khuôn `<tiền tố>|<mã lô>|<STT>`; tiền tố `FVN|` / `FVNWIP|` / `FVNFG|`; tem ghép nhận mã lô ghép `GH-<Site>-<nnnn>` đặt đúng vị trí mã lô; `FVN1|`, `FVN-HU:` còn đọc được (alias). `FVNFG|` thay hẳn `FVNF|`; `FVNG|` (tem ghép linh kiện) cũng sẽ bị thay bởi chứng từ MERGE.
| Migration | Nội dung |
|---|---|
| 348 | `dbo.FVN_QrPrefix`, `dbo.ufn_FVN_QrKind`; C# `QrKindRegistry` là bảng tiền tố duy nhất |
| 349 | `MES.FVN_MergedLot`, `HandlingUnit.MergedLotCode`, `usp_FVN_Tem_NextTemNo` (một bộ đếm), `ufn_FVN_BuildTemQr` |
| 350 | `usp_FVN_HandlingUnit_AllocateQr`: CreateOutput (tách/ghép) và nhận một phần linh kiện cùng cấp QR qua đây; MERGE khác LOT cấp mã lô ghép; SPLIT từ tem ghép giữ mã `GH-`; `usp_FVN_QrPrefix_SetEmit` là công tắc |
| 351 | Quét reader SQL `FVN-HU:` sang chấp nhận `FVNFG|` (có sao lưu + rollback); liệt kê module còn lại |

Công tắc tắt (mặc định) = hệ thống in QR như cũ. Thứ tự bật: deploy C# (registry) → áp 350, 351 → `Diagnostics/351_QR_READER_SWEEP_READONLY.sql` không còn reader hard-code → `usp_FVN_QrPrefix_SetEmit @Kind,1,@Actor,@ReaderDeployed=1` từng loại (đề xuất COMPONENT → WIP → FG).
Còn lại: gỡ `FVNF` (`FVN_FgLotCombine`, 290/305) và `FVNG` (`FVN_ComponentLotCombine`, 233) bằng chứng từ MERGE khi `MULTILOT_HU_MODE=ALLOW` và Phase 1 ACTIVE (phụ thuộc WP2b); tạo HU thủ công `usp_FVN_HandlingUnit_Create` (155) vẫn cấp `FVN-HU:<GUID>` vì HU rỗng chưa có mã lô.

### Migration 352 (reader còn lại, từ `Diagnostics/352_QR_READER_LINES_READONLY.sql` trên DB thật)
- Phát hiện: `usp_FVN_Delivery_ScanAndAllocate` và `usp_FVN_Delivery_ScanMultiLotHandlingUnit` lấy HU bằng GUID cắt từ QR (`SUBSTRING(@QrPayload,8,36)`); QR `FVNFG|LOT|STT` không có GUID nên bị từ chối dù 351 đã mở phép so tiền tố. 352 tra HU bằng `QrPayload` (có `UQ_FVN_HandlingUnit_Qr`) rồi dùng `HandlingUnitUid` như cũ.
- `usp_FVN_ComponentHU_LabelData` đọc `TemNo` cả `FVN|LOT|STT`. `usp_FVN_ComponentLot_IssueTem` và `SyncTemHandlingUnit` (tem phần còn lại) dựng QR qua `ufn_FVN_BuildTemQr` (tùy chọn; công tắc tắt = vẫn `FVN1|`).
- Chỉ ghi sổ 352 khi 3 reader bắt buộc đã vá. Sao lưu ở `MES.FVN_QrReader352Backup`; rollback `Rollback/352_ROLLBACK.sql` (từ chối khi còn HU `FVNFG|` hoặc công tắc đang bật).
- Còn lại cố ý chưa đổi: `ComponentHU_Split/Merge/SplitMulti` (tách/ghép cũ, vẫn phát `FVN1|` và tính STT riêng theo tiền tố — không bật COMPONENT khi các đường này còn được dùng; chúng bị chặn khi `LEGACY_HU_TRANSFORM_MODE=BLOCK`), `ComponentTem_Split` / `FgHU_SplitMulti` (phát `FVN-HU:<GUID>`, đọc được bằng alias), `usp_FVN_HandlingUnit_Create` (HU rỗng chưa có mã lô).


## Chốt tiền tố bán thành phẩm và cách bật phát hành tem mới (Ops)
- Tiền tố bán thành phẩm đã chốt: **`FVNWIP|`** (không phải `FVNWWIP`).
- Bật bằng `SQL/FVN_PCTP/05_MES/Ops/OPS_ENABLE_NEW_TEM_PREFIX.sql` (script Ops, không phải migration) (mặc định chỉ kiểm tra, `@Apply=1` mới bật). Thứ tự COMPONENT -> WIP -> FG; COMPONENT cần `LEGACY_HU_TRANSFORM_MODE=BLOCK` vì tách/ghép linh kiện cũ còn phát `FVN1|` với số tem riêng.
- Chưa làm (cần DB + build): WP4 (`FormGhepLotThuCong` sang chứng từ MERGE), thay tem ghép linh kiện `FVNG|`, `FgCartonService.SplitCarton`. Ba việc này phụ thuộc WP2b (`MULTILOT_HU_MODE=ALLOW`).
- Migration 354 (`354_MES_TemNextNoSargable.sql`): `usp_FVN_Tem_NextTemNo` dùng được index `UQ_FVN_HandlingUnit_Qr` (lọc thô bằng LIKE, giữ nguyên phép so sánh chính xác). Kiểm tra tương đương bằng `Diagnostics/354_NEXTTEMNO_PARITY_READONLY.sql`; rollback `Rollback/354_ROLLBACK.sql`.

## Cập nhật 2026-12-17 (nhãn TEM GHÉP, migration 355/356, rà soát đường cũ)
- Nhãn: tem ghép thành phẩm (`FG_HU_CARTON`) và tem thùng linh kiện (`COMPONENT_CARTON`) in tiêu đề / ô LOT "TEM GHÉP <mã lô ghép>" và danh sách `LOT: SL`. Dữ liệu từ `MES.ufn_FVN_HandlingUnitLabelMerge` (355); `usp_FVN_ComponentHU_LabelData` trả thêm `MergedLotCode`, `LotListText` (356). QR không đổi, không mang số lượng.
- `FormatTem` từ chối `PalletOrProcess` / `Unknown` (không bao giờ sinh `FVN2|lô|số`).
- WP4: **đã có trong code**. `FormGhepLotThuCong.Commit` lập `DraftMerge` → in tem → `Post`; chỉ chạy khi `MULTILOT_HU_MODE` là ALLOW/ALLOW_FG. Bản ghi "chưa làm WP4" phía trên đã cũ. Tem in vẫn dùng mẫu 11 cột cũ (`FgManualCombineService.LabelData`, chuỗi LOT), chưa dùng `MergedLotCode`.
- `FgCartonService.SplitCarton`: không còn nơi gọi; đã đánh dấu Obsolete và chặn ở C# khi Phase 1 ACTIVE hoặc MULTILOT bật.
- **Còn lại, cần quyết định nghiệp vụ**: tem ghép linh kiện `FVNG|` (`FormGhepLotLinhKienThuCong` → `usp_FVN_ComponentLotCombine_Create`). Đây là ghép theo (QR, SL một phần) để xuất kho, không phải ghép nguyên thùng; chuyển sang `DraftMerge` đòi hỏi tách thùng trước và `MULTILOT_HU_MODE=ALLOW` cho LOT linh kiện. Không đổi khi chưa chốt.
- Bật WIP/FG: chạy `Diagnostics/OPS_PREFLIGHT_WIP_FG_READONLY.sql` (mọi dòng bắt buộc PASS) rồi `Ops/OPS_ENABLE_NEW_TEM_PREFIX.sql`.

## Cập nhật 2026-12-17 (mô hình quản lý theo LOT, tem là sổ phát hành; migration 357)
Quyết định đã chốt: quản lý theo **LotNo**, không chỉ định thùng; **phần dư chặt** (tách, in tem mới) cho cả linh kiện và thành phẩm; có hai cơ chế ghép.
- Tự động: nhu cầu (đơn hàng / yêu cầu từ sản xuất / bán linh kiện thẳng) → `usp_FVN_LotPlan_Create` tính FIFO theo LOT (LOT cũ trước, thiếu thì lấy LOT kế). Kế hoạch từ 2 LOT trở lên = sẽ ra tem ghép.
- Thủ công: quét thùng thật, dùng cùng `HandlingUnitOperationService.DraftMerge` (FormGhepLotThuCong đã có).
- Soạn hàng: lấy thùng BẤT KỲ của LOT đang đến lượt → `LotAllocationService.ScanStrict`: vừa đủ ghi nhận; thùng lớn hơn phần cần thì DraftSplit [phần lấy, phần dư], in tem, Post, rồi ghi nhận tem phần lấy. Sai LOT / sai FIFO / tem đã dùng bị từ chối.
- `LotAllocationService.Finish`: một thùng dùng thẳng; nhiều thùng thì DraftMerge ra tem ghép (mã `GH-…`), gắn vào kế hoạch.
- Sổ phát hành: `MES.vw_FVN_LotTemLedger` (đã phát / hiệu lực / thay thế / hủy / SL trên tem hiệu lực / SL đang giữ trong kế hoạch).
- Chưa làm: nối màn hình (đơn hàng, yêu cầu sản xuất, bán linh kiện) vào `LotAllocationService`; đối soát với sổ tồn LOT (cần xác định bảng tồn chuẩn); chuyển `FVNG|` (`ComponentLotCombine`) sang kế hoạch này. Ghép khác LOT cần `MULTILOT_HU_MODE=ALLOW`.

