# FVN Universal Label Standard — QR Hybrid

> **ĐÂY LÀ TÀI LIỆU CHUẨN DUY NHẤT (Single Source of Truth)** cho định danh, QR, nội dung tem, đóng gói, split/merge và vòng đời tem CARTON/PALLET dùng chung trong hệ sinh thái FVN. Đây là contract độc lập với PCTP, không phải chuẩn tem riêng của một ứng dụng.
>
> Trạng thái: **Architecture decision approved — implementation pending**. Đây là hợp đồng mục tiêu duy nhất. Không duy trì, đọc, phát hành hoặc chuyển đổi tương thích bất kỳ grammar tem/QR PCTP cũ nào. Khi triển khai chuẩn này, các QR PCTP cũ không thuộc contract mới và phải bị từ chối.

## 1. Mục tiêu và phạm vi

FVN là **chuẩn định danh và trao đổi dữ liệu tem dùng chung**, không thuộc riêng PCTP. PCTP, MES, WMS, ERP và ứng dụng đối tác có thể cùng đọc và sử dụng tem FVN nếu tuân thủ contract và được cấp quyền phù hợp.

Cần phân biệt rõ ba lớp:

1. **FVN Label Standard (tài liệu này):** quy định cấu trúc QR, LabelId, snapshot, loại tem, quy tắc đóng gói và lifecycle. Chuẩn không yêu cầu consumer phải biết cấu trúc database hay code nội bộ PCTP.
2. **FVN Label Service:** dịch vụ dùng chung quản lý định danh và là nguồn xác thực trạng thái tem hiện tại. Dịch vụ cung cấp API ổn định cho các ứng dụng; các consumer không truy cập trực tiếp database của PCTP hoặc database nội bộ của dịch vụ.
3. **Consumer applications:** PCTP WinForms, MES, WMS, ERP hoặc ứng dụng bên ngoài. Các ứng dụng có thể tự giải mã QR offline; khi cần dữ liệu động hoặc thực hiện nghiệp vụ thì gọi API của FVN Label Service theo quyền.

PCTP có thể là ứng dụng đầu tiên triển khai và vận hành FVN Label Service. Tuy nhiên, service phải có ranh giới API, contract và nghiệp vụ độc lập với PCTP để có thể triển khai cùng máy chủ ban đầu rồi tách sang máy chủ riêng mà không đổi QR hoặc cách tích hợp.

Mọi hệ thống phát hành hoặc thay đổi trạng thái tem phải đi qua FVN Label Service (hoặc các command API được service ủy quyền); consumer chỉ đọc snapshot không được tự cấp LabelId hay tự sửa trạng thái.

Chuẩn phải đáp ứng:
1. Tem giấy thể hiện rõ PartNo, LOT, Quantity/Uom, loại bao bì và LabelId.
2. QR chứa snapshot cơ bản, có thể đọc offline.
3. Khi online, FVN Label Service API cung cấp lifecycle, vị trí hiện tại, quan hệ bao gói và lịch sử theo quyền.
4. Inventory được quản lý theo Site + Location + LOT; carton/tem là đơn vị truy xuất và đóng gói, không phải sổ tồn độc lập.

Phạm vi gồm tem CARTON/BOX và PALLET/CASE, ORIGINAL/REPRINT, pack/unpack, split/merge, void, giao hàng và truy xuất lineage. Tem khách hàng là dữ liệu/định dạng riêng theo yêu cầu khách hàng; không phải một chuẩn QR PCTP thứ hai và không được làm thay đổi contract LabelId nội bộ.

## 2. Nguyên tắc dữ liệu

### 2.1. Inventory và Handling Unit
Nguồn sự thật tồn kho là inventory ledger/balance theo Site, Location, MaterialLotId/LOT, PartNo, Quantity, Uom và InventoryStatus. HU mô tả đơn vị bao gói, không phải kho hoặc LOT mới. LabelId, HandlingUnitId và LotNo là ba định danh khác nhau.

### 2.2. Invariant một HU – một LOT
- Một HU chỉ có một Site, một PartNo và một MaterialLotId.
- Một pallet chỉ chứa carton cùng Site + PartNo + LOT.
- Một chứng từ có thể xử lý nhiều LOT bằng nhiều HU riêng biệt; không gộp khác LOT vào một HU.
- Multi-LOT HU/pallet không được hỗ trợ trong chuẩn này. Không bật bằng feature flag hoặc nới constraint.

### 2.3. Quy cách đóng gói
PackagingSpec là master có Code, Version, effective dates, Site/phạm vi áp dụng, PartNo, UnitsPerCarton, CartonsPerPallet, Uom và chính sách partial. Phải audit cấu hình hiện có (ví dụ MinCloseQty/MaxCloseQty) trước khi tạo master trùng. Khi tạo HU, lưu snapshot PackageSpecCode/Version và quantity thực tế; thay đổi master không hồi tố tem đã phát hành.

## 3. Universal Label Identity

LabelId là định danh toàn cục, bất biến của một lần phát hành tem:
- Duy nhất trong PCTP và tích hợp; không tái sử dụng dù HU VOID, RETIRED, SHIPPED hay CONSUMED.
- Không chứa ý nghĩa nghiệp vụ bắt buộc; không parse LOT/Qty từ LabelId.
- Cấp phát qua shared allocator, có unique constraint và idempotency.
- Dùng ULID hoặc UUID chuẩn; chốt casing/encoding nhất quán trước implementation.

| Trường | Ý nghĩa | Khi split/merge |
|---|---|---|
| LabelId | Danh tính tem | HU đầu ra nhận ID mới |
| HandlingUnitId | Khóa HU nội bộ | HU đầu ra nhận ID mới |
| LotNo/MaterialLotId | Danh tính LOT | Không đổi nếu chỉ đổi bao gói |
| PartNo | Mã hàng | Không đổi trong một HU |
| PackageSpecCode/Version | Snapshot quy cách | Giữ theo lần đóng gói |
| ParentLabelId | Quan hệ cha hiện tại | Thay đổi, có lưu event history |

## 4. QR Hybrid — contract duy nhất

QR dùng envelope **FVN|** + JSON UTF-8 Base64URL không padding. Payload khai báo `schema: "FVN"` và `version: 3`. Tiền tố xác định họ định dạng; schema/version bên trong xác định contract dữ liệu. Parser dùng chung chỉ chấp nhận đúng envelope/schema/version đã công bố; không fallback, không đoán grammar.

### 4.1. Snapshot bất biến trong QR
Gồm schema, version, LabelId, LabelCategory (COMPONENT/WIP/FG), LabelType (CARTON/PALLET), PartNo, LotNo, Quantity, Uom và Site. IssuedAt và PackageSpec Code/Version có thể được bổ sung theo phiên bản contract khi được đặc tả.

### 4.2. Dữ liệu động từ API
LifecycleState, CurrentLocation, ParentLabelId/ChildLabelIds, lịch sử operation, replacement lineage và thông tin tồn kho theo quyền. QR offline chỉ cung cấp snapshot; không thể tự cập nhật trạng thái.

### 4.3. Ví dụ payload

QR text có dạng:

```text
FVN|<Base64URL(JSON)>
```

JSON sau khi decode:

```json
{
  "schema": "FVN",
  "version": 3,
  "labelId": "01J...",
  "labelCategory": "COMPONENT",
  "labelType": "CARTON",
  "partNo": "ABC001",
  "lotNo": "LOT20261219",
  "quantity": 100,
  "uom": "PCS",
  "site": "FVN"
}
```

Quy ước:
- `schema` phải bằng `FVN`; `version` là số nguyên `3` trong contract này.
- `labelCategory` nhận một trong các giá trị `COMPONENT`, `WIP`, `FG`.
- `labelType` mô tả hình thức Handling Unit, ví dụ `CARTON` hoặc `PALLET`; không thay thế `labelCategory`.
- `quantity` là JSON number theo quy tắc decimal của contract; `uom` là mã đơn vị chuẩn.
- Tên field và casing là contract. Consumer không hỗ trợ schema/version phải từ chối, không parse gần đúng.
- Không nhúng token, password, API key hoặc private key vào QR. Có thể bổ sung signature để phát hiện sửa payload; key chỉ ở server. Signature không chống photocopy, do đó API vẫn phải kiểm tra trạng thái và duplicate/replay.


## 5. Nội dung tem in

### 5.1. CARTON
Bắt buộc: tiêu đề CARTON/BOX, LabelId, PartNo, LOT, Quantity + Uom, Site và QR FVN.

```text
┌──────────────────────────────────────────────┐
│                 FVN - CARTON                 │
│ PartNo : ABC-001                             │
│ LOT    : 26A12001                            │
│ Qty    : 100 PCS                             │
│ Site   : HN                                  │
│ LabelId: 01JQ8X7K2M9ABCDEF012345678          │
│                 [ QR FVN ]                  │
└──────────────────────────────────────────────┘
```

### 5.2. PALLET
Bắt buộc: tiêu đề PALLET/CASE, LabelId, PartNo, LOT, tổng Quantity + Uom, Site và QR FVN. Ví dụ 10 carton × 100 PCS cùng LOT A tạo pallet hiển thị 1,000 PCS; API trả 10 carton con. Không in LOT đại diện cho nhiều LOT vì multi-LOT không được phép.

## 6. Quan hệ PALLET – CARTON

```text
Site HN
└── PALLET P-001 (LabelId: LP-001)
    ├── CARTON C-001 (LabelId: LC-001, LOT A, 100 PCS)
    ├── CARTON C-002 (LabelId: LC-002, LOT A, 100 PCS)
    └── CARTON C-003 (LabelId: LC-003, LOT A, 100 PCS)
```

Một pallet chứa nhiều carton; một carton chỉ có một parent pallet hiện tại. Pack/unpack chỉ thay đổi quan hệ cha-con, không đổi LabelId carton. Lưu đầy đủ event/effective history. Tổng quantity pallet được tính từ carton con hợp lệ, không phải tồn độc lập.

## 7. Split/Merge chuẩn

Mọi module gọi chung HandlingUnitOperation/Lifecycle service. Không module nào tự viết SQL split/merge hoặc tự cấp LabelId.

### 7.1. Carton split
C-001 có 100 PCS LOT A, split thành 60 và 40:
- C-001 chuyển RETIRED.
- C-NEW-1 và C-NEW-2 có HU/LabelId mới, lần lượt 60 và 40 PCS.
- Cùng Site, PartNo, LOT, Uom; 60 + 40 = 100.
- Split thuần bao gói không thay đổi inventory. Nếu hàng thực sự đổi Location thì ghi inventory movement.

### 7.2. Carton merge
C-101 có 40 PCS và C-102 có 60 PCS cùng LOT A. Hai nguồn RETIRED; C-103 mới nhận LabelId mới và 100 PCS. Từ chối khác Site, PartNo, LOT hoặc Uom.

### 7.3. Pallet split
P-001 có 10 carton; split thành P-002 có 6 carton và P-003 có 4 carton. P-001 RETIRED; hai pallet mới nhận LabelId mới; carton giữ nguyên LabelId; chỉ quan hệ cha-con thay đổi.

### 7.4. Pallet merge
P-010 có 4 carton, P-011 có 6 carton cùng Site/PartNo/LOT. P-010/P-011 RETIRED; P-012 nhận LabelId mới; carton giữ nguyên LabelId và lineage được lưu.

### 7.5. Transaction và retry
Operation theo DRAFT → validate → create outputs → print → POST. Cancel DRAFT không thay đổi nguồn. Retry cùng idempotency key tiếp tục đúng operation, không tạo output trùng. Dùng transaction/concurrency lock, kiểm tra lifecycle, quyền, reservation/hold và quantity. POST reversal phải là event/chứng từ reversal, không xóa lịch sử.

## 8. Inventory — ví dụ

LOT A tại HN/WH01 có 1,000 PCS:

| Thao tác | HU/carton | Inventory LOT A |
|---|---:|---:|
| Nhập kho 1,000 PCS | Chưa đóng gói | 1,000 |
| Đóng 10 carton × 100 | 10 carton | 1,000 |
| Split carton 100 thành 60 + 40 | 11 carton hoạt động, nguồn retired | 1,000 |
| Merge 40 + 60 thành 100 | 10 carton hoạt động tương đương | 1,000 |
| Chuyển 200 PCS WH01 → WH02 | Movement ledger | WH01 800; WH02 200 |

Chỉ receipt, shipment, consumption, adjustment hoặc physical location move tạo inventory movement. Hàng chưa đóng gói được quản lý riêng, không tạo carton giả. Đối soát HU active theo LOT/Location với phần tồn được quản lý bằng HU.

## 9. Lifecycle và Print State

Hai trục độc lập:
- Lifecycle/business: DRAFT, AWAITING_RECEIPT, IN_STOCK, RESERVED, HOLD, SHIPPED, CONSUMED, RETIRED, VOID. Chỉ transition được định nghĩa trong state matrix.
- Print: REQUESTED, PRINTED, FAILED, CANCELLED; REPRINT là print event/type, không phải lifecycle state.

REPRINT giữ nguyên LabelId và payload, tạo print event mới kèm reason. RETIRED là HU nguồn đã được thay thế; VOID không xóa identity/history. SHIPPED/CONSUMED khác RETIRED. Terminal label scan phải trả trạng thái terminal/replacement; không tái sử dụng LabelId.

## 10. FVN Label Service API — tích hợp đa hệ thống

### 10.1. Vai trò và ranh giới

API trong tài liệu này là **API của FVN Label Service**, không mặc định là API nội bộ của PCTP. PCTP chỉ là một consumer/ứng dụng vận hành service. MES, WMS, ERP hoặc hệ thống đối tác có thể gọi cùng contract mà không cần kết nối trực tiếp vào database hay phụ thuộc cấu trúc nội bộ PCTP.

Service là nguồn xác thực tập trung cho trạng thái tem hiện tại, quan hệ HU và lịch sử. Database là chi tiết triển khai phía service; không công bố SQL connection hoặc quyền truy cập database cho consumer.

### 10.2. Hai cách sử dụng tem

- **Đọc offline:** consumer giải mã FVN QR và sử dụng snapshot bất biến (LabelId, LabelType, PartNo, LotNo, Quantity, Uom, Site, IssuedAt, PackageSpec). Không cần kết nối PCTP hoặc Label Service để đọc các trường này.
- **Resolve online:** consumer gọi FVN Label Service để xác minh tem còn hiệu lực và lấy LifecycleState, CurrentLocation, Parent/Children, replacement lineage, history hoặc thông tin inventory được phép xem. Snapshot QR không thay thế xác minh online.

Nếu service không khả dụng, consumer có thể hiển thị snapshot nhưng phải đánh dấu trạng thái là **chưa xác minh**. Không được suy luận tem vẫn active, vẫn ở vị trí cũ hoặc cho phép nghiệp vụ ghi tồn/chuyển kho chỉ dựa trên QR offline.

### 10.3. Endpoint đọc

Resolve: `GET /api/v1/labels/{labelId}`

History: `GET /api/v1/labels/{labelId}/history`

Các endpoint được expose bởi FVN Label Service. Hostname/base URL được cấu hình theo môi trường (LAN/VPN/đối tác), không hard-code hostname PCTP vào QR hoặc client. API versioning độc lập với QR schema versioning.

### 10.4. Response resolve

Response resolve minh họa:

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
  "currentLocation": { "warehouse": "WH01", "location": "A-01-02" },
  "parentLabelId": "01JQ8X7PARENT0000000000000",
  "childLabelIds": [],
  "replacedByLabelIds": [],
  "issuedAt": "2026-12-19T10:15:00Z",
  "updatedAt": "2026-12-19T11:20:00Z"
}
```

API dùng HTTPS, authentication/authorization theo client/Site/resource scope, audit, rate limit, pagination, correlation ID và error contract ổn định. Không cho consumer truy cập SQL trực tiếp. Biết LabelId không đồng nghĩa có quyền xem dữ liệu.

### 10.5. Command API và quyền sở hữu nghiệp vụ

Các thao tác phát hành, reprint, pack/unpack, split/merge, void hoặc thay đổi lifecycle phải được thực hiện qua command API của FVN Label Service và chịu kiểm tra quyền, idempotency, concurrency và audit. Consumer không được tự tạo LabelId hoặc ghi trạng thái vào database. API command cụ thể sẽ được đặc tả ở giai đoạn thiết kế service; không suy diễn rằng mọi thao tác nghiệp vụ đã được triển khai chỉ vì endpoint resolve đã có trong contract.

## 11. Kiến trúc FVN Label Service dùng chung

### 11.1. Ranh giới kiến trúc

FVN Label Service là logical service độc lập. Ở giai đoạn đầu, service có thể được host cùng máy chủ với PCTP và dùng SQL Server hiện tại; điều đó không làm cho API trở thành API riêng của PCTP. Khi triển khai thực tế cần tách service process/deployment boundary, API contract và quyền truy cập dữ liệu. Consumer chỉ giao tiếp qua API được công bố.

### 11.2. Thành phần nghiệp vụ

- LabelIdentityService/QrIdentityAllocator: cấp LabelId, encode/decode FVN, idempotency.
- HandlingUnitLifecycleService: Create, Pack, Unpack, Split, Merge, Seal, Void, Resolve.
- PackagingSpecService: resolve version/effective date và snapshot.
- LabelPrintService: ORIGINAL, REPRINT, print status/audit.
- HandlingUnitOperationService: DRAFT, validate, create output, POST/cancel, concurrency.
- LabelQuery/API service: resolve/history và command API theo quyền.
- Inventory integration: chỉ ghi movement khi có biến động tồn vật lý.

### 11.3. Quy tắc tích hợp consumer

- Consumer phải dùng đúng FVN schema/version; không tự diễn giải biến thể hoặc tạo QR riêng.
- Consumer được decode snapshot offline mà không cần gọi PCTP.
- Khi cần current state, consumer gọi FVN Label Service; không gọi database PCTP.
- Mỗi consumer có client identity, credential và scope riêng; phân quyền theo Site/resource/operation.
- Không nhúng service URL, credential hoặc secret vào QR.
- API hostname có thể thay đổi theo môi trường; contract và LabelId không thay đổi khi service được tách máy chủ.

SQL bảo vệ uniqueness, one-LOT/HU, transaction, idempotency và lifecycle transitions. C# validation không thay thế SQL guard. Tất cả writer phải qua shared allocator.

## 12. Security và vận hành

Phân quyền cấp tem/split/merge/void/history; audit actor, client/workstation, timestamp, reason, source document, idempotency key và outcome. Duplicate scan không được tự tạo giao dịch. Theo dõi ORIGINAL/REPRINT, QR invalid/unknown version, duplicate/replay, API và operation failures, reconciliation variance. Có SOP cho tem hỏng, in lỗi, photocopy, thu hồi và thiết bị offline.

## 13. Acceptance tests bắt buộc

1. Tạo CARTON, LabelId duy nhất, payload decode offline đúng PartNo/LOT/Qty/Uom/Site.
2. Tạo PALLET và resolve đúng tổng quantity/carton con.
3. Offline scan đọc đúng snapshot.
4. Consumer độc lập giải mã snapshot FVN mà không kết nối PCTP; API FVN Label Service resolve trả lifecycle/current location theo quyền.
5. Consumer gọi FVN Label Service API history và nhận đúng lineage/timeline theo quyền.
6. ORIGINAL retry cùng idempotency key không tạo tem/HU thứ hai.
7. REPRINT giữ nguyên LabelId/payload và ghi print event.
8. Carton split retire nguồn, cấp ID mới, bảo toàn Qty.
9. Carton merge cùng LOT retire nguồn, cấp ID mới, bảo toàn Qty.
10. Merge khác LOT bị từ chối.
11. Pallet split cấp pallet ID mới, carton ID giữ nguyên.
12. Pallet merge cấp pallet ID mới, carton ID giữ nguyên.
13. Pack/unpack chỉ đổi parent-child.
14. Cancel DRAFT không đổi nguồn/tồn.
15. Retry POST không tạo output/ledger duplicate.
16. Concurrent operation trên cùng HU chỉ một giao dịch được POST.
17. Location move tạo inventory movement chính xác.
18. VOID/RETIRED trả terminal/replacement state.
19. QR cũ/unknown prefix bị từ chối; chỉ FVN schema/version được chấp nhận.
20. Malformed Base64URL/JSON, quantity invalid hoặc signature invalid bị từ chối.
21. Split/merge thuần bao gói không đổi inventory.
22. Nội dung tem in khớp payload.

## 14. Kế hoạch triển khai duy nhất

1. Chốt ranh giới FVN Label Service độc lập với PCTP: API contract, service identity, ownership, deployment boundary và database access boundary.
2. Audit toàn bộ QR writer/parser/printer/report/SQL/job/client và loại bỏ mọi đường phát hành/đọc grammar cũ.
2. Chốt schema/version, LabelId format, Base64URL canonicalization và signature policy.
3. Implement FVN encoder/decoder; parser chỉ có một contract FVN, không fallback.
4. Implement FVN Label Service gồm LabelId allocator, lifecycle/operation, packaging spec, print service và API; PCTP là consumer/ứng dụng vận hành đầu tiên.
5. Chuẩn hóa PCTP và các consumer để gọi FVN Label Service qua API; trong nội bộ service, các module dùng shared services; loại bỏ counter/parser/split-merge riêng.
6. Migration dữ liệu cần thiết theo phương án cutover một lần; không giữ mapping tương thích QR cũ. Dữ liệu nghiệp vụ LOT/inventory vẫn được giữ theo schema dữ liệu, nhưng QR cũ không còn là định danh hợp lệ.
7. Test SQL integration, concurrency, printer/scanner, UI journey và inventory reconciliation trên DB test.
8. Chỉ phát hành khi toàn bộ acceptance tests đạt; không coi docs hoặc build riêng lẻ là production-ready.

## 15. Quyết định kiến trúc

| Chủ đề | Quyết định duy nhất |
|---|---|
| Phạm vi FVN | Chuẩn tem dùng chung trong hệ sinh thái FVN, độc lập với PCTP |
| Dịch vụ phân giải | FVN Label Service là nguồn xác thực trạng thái tem hiện tại |
| Vai trò PCTP | Consumer/ứng dụng vận hành đầu tiên; không phải dependency bắt buộc của QR |
| Tích hợp consumer | Đọc snapshot offline; gọi FVN Label Service API khi cần current state/command |
| Database | Chỉ service truy cập; consumer không truy vấn SQL trực tiếp |
|---|---|
| QR | FVN QR Hybrid (`FVN|`, schema FVN, version 3) |
| QR cũ | Không hỗ trợ, không fallback, không chuyển đổi |
| Payload | Schema/version + LabelId + type + PartNo + LOT + Qty + Uom + Site + issued time |
| LabelId | Toàn cục, bất biến, không tái sử dụng |
| Reprint | Giữ nguyên LabelId/payload |
| Carton split/merge | Source RETIRED; output LabelId mới |
| Pallet split/merge | Pallet output ID mới; carton ID giữ nguyên |
| Inventory | Site + Location + LOT; packaging không tự đổi tồn |
| HU content | Một Site + PartNo + MaterialLotId |
| Multi-LOT pallet | Không hỗ trợ |
| Modules | Shared allocator/lifecycle/operation/print services |

## 16. Quy tắc tài liệu

Tài liệu này là chuẩn duy nhất có thẩm quyền cho FVN Label Standard. QR sử dụng tiền tố `FVN|`; schema là `FVN`, version là số nguyên `3`. `docs/TEM_STANDARD.md` là trang điều hướng tới tài liệu này. `FVN Label Service` là dịch vụ phân giải dùng chung, không đồng nghĩa với PCTP. Tài liệu lifecycle chỉ mô tả chi tiết triển khai HU/service và không được định nghĩa QR/LabelId khác. Các tài liệu lịch sử, kế hoạch cũ, catalogue prefix cũ và tài liệu cutover tương thích đã bị loại khỏi bộ tài liệu chuẩn để tránh áp dụng nhầm.
