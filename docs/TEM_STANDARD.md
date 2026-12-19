# Chuẩn tem QR (linh kiện, bán thành phẩm, thành phẩm)

## 1. Tiền tố

| Loại | Chuẩn | Đang phát mặc định | Đọc thêm (tem cũ) |
|---|---|---|---|
| Linh kiện | `FVN\|LOT\|STT` | `FVN1\|` (cho đến khi bật COMPONENT) | `FVN1\|` |
| Thành phẩm | `FVNFG\|LOT\|STT` | `FVN-HU:<GUID>` (cho đến khi bật FG) | `FVN-HU:` |
| Bán thành phẩm | `FVNWIP\|LOT\|STT` | Chưa phát khi WIP chưa bật (không có alias cũ tương thích) | - |

- Trạng thái "đang phát" theo `dbo.FVN_QrPrefix.IsEmitted` (mặc định trong migration 348). Khi COMPONENT / WIP / FG chưa bật, C# không được tự rơi về tiền tố chuẩn; nếu không có alias cũ tương thích thì phải chặn phát hành. Kiểm tra trên DB thật trước khi kết luận.
- Bật tiền tố chuẩn bằng `OPS_ENABLE_NEW_TEM_PREFIX.sql`, lần lượt COMPONENT → WIP → FG.
- `FVN2|` dành cho pallet / công đoạn, không cấp lại.
- `FVNG|<id>` là QR định danh bản ghi ghép LOT linh kiện (migration 233), không phải QR tem `LOT|STT`. Đã đăng ký thành loại riêng `ComponentMergedLabel` trong C# registry và `COMPONENT_MERGED` trong SQL (migration 354). Chỉ đọc/tra cứu; không dùng để cấp tem thùng và không đưa vào `FormatTem`.
- `GH-...` là mã lô ghép, nằm ở vị trí LOT, không phải tiền tố.

## 2. Nguyên tắc chung

1. Tồn chỉ tính theo LOT: `MES.FVN_InventoryBalance` (MaterialLotId, vị trí, trạng thái). Tem không quyết định tồn.
2. Tem là sổ phát hành: một HU = một QR; số tem tăng trong LOT, không dùng lại, kể cả tem hủy.
3. Hai trục trạng thái, không gộp:
   - In tem: REQUESTED → PRINTED / FAILED / CANCELLED (`FVN_HandlingUnitLabelPrint`).
   - Thùng: OPEN → SEALED → SHIPPED; kết thúc bằng RETIRED (bị tách/ghép thay thế) hoặc VOID (hủy).
4. In chưa xác nhận thì không ghi sổ; hủy chứng từ, thùng nguồn giữ nguyên.
5. Tách: tổng SL đầu ra = SL thùng nguồn; thùng nguồn RETIRED; mọi đầu ra có tem mới (quy tắc chặt).
6. Ghép trong mô hình HU hiện tại chỉ nhận các HU cùng Site, PartNo và MaterialLotId; HU nguồn RETIRED và HU đầu ra có LabelId/QR mới. `GH-`/`FVNG|` chỉ là định dạng legacy cần tương thích/tra cứu, không phải ngoại lệ cho phép ghép khác LOT.
7. In lại tem (hỏng/mất) giữ nguyên QR, ghi lý do và cách xử lý tem cũ; khác với tách/ghép.
8. Đối soát `MES.vw_FVN_LotStockVsTem` chỉ cảnh báo.

## 3. Ranh giới với các họ QR khác

Các họ dưới đây không thuộc chuẩn tem MES `<prefix>|LOT|STT`, dù cùng được quét bằng đầu đọc QR:

1. **Tem tổng / tem hộp**: các chuỗi phân cấp có dấu `:` hoặc cấu trúc 6 trường / 4 trường do `QRCodeParser` xử lý. Đây là hợp đồng phân cấp/đóng gói riêng; không phân loại chúng thành Component, FG hoặc WIP và không tự chuyển đổi sang `LOT|STT`.
2. **Tem khách hàng**: định dạng do cấu hình `Delivery.Labels` khai báo (delimiter, field, role và quy tắc parse). Không áp tiền tố nội bộ FVN lên tem khách; router chỉ nhận theo role FCC / Customer đã cấu hình.
3. **QR pallet / QR công đoạn `FVN2|`**: giữ nguyên là họ QR riêng. Hiện có hai cấu trúc đã tồn tại: `FVN2|PalletNo` và `FVN2|LabelCode|LOT|OperationNo`. Cùng namespace nhưng khác grammar; parser phải gọi registry trước rồi phân nhánh theo cấu trúc, tuyệt đối không diễn giải thành `LOT|STT` hoặc tái sử dụng `FVN2|` cho loại tem khác.
4. **Mã LOT ghép**: `GH-...` là mã LOT nghiệp vụ nằm trong vị trí LOT của QR chuẩn, không phải tiền tố QR. `FVNG|<id>` là QR tham chiếu bản ghi ghép cũ, không phải mã LOT. Hai cơ chế không thay thế lẫn nhau; không phát sinh mới `FVNG|` khi luồng GH- đã thay thế.
5. **Hai miền định danh LOT**: LOT sản xuất theo layout 20 ký tự và LOT linh kiện có SupplierId5 là hai hợp đồng dữ liệu khác nhau. Không dùng offset cố định hoặc cắt chuỗi theo giả định một miền có cấu trúc của miền còn lại.

## 4. Quy tắc cutover và ngừng phát tem cũ

- Chưa bật tiền tố chuẩn chỉ vì migration đã cài. Phải xác nhận reader C# và SQL đã deploy đủ trên mọi máy trạm / DB trước.
- Trước cutover, chạy `OPS_AUDIT_HU_QR_WRITERS.sql` để lập danh sách module còn literal cũ; phân loại reader/writer và chuyển mọi writer còn lại sang `MES.usp_FVN_HandlingUnit_AllocateQr`. Không bật khi còn writer chưa xử lý.
- Bật theo đúng thứ tự COMPONENT → WIP → FG bằng `OPS_ENABLE_NEW_TEM_PREFIX.sql`; mỗi loại chạy preflight riêng, bật một loại, in thử, quét lại, đối soát rồi mới sang loại tiếp theo.
- Trước COMPONENT, phải chặn luồng split/merge linh kiện cũ có bộ đếm riêng bằng `LEGACY_HU_TRANSFORM_MODE=BLOCK`, hoặc có biên bản xác nhận mọi caller cũ đã ngừng. Không được chạy song song bộ đếm FVN1 và FVN.
- Không đặt ngày ngừng đọc alias cũ theo lịch nếu chưa đối soát tem vật lý. Chỉ ngừng phát alias cũ sau khi bật canonical; chỉ ngừng đọc alias cũ khi tem cũ đã hết vòng đời và có số liệu xác nhận.
- Rollback phát hành: tắt riêng kind bằng `usp_FVN_QrPrefix_SetEmit`; không sửa QR đã in, không tái cấp số tem đã dùng.

## 5. Tiêu chuẩn QR Hybrid thống nhất PCTP

### 5.1. Quyết định

PCTP áp dụng **QR Hybrid** cho tem CARTON và PALLET: QR chứa dữ liệu cơ bản bất biến để đọc độc lập/offline; API trả về trạng thái hiện tại và lịch sử. Hệ thống tích hợp ngoài không cần truy cập database PCTP.

### 5.2. Envelope và payload

- Canonical envelope mới đề xuất dùng prefix `FVN3|` + JSON UTF-8 được Base64URL encode không padding. Đây là namespace mới; không tái sử dụng grammar của FVN1, FVN2, FVN-HU, FVNG hoặc tem khách hàng.
- Payload có schema và version bắt buộc; parser phải dispatch qua registry theo prefix/schema/version, không split chuỗi tùy tiện hoặc suy đoán loại tem.
- Payload mẫu sau khi decode:

```json
{
  "schema": "urn:fvn:pctp:handling-unit-label",
  "version": "1.0",
  "labelId": "01JQ8X7K2M9ABCDEF012345678",
  "labelType": "CARTON",
  "huId": "internal-hu-id",
  "partNo": "ABC-001",
  "lotNo": "26A12001",
  "quantity": "100",
  "uom": "PCS",
  "site": "HN",
  "issuedAt": "2026-12-19T10:15:00Z",
  "packageSpec": { "code": "PK-ABC-100", "version": "3" }
}
```

- `labelId` là định danh tem toàn cục, bất biến, không phụ thuộc LOT. `huId` là khóa nội bộ PCTP; hệ thống ngoài không bắt buộc sử dụng trường này.
- `quantity` serialize dạng decimal string; `uom` dùng mã đơn vị chuẩn có mapping công bố. Các trường cơ bản bắt buộc: schema, version, labelId, labelType, partNo, lotNo, quantity, uom, site, issuedAt.
- Payload là snapshot tại thời điểm phát hành, không phải dữ liệu tồn realtime. Không nhúng token, secret hoặc khóa ký vào QR. Có thể bổ sung chữ ký số/HMAC version hóa để phát hiện payload bị sửa; khóa bí mật chỉ nằm trong dịch vụ.
- API base URL cấu hình theo môi trường, không bắt buộc nhúng cứng vào QR. Có thể bổ sung resolver URL ở schema version sau.

### 5.3. Hai cấp tem và dữ liệu in

- **CARTON:** in LabelId, PartNo, LotNo, Quantity + Uom, Site, loại tem và QR.
- **PALLET:** in LabelId, PartNo, LotNo, tổng Quantity + Uom, Site, loại tem và QR.
- Trong invariant hiện tại, mỗi HU chỉ có một Site + PartNo + MaterialLotId; do đó carton và pallet đều thuộc một LOT. Không trộn LOT trong một pallet/HU và không in một LOT đại diện sai.
- Nếu sau này phê duyệt pallet multi-LOT, phải mở rộng mô hình manifest và rà soát reader/writer; tem phải in rõ MULTI-LOT, QR pallet chỉ định danh pallet, API manifest trả danh sách LOT/quantity. Không nhét danh sách không giới hạn vào QR.
- Location không phải dữ liệu hiện tại bất biến; nếu in location thì phải ghi rõ là location tại thời điểm in. CurrentLocation chỉ lấy từ API.

### 5.4. API contract

- Resolve: `GET /api/v1/labels/{labelId}`.
- History: `GET /api/v1/labels/{labelId}/history`.
- Response resolve tối thiểu gồm schema/version, labelId, labelType, partNo, lotNo, quantity, uom, site, lifecycleState, currentLocation, parentLabelId, childLabelIds, replacedByLabelIds, issuedAt và updatedAt (các trường không áp dụng có thể null/empty theo contract).
- API phải authentication/authorization, audit log, rate limit, versioning và error contract ổn định. Biết LabelId không đồng nghĩa có quyền xem tồn kho, đơn hàng hoặc lịch sử nhạy cảm.
- Đọc offline chỉ có snapshot trong QR. Muốn biết trạng thái mới nhất, lịch sử, tem thay thế hoặc vị trí hiện tại phải gọi API; QR tĩnh không thể tự cập nhật.

### 5.5. Quy tắc lifecycle/identity

- LabelId cấp một lần, duy nhất toàn cục, không tái sử dụng kể cả tem VOID/RETIRED. Cấp tem phải có uniqueness constraint và idempotency key.
- ORIGINAL tạo identity mới. REPRINT giữ nguyên LabelId và payload, chỉ tạo print event/lý do reprint.
- SPLIT/MERGE làm thay đổi nội dung/số lượng của HU: retire nguồn và cấp LabelId mới cho mỗi HU đầu ra; tổng quantity theo từng LOT phải bảo toàn. Không sửa payload tem cũ.
- Pack/Unpack chỉ thay đổi quan hệ cha-con nếu không thay đổi nội dung HU; giữ nguyên LabelId của carton, ghi lịch sử quan hệ.
- LabelId không phải LOT, HU ID hoặc số thứ tự tem trong LOT; các khóa này phải tách bạch.

### 5.6. Tương thích và rollout

1. Audit tất cả QR reader/parser, writer, SQL allocator, printer, workflow và external consumer.
2. Triển khai parser FVN3 và registry; giữ parser legacy cho tem đã phát hành.
3. Thêm contract tests decode/encode, round-trip, unknown version, invalid payload, duplicate LabelId, signature failure và legacy routing.
4. Chỉ bật FVN3 khi toàn bộ scanner/client cần thiết đã được cập nhật; bật theo loại tem, in thử và đối soát.
5. Không ngừng đọc alias cũ trước khi tem vật lý hết vòng đời và có bằng chứng đối soát.

### 5.7. Điều kiện nghiệm thu

- QR decode offline ra đủ dữ liệu cơ bản và dữ liệu in khớp payload.
- API resolve trả trạng thái/vị trí/lịch sử theo quyền mà không thay đổi snapshot.
- LabelId duy nhất, bất biến, cấp phát idempotent; reprint giữ QR.
- Split/merge phát identity mới và bảo toàn quantity theo LOT.
- Parser nhận đúng grammar legacy, FVN3 và tem khách hàng; không phân loại nhầm.
- Payload bị sửa/chữ ký không hợp lệ được phát hiện theo policy; không có secret trong QR.
