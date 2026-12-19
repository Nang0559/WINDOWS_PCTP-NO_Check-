# Handling Unit Lifecycle — triển khai theo chuẩn tem duy nhất

> Tài liệu này mô tả lifecycle HU và phần triển khai dịch vụ. Contract duy nhất về LabelId/QR/tem dùng chung là [UNIFIED_LABEL_STANDARD.md](UNIFIED_LABEL_STANDARD.md). FVN Label Service là dịch vụ phân giải độc lập; PCTP chỉ là consumer/ứng dụng vận hành đầu tiên, không phải dependency bắt buộc của QR. Nếu có mâu thuẫn, tài liệu chuẩn tem được ưu tiên.

## 1. Phạm vi và invariant

FVN Label Service quản lý một mô hình Handling Unit thống nhất cho linh kiện, WIP và FG; PCTP và các consumer khác sử dụng qua API, không truy cập database trực tiếp.

- Một HU có đúng một Site, một PartNo và một MaterialLotId.
- Một LOT có thể được chia thành nhiều HU; mỗi HU có quantity và LabelId riêng.
- Không trộn nhiều LOT trong cùng HU hoặc pallet.
- Một chứng từ có thể xử lý nhiều LOT bằng nhiều HU độc lập.
- InventoryBalance/ledger là nguồn số lượng tồn; HU là đối tượng đóng gói/truy xuất.
- Tách một HU phải tạo HU đầu ra mới; không sửa giảm quantity trực tiếp trên HU nguồn.
- REPRINT giữ nguyên LabelId và payload; chỉ tạo print event mới.
- Không hỗ trợ parser, writer, backfill hay mapping tương thích QR PCTP cũ. Mọi QR được phát hành/chấp nhận phải theo envelope `FVN|<Base64URL(JSON)>`, với `schema: "FVN"` và `version: 3`.

## 2. Định danh và nội dung HU

- MaterialLot định danh LOT nội bộ.
- InventoryBalance là nguồn số lượng tồn chuẩn.
- FVN_HandlingUnit là HU; FVN_HandlingUnitContent mô tả PartNo/LOT/quantity.
- LabelId là định danh tem toàn cục, bất biến; HandlingUnitId là khóa HU nội bộ.
- Mỗi HU có đúng một dòng content hợp lệ trong mô hình một LOT/HU.
- Database phải bảo vệ uniqueness, one-LOT/HU, quantity và lifecycle transition. C# validation không thay thế SQL guard.

## 3. Vòng đời

Lifecycle business state độc lập với trạng thái vật lý và print state.

Các business state được phép gồm DRAFT, AWAITING_RECEIPT, IN_STOCK, RESERVED, HOLD, SHIPPED, CONSUMED, RETIRED và VOID; transition phải tuân theo state matrix được cấu hình.

- Mọi chuyển trạng thái đi qua lifecycle service/procedure chuẩn; không update trực tiếp để né quy trình.
- RETIRED, CONSUMED, SHIPPED, HOLD và VOID là trạng thái khác nhau.
- Tách/ghép: HU nguồn RETIRED; HU đầu ra có identity/LabelId mới; tổng quantity theo LOT phải được bảo toàn.
- Cancel chỉ áp dụng cho DRAFT chưa POST.
- Reversal sau POST là event/chứng từ đảo có liên kết, không xóa lịch sử.

## 4. Chứng từ operation

Chứng từ chuẩn: FVN_HandlingUnitOperation và FVN_HandlingUnitOperationLine; ghi sổ qua operation service/procedure chuẩn.

Các thao tác Create/AddLine/Cancel/Post phải kiểm tra lifecycle, Site, PartNo, MaterialLotId, Uom, quantity, quyền, reservation/hold, trạng thái giao hàng, idempotency key và concurrency/version. Đồng thời phải kiểm tra quy tắc cùng LOT cho split/merge và tổng quantity trước/sau theo từng LOT.

Một MERGE chỉ nhận HU cùng Site, PartNo, MaterialLotId và Uom. SPLIT chỉ tạo HU đầu ra cùng Site, PartNo, MaterialLotId và Uom với nguồn. Operation phải có DRAFT → validate → create output → print → POST; retry không được tạo output hoặc ledger duplicate.

## 5. Tồn kho

Split/merge thuần bao gói, pack/unpack và reprint không làm thay đổi InventoryBalance. Chỉ receipt, shipment, consumption, adjustment hoặc physical location move mới ghi inventory movement. Tổng quantity HU active theo LOT/Location phải đối soát được với phần tồn được quản lý bằng HU; hàng chưa đóng gói được biểu diễn riêng.

## 6. Dịch vụ dùng chung

FVN Label Service là ranh giới API dùng chung cho PCTP, MES, WMS, ERP và consumer được cấp quyền. Consumer chỉ gọi API, không truy vấn SQL trực tiếp. Service có thể được host cùng máy chủ PCTP lúc đầu nhưng phải giữ deployment/API boundary độc lập để có thể tách riêng sau này.

HandlingUnitOperationService là cổng C# duy nhất bên trong service cho các operation SQL. Tất cả module dùng chung LabelIdentityService/QrIdentityAllocator, HandlingUnitLifecycleService, HandlingUnitOperationService, PackagingSpecService, LabelPrintService, LabelQuery/API service và Inventory integration service.

Không module nào tự cấp LabelId, tự tạo QR, tự viết split/merge hoặc tự ghi lifecycle ngoài cổng chung.

## 7. Điều kiện nghiệm thu

1. Mỗi HU chỉ có một Site/PartNo/MaterialLotId.
2. Mỗi HU có LabelId duy nhất và payload FVN hợp lệ (`schema: "FVN"`, `version: 3`); payload phân biệt COMPONENT/WIP/FG bằng `labelCategory`.
3. ORIGINAL tạo identity mới; REPRINT giữ LabelId/payload.
4. Split/Merge tạo output identity mới, retire nguồn và bảo toàn quantity theo LOT.
5. Merge khác LOT bị từ chối.
6. Cancel DRAFT không thay đổi nguồn/tồn.
7. Retry cùng idempotency key không tạo duplicate.
8. Concurrent operations không thể POST đồng thời trên cùng HU.
9. Pack/unpack chỉ thay quan hệ cha-con.
10. Split/merge thuần bao gói không thay đổi inventory.
11. QR không theo FVN contract bị từ chối; không fallback sang parser khác.
12. Audit history và lineage đầy đủ.

## 8. Tham chiếu

- Chuẩn duy nhất: [UNIFIED_LABEL_STANDARD.md](UNIFIED_LABEL_STANDARD.md).
- Trang điều hướng: [../TEM_STANDARD.md](../TEM_STANDARD.md).
