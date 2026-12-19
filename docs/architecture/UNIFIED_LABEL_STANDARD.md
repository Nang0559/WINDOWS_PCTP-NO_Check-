# PCTP Unified Label Standard — QR Hybrid

> **Tài liệu chuẩn duy nhất (Single Source of Truth) cho định danh, nội dung tem, QR, đóng gói, API và vòng đời tem CARTON/PALLET trong PCTP.**
>
> Trạng thái: **Architecture decision approved**. Nội dung mô tả hợp đồng mục tiêu; không có nghĩa FVN3/API đã được triển khai hoặc bật trên production. Việc phát hành chỉ được bật sau khi hoàn tất code, migration, kiểm thử và cutover theo mục 15.

## 1. Mục tiêu và phạm vi

PCTP sử dụng một kiến trúc tem thống nhất cho linh kiện, bán thành phẩm và thành phẩm; mọi module phải dùng chung hợp đồng định danh và vòng đời thay vì tự tạo QR, tự đánh số hoặc tự xử lý tách/gộp.

Tem phải đáp ứng bốn mục tiêu:

1. Nhìn tem giấy có thể nhận biết ngay mã hàng, LOT, số lượng, đơn vị, loại bao bì và mã tem duy nhất.
2. Quét QR có thể đọc được dữ liệu cơ bản ngay cả khi thiết bị không kết nối PCTP hoặc API.
3. Khi có kết nối, hệ thống bên ngoài có thể gọi API để biết trạng thái hiện tại, vị trí, quan hệ đóng gói, lịch sử và tem thay thế.
4. PCTP quản lý tồn kho chính xác theo Site + Location + LOT; tem/carton là đơn vị truy xuất và đóng gói, không phải sổ tồn độc lập.

Phạm vi gồm:

- Tem CARTON/BOX: một đơn vị bao gói chứa hàng.
- Tem PALLET/CASE: đơn vị bao gói cấp trên chứa carton.
- Tem linh kiện, WIP và FG khi được quản lý bằng Handling Unit.
- In ORIGINAL, REPRINT, đóng/mở gói, tách, gộp, hủy, giao hàng và truy xuất lineage.

Không thay thế định dạng tem khách hàng do khách hàng quy định. Tem khách hàng vẫn là một loại định danh ngoài, được parser/router nhận diện riêng; có thể liên kết với LabelId nội bộ nhưng không được tự ý đổi grammar hoặc in prefix FVN lên tem khách.

## 2. Nguyên tắc dữ liệu nền tảng

### 2.1. Tồn kho và tem là hai miền khác nhau

**Nguồn sự thật của tồn kho** là ledger/balance theo tối thiểu:

- Site
- Location
- MaterialLotId / LOT
- PartNo
- Quantity
- Uom
- Inventory status

Tên bảng và khóa vật lý phải theo schema MES đang triển khai; kiến trúc không cho phép lấy số lượng tem làm nguồn thay thế cho số lượng tồn.

**Handling Unit (HU)** là đơn vị bao gói có định danh. HU mô tả hàng được đóng trong một carton/pallet và quan hệ bao gói. HU không phải một kho hoặc một LOT mới.

**LabelId** là định danh bất biến của một lần phát hành tem. **LotNo** định danh LOT hàng. **HandlingUnitId/HuId** là khóa nội bộ của PCTP. Ba khái niệm này không được dùng thay cho nhau.

### 2.2. Invariant một HU – một LOT

Trong phiên bản kiến trúc đang chốt:

- Một HU chỉ có một Site, một PartNo và một MaterialLotId.
- Một LOT có thể được chia thành nhiều HU.
- Một pallet trong mô hình hiện tại chỉ gom carton cùng Site + PartNo + LOT.
- Một chứng từ có thể xử lý nhiều LOT bằng cách phân bổ nhiều HU riêng biệt; không gộp nhiều LOT vào cùng một HU.
- Không được in một LOT đại diện nếu thực tế HU chứa nhiều LOT.

Pallet multi-LOT chưa thuộc phạm vi được phép. Nếu nghiệp vụ sau này cần, phải có quyết định kiến trúc riêng, manifest LOT, schema/API tương ứng, rà soát tất cả reader/writer và bộ kiểm thử; không được bật chỉ bằng một feature flag hoặc bỏ unique constraint.

### 2.3. Quy cách đóng gói

Quy cách đóng gói là master data có version/effective date, tối thiểu gồm:

- PartNo và Site/phạm vi áp dụng.
- PackageSpecCode, Version.
- Carton quantity chuẩn (UnitsPerCarton).
- Carton per pallet hoặc pallet quantity chuẩn.
- Uom.
- Cho phép carton/pallet thiếu đủ (partial) hay không.
- Ngày hiệu lực, ngày hết hiệu lực, trạng thái.

Không tạo thêm master trùng với cấu hình đang dùng nếu đã có nguồn quy cách hợp lệ (ví dụ MinCloseQty/MaxCloseQty hoặc MES pack spec). Phải audit và thống nhất mapping trước.

Khi tạo HU/tem, lưu snapshot PackageSpecCode + Version và quantity thực tế. Thay đổi quy cách hiện tại không được làm thay đổi hồi tố tem đã phát hành.

## 3. Universal Label Identity

### 3.1. LabelId

LabelId là mã định danh tem dùng chung cho CARTON và PALLET.

Yêu cầu:

- Duy nhất toàn cục trong phạm vi PCTP và tích hợp.
- Bất biến sau khi phát hành.
- Không phụ thuộc LOT, PartNo, Site, số thứ tự in hoặc vị trí hiện tại.
- Không tái sử dụng kể cả khi tem/HU bị VOID, RETIRED, CONSUMED hoặc SHIPPED.
- Cấp phát có unique constraint ở database và idempotency key để retry không sinh tem thứ hai.
- Nên dùng ULID hoặc UUID dạng chuẩn; lựa chọn cụ thể phải thống nhất casing/encoding và kiểm thử collision. Ví dụ LabelId: `01JQ8X7K2M9ABCDEF012345678`.

LabelId không chứa ý nghĩa nghiệp vụ bắt buộc. Không parse LOT hoặc số lượng bằng cách cắt LabelId.

### 3.2. Phân biệt mã

| Trường | Ý nghĩa | Thay đổi khi split/merge? |
|---|---|---|
| LabelId | Danh tính lần phát hành tem | Có — output nhận ID mới |
| HandlingUnitId | Khóa HU nội bộ | Output HU mới nhận ID mới |
| LotNo / MaterialLotId | Danh tính LOT hàng | Không đổi khi chỉ chia/ghép bao gói cùng LOT |
| PartNo | Mã hàng | Không đổi trong một HU |
| PackageSpecCode/Version | Quy cách đã áp dụng | Snapshot theo lần đóng gói |
| ParentLabelId | Tem cha hiện tại | Có thể đổi khi pack/unpack; phải lưu lịch sử |

## 4. QR Hybrid — hợp đồng dữ liệu

### 4.1. Hai lớp thông tin

QR Hybrid bao gồm:

**A. Snapshot bất biến nằm trong QR**

- Schema identifier.
- Schema version.
- LabelId.
- LabelType (CARTON hoặc PALLET).
- PartNo.
- LotNo.
- Quantity.
- Uom.
- Site.
- IssuedAt.
- PackageSpecCode/Version (khi áp dụng).

Đây là dữ liệu tại thời điểm phát hành tem, không phải số tồn realtime.

**B. Dữ liệu động lấy từ API**

- LifecycleState hiện tại.
- CurrentLocation.
- ParentLabelId và ChildLabelIds hiện tại.
- Lịch sử pack/unpack, split/merge, receipt, move, ship, consume, hold.
- ReplacedByLabelIds / nguồn thay thế.
- Trạng thái xác minh/thu hồi tem.
- Thông tin tồn kho được phép xem theo quyền.

QR tĩnh không thể tự cập nhật trạng thái khi hàng di chuyển. Nếu offline, hệ thống chỉ đọc được snapshot. Muốn biết tem còn hiệu lực, đã bị thay thế hoặc đang ở vị trí nào thì phải gọi API.

### 4.2. Envelope canonical

Định dạng canonical mới được đề xuất:

`FVN3|` + JSON UTF-8 được Base64URL encode, bỏ padding.

Prefix `FVN3|` chỉ nhận diện envelope. Payload phải có schema/version và parser phải route qua registry theo prefix + schema + version. Không suy đoán cấu trúc bằng cách split chuỗi tùy tiện.

Ví dụ QR text (minh họa; phần sau prefix là Base64URL của JSON, không phải JSON thô):

```text
FVN3|eyJzY2hlbWEiOiJ1cm46ZnZuOnBjdHA6aGFuZGxpbmctdW5pdC1sYWJlbCIsInZlcnNpb24iOiIxLjAifQ
```

Ví dụ payload JSON sau khi decode:

```json
{
  "schema": "urn:fvn:pctp:handling-unit-label",
  "version": "1.0",
  "labelId": "01JQ8X7K2M9ABCDEF012345678",
  "labelType": "CARTON",
  "huId": "7f5b4e1a-7c21-4b6f-a820-9b34f09f22c1",
  "partNo": "ABC-001",
  "lotNo": "26A12001",
  "quantity": "100",
  "uom": "PCS",
  "site": "HN",
  "issuedAt": "2026-12-19T10:15:00Z",
  "packageSpec": {
    "code": "PK-ABC-100",
    "version": "3"
  }
}
```

Quy tắc serialize:

- Quantity là decimal string theo invariant culture, không dùng dấu phân cách hàng nghìn; ví dụ `"100"`, `"12.5"`. Không làm tròn khi serialize.
- Uom là mã đơn vị chuẩn có mapping được công bố; không dùng chuỗi hiển thị tùy ngôn ngữ làm khóa.
- Date/time dùng ISO 8601 UTC.
- Field name và casing là contract, không tự đổi theo convention của từng ngôn ngữ.
- Consumer phải từ chối hoặc đánh dấu unknown version nếu không hỗ trợ schema version; không được tự parse gần đúng.
- Có thể thêm optional fields ở minor-compatible version theo quy tắc schema; thay đổi semantics/breaking fields phải tăng major schema version.

### 4.3. Bảo vệ tính toàn vẹn

QR là dữ liệu có thể bị chụp ảnh, sao chép hoặc in giả. Vì vậy:

- Không nhúng password, access token, API key, secret hoặc private signing key vào QR.
- API vẫn phải xác thực và phân quyền; biết LabelId không đồng nghĩa có quyền xem tồn, đơn hàng hay dữ liệu nhạy cảm.
- Có thể bổ sung signature để phát hiện payload bị sửa (ví dụ Ed25519 hoặc HMAC). Thuật toán, key-id, canonicalization và signature version phải được định nghĩa rõ trước khi triển khai. Secret/private key chỉ lưu ở service bảo vệ.
- QR signature không ngăn được việc photocopy tem. Chống tem copy cần API kiểm tra trạng thái, scan event, kiểm soát duplicate/replay và quy trình vận hành.
- Không đưa vị trí hiện tại vào snapshot như một sự thật động. Nếu in location-at-issue, phải ghi rõ đó là vị trí tại thời điểm phát hành.

## 5. Nội dung in trên tem

### 5.1. Tem CARTON

Thông tin bắt buộc nhìn thấy bằng mắt:

- Tiêu đề loại tem: CARTON / BOX.
- LabelId (in dạng text để nhập/đối chiếu thủ công).
- PartNo.
- LOT No.
- Quantity + Uom.
- Site.
- QR FVN3.

Thông tin bổ sung theo nghiệp vụ: mô tả hàng, ngày sản xuất, hạn dùng, PackageSpecCode, số PO/lệnh sản xuất. Chỉ in trường có nguồn dữ liệu xác thực.

Ví dụ tem carton:

```text
┌──────────────────────────────────────────────┐
│                 FVN - CARTON                 │
│ PartNo : ABC-001                             │
│ LOT    : 26A12001                            │
│ Qty    : 100 PCS                             │
│ Site   : HN                                  │
│ LabelId: 01JQ8X7K2M9ABCDEF012345678          │
│             [ QR FVN3 PAYLOAD ]              │
└──────────────────────────────────────────────┘
```

Người dùng đọc được LOT và số lượng trực tiếp từ tem; không cần API để biết carton chứa mã hàng/LOT/số lượng nào tại thời điểm phát hành.

### 5.2. Tem PALLET

Tem pallet có:

- Tiêu đề PALLET / CASE.
- LabelId.
- PartNo, LotNo, tổng Quantity + Uom, Site trong invariant hiện tại.
- QR FVN3.
- Có thể có số pallet/packing reference hiển thị; không dùng số thứ tự này làm định danh duy nhất.

Ví dụ: pallet P chứa 10 carton cùng LOT 26A12001, mỗi carton 100 PCS. Tem pallet hiển thị LOT 26A12001 và tổng 1,000 PCS. API trả danh sách 10 carton con.

Nếu pallet chứa nhiều LOT trong một thiết kế tương lai được duyệt, tem phải in rõ `MULTI-LOT`; không được in LOT đầu tiên hoặc LOT chiếm đa số như thể đó là LOT duy nhất. Payload pallet chỉ định danh pallet và manifest LOT phải được truy xuất qua API (hoặc manifest offline có version/chữ ký nếu có yêu cầu riêng). Đây không phải khả năng được bật trong chuẩn hiện tại.

## 6. Quan hệ PALLET – CARTON

Mô hình vật lý:

```text
Site HN
└── PALLET P-001 (LabelId: LP-001)
    ├── CARTON C-001 (LabelId: LC-001, LOT A, 100 PCS)
    ├── CARTON C-002 (LabelId: LC-002, LOT A, 100 PCS)
    └── CARTON C-003 (LabelId: LC-003, LOT A, 100 PCS)
```

- Một pallet chứa nhiều carton.
- Một carton chỉ có một parent pallet hiện tại trong cùng thời điểm.
- Pack/unpack thay đổi cạnh quan hệ cha-con, không thay đổi LabelId carton.
- Lịch sử quan hệ cha-con phải lưu theo event/effective period; không ghi đè khiến mất dấu carton từng nằm trên pallet nào.
- Tổng quantity pallet là tổng quantity carton con hợp lệ; không dùng số tổng ở pallet làm nguồn tồn độc lập.
- Không được pack carton khác Site/PartNo/LOT vào pallet theo invariant một LOT/HU hiện tại.

## 7. Tách và gộp chuẩn

Mọi module phải gọi chung HandlingUnitLifecycle/Operation service và chứng từ HU chuẩn. Không module nào tự viết SQL split/merge hoặc tự cấp số tem riêng.

### 7.1. Tách carton (CARTON SPLIT)

Ví dụ: carton C-001 chứa 100 PCS LOT A.

Người dùng tách thành 60 PCS và 40 PCS:

| HU | Trước thao tác | Sau thao tác |
|---|---:|---|
| C-001 | 100 PCS | RETIRED |
| C-NEW-1 | — | 60 PCS, LabelId mới |
| C-NEW-2 | — | 40 PCS, LabelId mới |

Điều kiện:

- 60 + 40 = 100.
- Cùng Site, PartNo, MaterialLotId và Uom.
- Hai carton mới có LabelId/QR mới; QR nguồn không được sửa hoặc tái sử dụng.
- Nếu chỉ thay đổi bao gói vật lý mà không đổi nội dung carton, dùng pack/unpack chứ không gọi split.
- Nếu split làm hàng thực sự chuyển Location, phải có inventory movement tương ứng; split thuần bao gói tại cùng Location không tự tạo tăng/giảm tồn.

### 7.2. Gộp carton (CARTON MERGE)

Ví dụ: hai carton cùng LOT A:

- C-101: 40 PCS
- C-102: 60 PCS

Gộp thành carton mới C-103: 100 PCS.

C-101 và C-102 chuyển RETIRED; C-103 nhận LabelId mới. Tổng số lượng LOT A trước/sau vẫn là 100 PCS.

Không cho gộp khác Site, PartNo, MaterialLotId hoặc Uom. Nếu yêu cầu lấy hàng từ nhiều LOT, chứng từ xử lý nhiều HU riêng, mỗi HU giữ LOT của nó.

### 7.3. Tách pallet (PALLET SPLIT)

Ví dụ pallet P-001 có 10 carton cùng LOT A. Tách thành P-002 chứa 6 carton và P-003 chứa 4 carton:

- P-001 chuyển RETIRED.
- P-002 và P-003 nhận LabelId mới.
- 10 carton con giữ nguyên LabelId và nội dung.
- Chỉ quan hệ parent-child được phân bổ lại.
- Tổng quantity pallet trước/sau bằng nhau; inventory không thay đổi nếu không có movement.

### 7.4. Gộp pallet (PALLET MERGE)

Ví dụ P-010 có 4 carton, P-011 có 6 carton, cùng Site/PartNo/LOT. Tạo P-012 có 10 carton:

- P-010/P-011 RETIRED.
- P-012 nhận LabelId mới.
- LabelId carton không thay đổi.
- Lịch sử quan hệ cha-con cũ được giữ; quan hệ hiện tại trỏ tới P-012.

### 7.5. Ghi sổ, retry và concurrency

Split/merge phải:

- Có DRAFT → validate → print output labels → confirm print → POST.
- Chỉ POST khi các tem đầu ra đã in thành công theo policy.
- Nếu chưa in thành công, hủy DRAFT; HU nguồn vẫn nguyên vẹn.
- Nếu POST thất bại sau khi in, retry cùng idempotency key phải tiếp tục cùng operation/output, không tạo HU/LabelId mới.
- Dùng transaction, row/version lock hoặc cơ chế concurrency tương đương để ngăn hai người cùng tách/gộp một HU.
- Kiểm tra trạng thái nguồn, Site, PartNo, LOT, Uom, quantity, quyền, claim/reservation/hold và trạng thái giao hàng.
- Ghi event nguồn/đầu ra và lineage; không delete lịch sử.
- Đối soát tổng quantity theo từng LOT trước/sau.

## 8. Tồn kho: ví dụ chứng minh không đếm carton thành tồn

Giả sử tồn LOT A tại Site HN, Location WH01 là 1,000 PCS.

| Thao tác | HU/carton | InventoryBalance LOT A |
|---|---|---:|
| Nhập kho 1,000 PCS | Chưa chia carton | 1,000 |
| Đóng 10 carton × 100 | 10 carton | 1,000 |
| Tách carton 100 thành 60 + 40 | 11 carton hoạt động sau khi retire nguồn | 1,000 |
| Gộp hai carton 40 + 60 thành 100 | 10 carton hoạt động tương đương | 1,000 |
| Chuyển 200 PCS từ WH01 sang WH02 | Theo movement ledger | WH01 800; WH02 200 |

Các thao tác bao gói không tự sinh bút toán nhập/xuất. Chỉ khi hàng thực sự đổi Location, được nhận, xuất giao, tiêu hao, trả hàng hoặc điều chỉnh tồn thì inventory ledger mới ghi movement tương ứng.

Đối soát bắt buộc: tổng quantity HU đang hoạt động theo LOT/Location phải khớp phần tồn có quản lý HU theo chính sách; phần hàng chưa đóng gói phải được biểu diễn riêng, không được ép tạo carton giả.

## 9. Lifecycle và print status

Hai trục trạng thái độc lập:

**Lifecycle/business state** (ví dụ): DRAFT, AWAITING_RECEIPT, IN_STOCK, RESERVED, HOLD, SHIPPED, CONSUMED, RETIRED, VOID, LEGACY_UNCLASSIFIED. Chỉ dùng các state được lifecycle transition matrix cho phép.

**Print state**: REQUESTED, PRINTED, FAILED, CANCELLED, REPRINT (REPRINT là loại sự kiện/yêu cầu in, không phải lifecycle state của HU).

Quy tắc:

- REPRINT giữ nguyên LabelId và payload. Mỗi lần in có print event, lý do và disposition của tem cũ.
- RETIRED nghĩa là HU/tem nguồn đã được thay thế bởi thao tác có lineage; không có nghĩa hàng đã bị hủy.
- VOID là hủy theo nghiệp vụ; không xóa identity hoặc lịch sử.
- SHIPPED/CONSUMED không được coi tương đương RETIRED.
- Hủy DRAFT chưa ghi sổ không làm thay đổi tồn hoặc lifecycle nguồn.
- Hoàn tác nghiệp vụ đã POST phải là reversal event/chứng từ có liên kết, không xóa record cũ.
- Tem terminal không được in lại nếu policy không cho phép; scan phải trả trạng thái terminal và hướng dẫn tra cứu replacement.

## 10. API contract cho hệ thống ngoài

### 10.1. Resolve tem

Request:

```http
GET /api/v1/labels/01JQ8X7K2M9ABCDEF012345678
Authorization: Bearer <access-token>
Accept: application/json
```

Response minh họa:

```json
{
  "schema": "urn:fvn:pctp:label-resolve",
  "version": "1.0",
  "labelId": "01JQ8X7K2M9ABCDEF012345678",
  "labelType": "CARTON",
  "partNo": "ABC-001",
  "lotNo": "26A12001",
  "quantity": "100",
  "uom": "PCS",
  "site": "HN",
  "lifecycleState": "IN_STOCK",
  "currentLocation": {
    "warehouse": "WH01",
    "location": "A-01-02"
  },
  "parentLabelId": "01JQ8X7PARENT0000000000000",
  "childLabelIds": [],
  "replacedByLabelIds": [],
  "issuedAt": "2026-12-19T10:15:00Z",
  "updatedAt": "2026-12-19T11:20:00Z"
}
```

### 10.2. History

`GET /api/v1/labels/{labelId}/history` trả timeline có phân trang, tối thiểu eventId, eventType, occurredAt, sourceLabelIds, outputLabelIds, quantity, actor/reference theo quyền. Không trả dữ liệu cá nhân/đơn hàng nhạy cảm nếu caller không có scope.

### 10.3. API rules

- HTTPS only; authentication và authorization theo client, Site và resource scope.
- Audit log cho resolve/history nếu yêu cầu bảo mật.
- Rate limit, pagination, correlation ID và error contract ổn định.
- Version API độc lập với version payload QR; không âm thầm đổi nghĩa field.
- Trả 404 khi LabelId không tồn tại hoặc policy chọn che giấu tài nguyên; trả trạng thái terminal/replaced khi caller có quyền.
- API không sửa payload snapshot; API phản ánh lifecycle/current location.
- Không cung cấp database credentials hoặc yêu cầu hệ thống ngoài truy cập SQL trực tiếp.

## 11. Tương thích QR legacy

Repo đang có nhiều grammar lịch sử. Phải phân biệt rõ, không gom tất cả vào một parser LOT|STT:

| QR family | Vai trò | Quy định |
|---|---|---|
| `FVN1|` / `FVN|LOT|STT` | Tem LOT linh kiện/canonical cũ | Giữ parser legacy và mapping đã xác minh |
| `FVNFG|LOT|STT` | Tem LOT thành phẩm | Giữ parser legacy |
| `FVNWIP|LOT|STT` | Tem WIP | Giữ parser legacy |
| `FVN-HU:<GUID>` | HU FG legacy | Resolve qua registry/mapping |
| `FVN2|PalletNo` | QR pallet legacy | Grammar pallet riêng |
| `FVN2|LabelCode|LOT|OperationNo` | QR công đoạn legacy | Grammar công đoạn riêng |
| `FVNG|<id>` | Tham chiếu bản ghi ghép LOT cũ | Chỉ đọc/tra cứu; không phát mới |
| `GH-...` | Mã LOT nghiệp vụ ghép | Giá trị LOT, không phải prefix QR |
| Customer QR | Tem khách hàng | Theo cấu hình khách hàng, router riêng |
| `FVN3|` | QR Hybrid canonical mới | Chỉ phát sau khi cutover được duyệt |

Registry phải route đúng family trước khi parse chi tiết. Không tự chuyển tem cũ sang LabelId mới bằng cách đoán chuỗi. Chỉ tạo mapping legacy → canonical khi có bằng chứng khách quan, source key, timestamp và trạng thái xác minh.

Tem cũ vẫn phải đọc được trong thời gian còn lưu hành. Ngừng phát alias cũ và ngừng đọc alias cũ là hai quyết định khác nhau; chỉ ngừng đọc sau khi tem vật lý hết vòng đời và đã đối soát.

## 12. Kiến trúc dịch vụ dùng chung

Mọi module gọi một cổng nghiệp vụ chung:

- LabelIdentityService / QrIdentityAllocator: cấp LabelId, encode/decode payload, idempotency.
- HandlingUnitLifecycleService: Create, Pack, Unpack, Split, Merge, Seal, Void, Resolve.
- PackagingSpecService: resolve version/effective date và snapshot quy cách.
- LabelPrintService: ORIGINAL, REPRINT, print status, print audit.
- HandlingUnitOperationService: DRAFT, validate, create output, post/cancel, concurrency.
- LabelQuery/API service: resolve và history cho client ngoài.
- Inventory integration: chỉ ghi movement khi phát sinh biến động vật lý tồn kho; không coi split/merge thuần bao gói là movement.

SQL là lớp bảo vệ cuối cùng cho uniqueness, invariant một LOT/HU, transaction, idempotency và lifecycle transitions. C# validation giúp trải nghiệm người dùng nhưng không thay thế SQL guard.

Không được có module tự phát QR bằng counter riêng sau cutover. Tất cả writer phải đi qua shared allocator.

## 13. Security, vận hành và quan sát

- Chỉ role được phân quyền mới được cấp tem, split/merge, void hoặc xem history.
- Ghi audit actor, workstation/client, timestamp, reason, source document, idempotency key và outcome.
- Duplicate scan phải được phân biệt với duplicate stock posting; quét lại để tra cứu không được tự tạo giao dịch.
- Theo dõi metric: số ORIGINAL/REPRINT, QR invalid/unknown version, duplicate/replay, API failures, split/merge failures, HU/LOT reconciliation variance.
- Có quy trình tem mất/rách, tem in lỗi, tem photocopy, tem bị thu hồi và thiết bị offline.
- Không coi việc scan thành công là bằng chứng hàng còn tồn hoặc còn được phép giao; luôn kiểm tra lifecycle và inventory eligibility.

## 14. Acceptance tests bắt buộc

1. Tạo CARTON: LabelId duy nhất, payload decode offline đúng PartNo/LOT/Qty/Uom/Site.
2. Tạo PALLET: resolve đúng loại và tổng quantity; API liệt kê đúng carton con.
3. Scan carton: không gọi API vẫn nhận diện được snapshot cơ bản.
4. API resolve: trả LifecycleState/current location theo quyền.
5. API history: trả đúng lineage và event timeline.
6. ORIGINAL retry cùng idempotency key không tạo LabelId/HU thứ hai.
7. REPRINT giữ nguyên LabelId và payload; print event mới có reason.
8. Carton split: nguồn RETIRED, output LabelId mới, tổng Qty bảo toàn.
9. Carton merge cùng LOT: nguồn RETIRED, output LabelId mới, tổng Qty bảo toàn.
10. Merge khác LOT bị từ chối trong invariant hiện tại.
11. Pallet split: carton LabelId giữ nguyên, pallet output LabelId mới.
12. Pallet merge: carton LabelId giữ nguyên, pallet output LabelId mới.
13. Pack/unpack chỉ thay parent-child, không đổi carton LabelId.
14. Cancel DRAFT không đổi lifecycle/tồn nguồn.
15. Retry POST cùng idempotency key không tạo output/ledger duplicate.
16. Hai user thao tác đồng thời trên cùng HU không thể cùng ghi sổ thành công.
17. Location move tạo inventory movement và cập nhật current location đúng.
18. VOID/RETIRED scan trả đúng terminal/replacement state.
19. Legacy FVN1/FVNFG/FVNWIP/FVN-HU/FVN2/FVNG/customer grammar được route đúng.
20. Unknown schema version, malformed Base64URL/JSON, quantity invalid hoặc signature invalid bị từ chối/cảnh báo theo policy.
21. Inventory reconciliation theo Site + Location + LOT không bị thay đổi bởi split/merge thuần bao gói.
22. Carton/pallet label in ra có text fields khớp payload; không in nhầm LOT đại diện.

## 15. Triển khai và cutover

### Phase A — Audit

- Inventory mọi QR writer/parser, printer, report layout, SQL procedure, trigger, job và external consumer.
- Phân loại reader/writer/legacy-only; không bật FVN3 khi còn writer không qua allocator.
- Xác minh schema hiện tại, constraints, lifecycle, label print history, HU content và API hosting.

### Phase B — Contract and implementation

- Chốt JSON schema/version, LabelId format, Base64URL canonicalization và signature policy.
- Implement encoder/decoder + registry; contract tests độc lập.
- Implement API resolve/history với authentication/authorization.
- Chuẩn hóa label layout CARTON/PALLET; kiểm tra QR density và khả năng đọc trên scanner thực tế.

### Phase C — Data and service integration

- Rà soát unique constraint LabelId, mapping legacy, idempotency và event lineage.
- Nối tất cả module vào shared allocator/lifecycle/print service.
- Không tự thêm bảng nếu bảng hiện có đáp ứng; migration phải forward-only hoặc có rollback đã xác minh.
- Bảo đảm inventory ledger tách biệt với packaging operations.

### Phase D — Controlled rollout

- Deploy parser FVN3 trước trên tất cả client cần scan.
- Chạy test trên DB disposable/copy, không chạy thẳng production.
- Bật phát hành từng loại sau preflight; in sample, scan ở mọi workflow, kiểm tra API và reconciliation.
- Giữ legacy readers đến khi tem vật lý cũ hết vòng đời.
- Không tuyên bố production-ready chỉ dựa vào build/unit test; cần SQL integration và Windows UI journey.

### Phase E — Acceptance and operations

- Chạy toàn bộ acceptance tests mục 14.
- Lưu kết quả SQL, build, test, scan/printer và reconciliation làm evidence.
- Ban hành SOP cho kho, sản xuất, giao hàng và IT.
- Chỉ sau khi nghiệm thu mới khóa writer legacy và lên lịch dừng đọc alias.

## 16. Quyết định kiến trúc đã chốt

| Chủ đề | Quyết định |
|---|---|
| Chuẩn QR mới | QR Hybrid, envelope FVN3 (đề xuất canonical) |
| Payload QR | Schema/version + LabelId + type + PartNo + LOT + Qty + Uom + Site + issued time |
| API | Resolve + History, có authz |
| Định danh tem | LabelId toàn cục, bất biến, không tái sử dụng |
| In lại | Giữ nguyên LabelId/payload |
| Carton split/merge | Nguồn RETIRED, output LabelId mới |
| Pallet split/merge | Pallet output ID mới; carton ID giữ nguyên |
| Inventory | Site + Location + LOT; packaging không tự thay đổi tồn |
| HU content | Một Site + PartNo + MaterialLotId trong phiên bản hiện tại |
| Pallet multi-LOT | Chưa cho phép; cần ADR/thiết kế mới |
| Legacy | Đọc tương thích qua registry; không tự đoán mapping |
| Phạm vi | Dùng chung cho linh kiện, WIP, FG và workflow có HU |

## 17. Tài liệu liên quan

Tài liệu này là chuẩn nghiệp vụ/kiến trúc có thẩm quyền cao nhất về tem và LabelId. Các tài liệu kỹ thuật khác chỉ mô tả trạng thái triển khai, kiểm thử hoặc dữ liệu legacy; nếu mâu thuẫn với tài liệu này thì phải cập nhật tài liệu kỹ thuật, không tự tạo một chuẩn tem thứ hai.

- `docs/TEM_STANDARD.md`: trang điều hướng ngắn tới chuẩn này.
- `docs/architecture/HANDLING_UNIT_LIFECYCLE.md`: chi tiết lifecycle/operation; phải phù hợp các invariant tại đây.
- `docs/QR_PREFIX_CUTOVER_STATUS.md`: trạng thái triển khai prefix/allocator, không phải nơi định nghĩa payload canonical.
- Các catalogue/audit/acceptance theo module: bằng chứng kỹ thuật, không phải chuẩn nghiệp vụ thay thế.
