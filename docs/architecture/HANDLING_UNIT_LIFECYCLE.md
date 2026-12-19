# Handling Unit: vòng đời, tách/ghép, nhận diện (Giai đoạn 1)

## Phạm vi và nguyên tắc bất biến

Giai đoạn 1 sử dụng một mô hình HU thống nhất cho thành phẩm và linh kiện.

- Một HU có đúng một QR định danh, một Site, một PartNo và một MaterialLotId.
- Một LOT có thể được chia thành nhiều HU; mỗi HU có số lượng độc lập và QR riêng.
- Không trộn nhiều LOT vào cùng một HU. Quy tắc này áp dụng cho cả SPLIT và MERGE, không có ngoại lệ theo loại chứng từ.
- Nếu một nhu cầu cần số lượng từ nhiều LOT, hệ thống phân bổ nhiều HU (mỗi HU thuộc một LOT) vào cùng chứng từ/phiếu xử lý. Không tạo một HU đa LOT để gom số lượng.
- FIFO được thực hiện trên LOT/HU theo thứ tự nhập kho; khi cần tách một phần HU, phải tạo HU mới trước. Không sửa giảm số lượng trực tiếp trên HU nguồn.
- In lại tem giữ nguyên HU ID và QR; chỉ tạo lịch sử/yêu cầu in REPRINT. Tem rách, mờ hoặc hỏng không phải lý do cấp định danh HU mới.

## Định danh và số lượng

- `MaterialLot` là định danh LOT nội bộ; `InventoryBalance` là nguồn số lượng tồn chuẩn.
- `FVN_HandlingUnitContent` mô tả nội dung của HU và phải tuân thủ duy nhất một dòng nội dung cho mỗi HU trong phạm vi mô hình Giai đoạn 1.
- Ràng buộc `UQ_FVN_HandlingUnitContent_OneLot` và trigger bảo vệ một LOT/HU phải được giữ. Không thêm `MULTILOT_ENABLED`, không gỡ unique constraint và không cho phép trigger ngoại lệ SPLIT/MERGE.
- Khi cần chuyển số lượng giữa các HU, phải ghi nhận chứng từ và sự kiện bất biến; không cập nhật trực tiếp để né quy trình.

## Vòng đời

Trạng thái vật lý (`OPEN/SEALED/SHIPPED/VOID`) tách biệt với trạng thái nghiệp vụ trong `FVN_HandlingUnitLifecycle`.

- Mọi chuyển trạng thái nghiệp vụ đi qua `usp_FVN_HandlingUnit_Transition` và ma trận `FVN_HandlingUnitLifecycleTransition`; sự kiện lịch sử không bị xóa hoặc ghi đè.
- `RETIRED`, `CONSUMED`, `SHIPPED`, `HOLD` và `VOID` là các trạng thái nghiệp vụ khác nhau. Không diễn giải `HandlingUnitStatus='VOID'` như bằng chứng duy nhất rằng HU đã bị hủy.
- Báo cáo và nghiệp vụ mới phải đọc `LifecycleState` để phân biệt HU đã thay thế, đã tiêu thụ, đang giữ, đã giao hoặc bị hủy. Trạng thái vật lý chỉ phục vụ tương thích/kỹ thuật.
- Tách/ghép (nếu được phép theo nghiệp vụ) phải chuyển toàn bộ số lượng LOT của HU nguồn sang HU đầu ra mới, cùng PartNo và MaterialLotId; HU nguồn được đánh dấu `RETIRED`. Không tái sử dụng QR.
- Hủy chứng từ chỉ được phép khi chứng từ còn ở trạng thái DRAFT và chưa phát sinh bút toán/sự kiện không thể đảo ngược. Hoàn tác nghiệp vụ đã ghi sổ phải dùng sự kiện đảo có liên kết, không xóa lịch sử.

## Chứng từ

Chứng từ chuẩn là `FVN_HandlingUnitOperation(+Line)`; ghi sổ qua `usp_FVN_HandlingUnitOperation_Post`.

Các thao tác Create/AddLine/Cancel/Post phải có kiểm tra trạng thái, Site, PartNo, MaterialLotId, số lượng và quyền. Một chứng từ MERGE chỉ được nhận các HU có cùng Site, PartNo và MaterialLotId. Một chứng từ SPLIT chỉ được tạo các HU đầu ra mang cùng Site, PartNo và MaterialLotId với HU nguồn.

Các luồng legacy (bao gồm 226/233/290) phải bị chặn sau khi cổng Giai đoạn 1 chuyển ACTIVE; không được để chế độ WARN tiếp tục cho phép ghi biến đổi HU cũ. Việc chuyển PhaseStatus sang ACTIVE và LEGACY_HU_TRANSFORM_MODE sang BLOCK phải diễn ra nguyên tử trong cùng giao dịch kích hoạt. Nếu thiếu precondition hoặc còn lỗi phân loại HU, kích hoạt phải rollback toàn bộ.

## HU cũ và phân loại

- HU không có bằng chứng khách quan phải giữ `LEGACY_UNCLASSIFIED`; không tự gán trạng thái vận hành.
- Phân loại tự động chỉ dựa trên bằng chứng khách quan, có thể truy nguyên. Các trường hợp cần quyết định nghiệp vụ phải có danh sách HU, bằng chứng, người duyệt và thời điểm duyệt.
- Không xóa QR, nội dung HU, lịch sử in, lịch sử lifecycle hoặc nguồn dữ liệu legacy trong quá trình backfill.
- Backfill tem linh kiện cũ phải là luồng riêng, có tính idempotent và đối chiếu được nguồn tem cũ với HU đích. Không gọi helper tạo HU cho receipt mới nếu helper đó từ chối receipt đã có HU; không bypass kiểm tra này bằng cách sửa trạng thái receipt.

## Điều kiện nghiệm thu Giai đoạn 1

1. Mỗi HU có đúng một PartNo và một MaterialLotId; không có HU đa LOT.
2. Mỗi HU có lifecycle row; các trạng thái legacy chưa đủ bằng chứng được giữ nguyên là `LEGACY_UNCLASSIFIED`.
3. Tạo, thêm dòng, hủy DRAFT và ghi sổ chứng từ có kiểm soát; QR HU được cấp duy nhất và không tái sử dụng.
4. In ORIGINAL và REPRINT bảo toàn QR, ghi lịch sử; backfill tem cũ đối chiếu được và chạy lặp an toàn.
5. Xác nhận giao hàng có cả chế độ cho phép partial và chế độ chặt; chế độ chặt không được bỏ qua preflight.
6. Cổng kích hoạt Phase 1 thực sự được các đường ghi legacy tôn trọng; ACTIVE và BLOCK được cập nhật nguyên tử.
7. Rollback 294/295/296/299/300 hiện là fail-closed: không thực hiện DDL/DML vì repo không lưu snapshot đầy đủ các procedure trước migration. Chỉ restore từ backup đã xác minh hoặc dùng forward-fix; không đoán trạng thái cũ.
8. Chuỗi migration hiện có 293–300 (repo chưa có migration 301) phải được chạy trên bản sao DB57 theo PRECHECK → APPLY → POSTCHECK; kết quả SQL Server thực tế và danh sách HU cần duyệt được lưu làm bằng chứng.

## Nội dung hoãn sau Giai đoạn 1

- HU chứa nhiều LOT: không nằm trong Giai đoạn 1 và không tự động mở ở Giai đoạn 3. Chỉ xem xét lại nếu có yêu cầu nghiệp vụ mới, thiết kế dữ liệu riêng, rà soát toàn bộ reader/writer và bộ kiểm thử tích hợp.
- Màn hình điều hành tách/ghép thủ công cần sử dụng tồn HU/FIFO MES và chứng từ chuẩn; không khôi phục đường ghép legacy.
- Hoàn tất chuyển đổi mọi reader/writer legacy và báo cáo trạng thái vật lý sang lifecycle là công việc tiếp theo, không phải lý do để nới invariant một LOT/HU.

## Giai đoạn 4 – phần 1: tách tem linh kiện qua chứng từ HU chung

- `HandlingUnitOperationService` (C#) là cổng duy nhất tới `usp_FVN_HandlingUnitOperation_Create/AddLine/CreateOutput/Post/Cancel`.
- Màn "Tách tem linh kiện" (`FormTachTemLinhKien`) không còn gọi `usp_FVN_ComponentHU_SplitMulti` (233, bị khóa khi Giai đoạn 1 ACTIVE). Luồng: lập DRAFT (nguồn + N thùng mới, mỗi thùng có QR `FVN-HU:` mới và yêu cầu in ORIGINAL) → in tem mới → ghi sổ. Không in xong thì hủy DRAFT, thùng gốc giữ nguyên. Ghi sổ mới đưa tem gốc sang RETIRED.
- Chỉ tách thùng `IN_STOCK`, tách toàn bộ số lượng thùng (tổng các phần = SL thùng). Thử lại cùng khóa idempotency không tạo thùng thứ hai và không in lại tem đã PRINTED.
- Phần 2: màn xuất linh kiện (`FormXuatLinhKienSanXuat`) tách theo số lượng xuất và ghép thùng cùng LOT cũng đi qua `DraftSplit`/`DraftMerge`; `ComponentTemLabelPrinter.PrintAndPostDraft` in tem mới rồi ghi sổ, không in xong thì hủy chứng từ. Khi tách để xuất, phần xuất và phần còn lại đều là thùng mới.
- Ghép khác LOT (tem `FVNG|`) bị trigger 298 chặn khi `LEGACY_HU_TRANSFORM_MODE=BLOCK` và Giai đoạn 1 chưa cho HU nhiều LOT: cần quyết định nghiệp vụ riêng, chưa triển khai.
- Giao hàng và tiêu hao: khóa vòng đời nằm ở SQL (trigger 300), thùng RETIRED có trạng thái vật lý VOID nên không vào luồng quét giao.

## Chuẩn nhận diện tem thống nhất – QR Hybrid (quyết định)

### Mục tiêu

Tem MES phải dùng được trong PCTP và có thể trao đổi với hệ thống khác. QR mang dữ liệu cơ bản đủ để nhận diện/đọc offline; API cung cấp dữ liệu trạng thái hiện tại và lịch sử. Không buộc hệ thống bên ngoài truy cập trực tiếp database PCTP.

### Hai lớp dữ liệu

1. **Payload bất biến trên tem/QR (snapshot lúc phát hành):** schema, version, LabelId, LabelType, PartNo, LotNo, Quantity, Uom, Site, IssuedAt và PackageSpecCode/Version khi có.
2. **Dữ liệu động qua API:** LifecycleState hiện tại, vị trí hiện tại, parent/child hiện tại, lịch sử split/merge, label thay thế, reservation/hold/shipment và thông tin tồn kho được phép xem.

LotNo, PartNo, Quantity và Uom trong payload là snapshot của lần phát hành tem, không phải số tồn realtime. Khi có biến đổi làm thay đổi nội dung hoặc số lượng gắn với tem, tem nguồn phải được retire và tem đầu ra nhận LabelId/QR mới. REPRINT phải giữ nguyên payload và LabelId.

### Canonical QR envelope

- Định dạng canonical mới dùng namespace/version riêng, đề xuất prefix `FVN3|` theo sau là JSON UTF-8 được Base64URL encode (không padding). Parser phải dispatch theo registry/schema version, không đoán payload theo độ dài hoặc split chuỗi tùy tiện.
- Prefix chỉ là bộ nhận dạng envelope; hợp đồng dữ liệu nằm ở schema và version. Không tái sử dụng `FVN1|`, `FVN2|`, `FVN-HU:`, `FVNG|` hay grammar tem khách hàng.
- Ví dụ payload sau khi decode:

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
  "packageSpec": {
    "code": "PK-ABC-100",
    "version": "3"
  }
}
```

- Quantity được serialize dạng decimal string để tránh sai số/khác biệt parser giữa nền tảng; Uom là mã đơn vị chuẩn có mapping công bố.
- `LabelId` là định danh tem toàn cục, bất biến, không phụ thuộc LOT; `huId` là khóa nội bộ PCTP và không phải khóa tích hợp bắt buộc. Mỗi LabelId chỉ gắn với một lần phát hành identity; không tái sử dụng sau VOID/RETIRED.
- Giai đoạn hiện tại vẫn giữ invariant một HU = một Site + PartNo + MaterialLotId. Vì vậy mỗi tem CARTON có một LotNo. Tem PALLET cũng phải cùng LOT trong giai đoạn này; pallet gom nhiều LOT chỉ được triển khai sau khi thiết kế multi-LOT được phê duyệt và toàn bộ reader/writer được rà soát. Không in một LOT đại diện cho pallet đa LOT.
- Nếu tương lai có pallet multi-LOT, QR pallet chỉ định danh pallet; chi tiết LOT phải lấy từ manifest API và tem phải thể hiện rõ MULTI-LOT. Không nhét danh sách không giới hạn vào QR.

### Nội dung in trên tem

- Tem CARTON: loại tem, LabelId dễ đọc, PartNo, LotNo, Quantity + Uom, Site và QR.
- Tem PALLET: loại tem, LabelId, PartNo, LotNo, tổng Quantity + Uom, Site và QR theo invariant hiện tại. Nếu multi-LOT được phê duyệt trong tương lai, phải in MULTI-LOT và manifest/đường tra cứu thay vì một LotNo giả đại diện.
- Prefix phân biệt CARTON/PALLET nằm trong LabelType của payload và mã hiển thị; không suy ra loại bao bì chỉ từ LOT.
- Location không phải thuộc tính snapshot có giá trị hiện tại. Có thể in "Location lúc phát hành" như thông tin tham khảo có timestamp, nhưng vị trí hiện tại chỉ lấy từ API.

### API và tích hợp bên ngoài

- API chuẩn đề xuất: `GET /api/v1/labels/{labelId}` để resolve tem; `GET /api/v1/labels/{labelId}/history` cho lịch sử theo quyền. API response công bố schema/version, LabelId, LabelType, PartNo, LotNo, Quantity, Uom, Site, LifecycleState, CurrentLocation, ParentLabelId/ChildLabelIds, ReplacedByLabelIds và timestamp.
- API phải có authentication/authorization, rate limit, audit log, versioning và hợp đồng lỗi ổn định. Không cấp quyền đọc tồn kho/đơn hàng chỉ vì người dùng biết LabelId.
- Hệ thống ngoài có thể parse payload offline mà không cần API. Muốn trạng thái mới nhất, lịch sử hoặc kiểm tra tem đã bị thay thế/hủy thì phải gọi API; QR tĩnh không thể tự cập nhật trạng thái.
- Không nhúng access token, secret, khóa ký hoặc thông tin nhạy cảm vào QR. Có thể bổ sung chữ ký payload (ví dụ HMAC hoặc Ed25519) để phát hiện payload bị sửa; khóa bí mật chỉ nằm ở dịch vụ phát hành/kiểm chứng. Chữ ký và thuật toán phải được version hóa.
- Địa chỉ resolver/API không bắt buộc nhúng cứng trong payload; app tích hợp cấu hình base URL theo môi trường. Nếu cần QR dùng được ngoài app PCTP, có thể bổ sung resolver URL ổn định ở phiên bản schema sau mà không làm thay đổi ý nghĩa LabelId.

### Tương thích và cutover

- Không thay đổi grammar QR cũ chỉ bằng sửa formatter. Trước khi phát FVN3, lập inventory mọi parser, scanner, printer, SQL writer và consumer tích hợp; bổ sung parser versioned và kiểm thử round-trip.
- Registry phải resolve cả QR legacy về cùng LabelId/HU canonical khi có mapping xác minh. Không tự suy đoán LabelId từ chuỗi cũ; mapping phải lưu nguồn, thời điểm và trạng thái xác minh.
- Mỗi lần phát hành QR phải có uniqueness constraint cho LabelId, idempotency key cho request cấp tem và audit record. REPRINT không cấp LabelId mới.
- Chỉ bật FVN3 sau khi tất cả ứng dụng cần quét đã hỗ trợ parser; giữ khả năng đọc legacy trong giai đoạn chuyển đổi. Không tắt alias cũ trước khi tem vật lý cũ hết vòng đời và đã đối soát.

### Điều kiện nghiệm thu QR Hybrid

1. QR decode được offline và trả về đủ schema/version, LabelId, LabelType, PartNo, LotNo, Quantity, Uom, Site.
2. Dữ liệu in dễ đọc khớp chính xác payload; không hiển thị một LOT đại diện sai cho nội dung tem.
3. LabelId duy nhất toàn cục, bất biến; cấp tem idempotent; REPRINT giữ nguyên QR.
4. Split/Merge tạo LabelId mới cho HU đầu ra và retire nguồn; tổng quantity theo từng LOT được bảo toàn.
5. API resolve được tem, trả trạng thái/vị trí/lịch sử theo quyền; API không làm thay đổi snapshot QR.
6. Tem bị sửa payload/chữ ký sai phải bị cảnh báo hoặc từ chối theo policy; payload không chứa secret.
7. Parser tương thích legacy, phân biệt được các grammar hiện có và không diễn giải nhầm FVN1/FVN2/FVN-HU/FVNG/tem khách.
8. Tất cả luồng tạo tem, in lại, split, merge, pack, unpack, xuất, giao và tiêu hao dùng chung identity/lifecycle contract.
