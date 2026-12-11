# Quy trình chuẩn: Ghi nhận sản xuất, phân chia giao kho và giữ WIP

- Repository: `Nang0559/WINDOWS_PCTP-NO_Check-`
- Branch: `fix/customer-label-scan-routing`
- Phạm vi: PCTP MES production execution, pallet/carton labels, warehouse receiving, canonical inventory, IFS synchronization.
- Database baseline: SQL Server 2016 RTM (13.0.1742.0), compatibility level 130.
- Trạng thái tài liệu: yêu cầu nghiệp vụ đã chốt; tài liệu thiết kế chuẩn. Đây **không** phải xác nhận runtime đã được triển khai.

## 1. Quyết định nghiệp vụ

Production Order không bắt buộc CustomerNo hoặc kho đích. Một Production Order có thể có nhiều lần ghi nhận kết quả; mỗi lần ghi nhận có thể chia số lượng OK thành nhiều đích nhận khác nhau.

Tại màn hình ghi nhận kết quả sản xuất, người thao tác nhập:
- Input/produced quantity theo hợp đồng công đoạn hiện tại;
- GoodQty (OK);
- NgQty (NG);
- nhiều dòng phân chia số lượng OK, mỗi dòng gồm nơi nhận/khách hàng (nếu có), kho nhận, số lượng và quy cách đóng gói;
- phần OK không được phân chia tự động giữ ở WIP.

Ví dụ nghiệp vụ:
- Production Order kế hoạch: 2.000 pcs.
- Kết quả: 1.500 OK, 50 NG.
- Dòng giao Thiên Nhẫn → 50-FG: 500 pcs.
- Dòng giao HVN → 40-FG: 500 pcs.
- WIP tự động: 500 pcs (= 1.500 - 500 - 500).
- 50 NG đi luồng NG/quarantine đã có, không cộng vào OK/WIP.
- 450 pcs chênh lệch kế hoạch chưa sản xuất không phải tồn kho.

## 2. Nguyên tắc tính và kiểm soát

`WipRemainder = GoodQty - SUM(DistributionLine.Qty)`

Điều kiện:
1. `GoodQty >= 0`, `NgQty >= 0`; không vượt quy tắc input/output và yield hiện hành của công đoạn.
2. Mỗi dòng giao có Qty > 0, Site/Part/LOT hợp lệ và đích nhận đang hoạt động.
3. Tổng số lượng các dòng giao không được vượt GoodQty.
4. WIP remainder luôn không âm và được tính phía server, không nhận giá trị WIP do client tự gửi.
5. Dòng giao có CustomerNo phải kiểm tra quan hệ Site + InventoryPartNo → SalesPart → SalesPartCrossReference + CustomerNo. Không suy đoán ngược mã khách nếu có nhiều CatalogNo.
6. Không có CustomerNo là hợp lệ cho đích kho chung/WIP theo cấu hình. CustomerNo không phải thuộc tính bắt buộc của Production Order, Production LOT hoặc MaterialLot.
7. Kho nhận phải được giải quyết bằng mapping đích theo Site + Customer + Part (và các điều kiện nghiệp vụ đã cấu hình). Không hard-code 40-FG/50-FG theo tên khách hàng. Nếu có nhiều rule phù hợp, UI phải cho người dùng chọn RuleId cụ thể; nếu không có rule thì chặn phát hành dòng đó.
8. Đổi đích sau khi phát hành phải hủy/thu hồi chứng từ cũ và phát hành chứng từ thay thế; không sửa ngầm QR đã in.

## 3. Phân biệt ba luồng tồn kho

### 3.1. WIP remainder tự động
Phần GoodQty không được chia vào phiếu giao kho được giữ tại vị trí WIP đầu ra của công đoạn (ví dụ 30WIP theo mapping Site/Part/Location). Nó tiếp tục khả dụng cho công đoạn sau theo quy trình BOM → scan HU → Start/WIP Issue.

### 3.2. Dòng giao kho có đích
Dòng phân chia chỉ tạo **phiếu bàn giao/nhập kho chờ nhận** và pallet/carton labels. Việc in phiếu hoặc phát hành phiếu không được tự ghi tăng tồn tại kho đích.

Trong thời gian hàng chờ bàn giao, tồn vật lý phải được giữ ở vị trí nguồn WIP hoặc vị trí staging/dispatch được cấu hình; cần có trạng thái/transaction rõ ràng khi thực sự di chuyển sang staging. Chỉ khi kho nhận xác nhận thực nhận mới ghi MOVE từ vị trí nguồn/staging sang Location đích (AVAILABLE), hoặc dùng đúng workflow transfer/receipt hiện có. Không được vừa ghi tăng FG lúc in phiếu vừa ghi tăng FG lúc kho nhận.

### 3.3. NG
NG được ghi vào luồng NG/quarantine/scrap/rework phù hợp với cấu hình hiện hành; tuyệt đối không nhập vào WIP OK và không được phân chia giao khách.

## 4. Lookup khách hàng và mã hàng IFS

Nguồn chuẩn:
- `IFS.FVN_SalesPart`: khóa (SiteCode, CatalogNo), ánh xạ CatalogNo → InventoryPartNo.
- `IFS.FVN_SalesPartCrossReference`: khóa (SiteCode, CustomerNo, CatalogNo), mã hàng khách hàng và hệ số UOM.
- `IFS.FVN_Customer`: CustomerNo → CustomerName (nếu đã đồng bộ).

Lookup tại dòng phân chia:
1. Lấy SiteCode + InventoryPartNo của LOT/lệnh đang ghi nhận.
2. Join SalesPart với CrossReference theo SiteCode + CatalogNo và lọc InventoryPartNo tương ứng.
3. Hiển thị CustomerNo/CustomerName, CatalogNo, CustomerPartNo để người dùng chọn chính xác.
4. Không dùng TOP 1, không chọn tự động khi một khách hàng có nhiều SalesPart/CrossReference không phân biệt được.
5. CrossReference chỉ xác thực quyền dùng mã khách với mã bán; nó **không** tự xác định kho nhận. Kho nhận phải qua rule kho riêng; nếu có nhiều rule thì yêu cầu chọn rõ RuleId, tuyệt đối không tự lấy TOP 1.
6. Lưu snapshot CustomerNo, CatalogNo, CustomerPartNo, InventoryPartNo, UOM/factor và đích kho tại thời điểm phát hành để lịch sử phiếu không đổi khi IFS master được đồng bộ lại.

## 5. Pallet và carton

Tách định danh:
- Pallet/phiếu tổng: một phiếu cho một dòng phân chia (hoặc một nhóm dòng chỉ khi cùng Site, Customer, destination, Part/LOT và quy tắc đóng gói cho phép).
- Carton/HU: mỗi thùng có HandlingUnitId duy nhất, Part + MaterialLotId + Qty; có thể thuộc một Pallet.
- Pallet QR định danh Delivery/Receiving Voucher và mang token/ID tra cứu phía server. Khi có khách hàng, nội dung phiếu/QR phải truy xuất CustomerNo và destination. Không nhúng dữ liệu không được ký/xác thực rồi tin tưởng payload QR.
- Carton QR định danh HU (ví dụ FVN-HU) và không đóng cứng CustomerNo vào danh tính HU. Tem carton có thể in CustomerName/CustomerNo/destination như thông tin giao nhận snapshot khi HU đã được gán vào phiếu.
- Pack spec theo Site + Part và có thể có override theo Customer/SalesPart nếu có cấu hình đã được phê duyệt. Quy cách thiếu/mơ hồ phải báo lỗi, không tự bịa số thùng.
- Tem PALLET hiện tại từ migration 065 đang là tem theo ProductionOrder và dùng PlannedQty. Không được tái sử dụng nguyên trạng cho phân chia theo từng Production Receipt: cần một chứng từ phân chia/receipt ID và chuỗi số pallet/HU riêng, tránh giới hạn nhãn theo PlannedQty và tránh trùng pallet khi nhiều lần complete.

## 6. Quy trình nghiệp vụ đích

1. Production Order: Part, planned qty, Site, routing/line/department; không bắt buộc khách hàng/kho.
2. Production execution: ghi nhận output OK/NG, LOT/HU đầu ra theo workflow công đoạn.
3. Destination split: thêm nhiều dòng giao kho; chọn khách hàng từ IFS lookup (không bắt buộc nếu kho chung); chọn destination đã được cấu hình; nhập Qty.
4. Server validate: tổng giao ≤ GoodQty; WIP remainder tự tính; kiểm tra customer-part mapping, warehouse rule, pack spec, Site/Part/LOT, quyền.
5. Issue/print: tạo chứng từ giao nhận riêng cho từng dòng; tạo Pallet và HU/carton theo pack spec; in phiếu pallet + tem thùng.
6. Physical handover: sản xuất giao hàng; phiếu ở trạng thái Dispatched/WaitingReceipt; không coi kho đích đã tăng tồn.
7. Warehouse receiving: quét QR phiếu, quét từng HU; xác nhận Qty thực nhận, partial receipt/shortage/reject; khóa chống nhận trùng.
8. Inventory posting: chỉ giao dịch thực tế mới post qua canonical inventory API/transaction. WIP remainder được post vào WIP đúng một lần. Receipt/transfer của các dòng giao kho ghi nhận đúng source → destination; mọi posting có idempotency key và business reference.
9. IFS: gửi chứng từ qua API/integration chính thức của IFS, lưu request/response/external document key; retry idempotent và reconcile. Không ghi trực tiếp bảng nghiệp vụ IFS.
10. Audit: mọi thay đổi phân chia, hủy phiếu, in lại, giao/nhận, chênh lệch và posting có actor/time/reason.

## 7. Mô hình dữ liệu đích (tên logic; phải đối chiếu trước khi tạo physical table)

- ProductionReceipt: một lần ghi nhận output của một công đoạn/LOT.
- ProductionReceiptDistribution: một dòng phân chia OK tới customer/destination.
- WarehouseDelivery / WarehouseDeliveryLine: phiếu giao nhận phát hành cho dòng phân chia; tham chiếu ProductionReceiptDistribution.
- Pallet / PalletHandlingUnit: pallet tổng và các HU/carton thành phần.
- WarehouseReceipt / WarehouseReceiptLine: xác nhận nhận thực tế, cho phép nhận một phần.
- CustomerWarehouseRule: mapping Site + Customer + Part/SalesPart + hiệu lực → Warehouse/Location.
- IFSPostingQueue / IFSPostingLog: tích hợp và đối soát chứng từ.

Không tạo bảng tồn WIP hoặc tồn FG riêng. `MES.FVN_InventoryBalance` là nguồn số lượng duy nhất; `MES.FVN_InventoryTransaction` là ledger bất biến. Mọi business document và posting phải cùng transaction/được liên kết transaction ID.

## 8. Các trạng thái đề xuất

- Distribution: DRAFT → VALIDATED → RELEASED → CANCELLED.
- Delivery: DRAFT → RELEASED → DISPATCHED → PARTIALLY_RECEIVED → RECEIVED; ngoại lệ REJECTED/CANCELLED.
- IFS posting: PENDING → SUBMITTED → POSTED → RECONCILED; ngoại lệ FAILED/RETRY_PENDING.
- Pallet/HU: CREATED → PRINTED → HANDED_OVER → RECEIVED; in lại có log, không tạo HU mới.

Trạng thái thực tế phải được hợp nhất với workflow hiện hữu, không tạo enum trùng nếu PCTP đã có state machine tương đương.

## 9. Kiến trúc hiện có cần tái sử dụng / kiểm tra

- Migration 065 đã có `FVN_ProductionPackSpec`, `FVN_ProductionOrderLabel`, PALLET/CARTON labels. Hiện tem gắn ProductionOrder và bị giới hạn theo PlannedQty; cần mở rộng/thiết kế chứng từ theo từng lần receipt/split, không sửa ý nghĩa lịch sử tem cũ.
- Migration 097 đã đồng bộ SalesPart/CrossReference và resolver customer part → inventory part. Tái sử dụng mirror và quy tắc không đoán một-nhiều.
- Migration 245/246 có resolver IFS default location, nhưng default MANUFACTURING không tự động đồng nghĩa kho FG nhận theo khách hàng.
- Migration 248 (theo README) đưa final operation output vào WIP; NHAP_TP là MOVE WIP → FG. Cần tích hợp phân chia giao kho vào luồng này để không tạo đường ghi tồn song song. Nếu một dòng giao kho được in, số lượng đó phải được giữ/định vị rõ trong WIP/staging cho tới khi kho nhận; không được để công đoạn sau tiêu thụ cùng lượng đã dành cho phiếu giao.
- Các bảng/flow Delivery hiện hữu phải được khảo sát trước khi thêm WarehouseDelivery mới; ưu tiên mở rộng chứng từ đang có nếu cùng ngữ nghĩa, không tạo bảng trùng.
- Production Order label 065 là theo PlannedQty, không phù hợp làm nguồn phân chia actual GoodQty; phần mới phải theo ProductionReceipt/actual output.
- C# production runtime nằm ở `FormDieuHanhSanXuat`, `ProductionExecutionService`, `ProductionExecutionRepository`; cần mở rộng service/repository và UI tại khu vực ghi nhận hoàn thành công đoạn. Không thay đổi form mở màn hoặc tự chạy DDL khi mở form.

## 10. Điều kiện nghiệm thu

1. Với PO 2.000, actual 1.500 OK + 50 NG; split 500 + 500; hệ thống tính WIP 500 và không tính 450 chưa sản xuất thành tồn.
2. Tổng split > GoodQty bị SQL từ chối kể cả khi UI bị bypass.
3. CustomerNo chọn phải tồn tại trong CrossReference đúng Site + InventoryPartNo; không có match hoặc nhiều match không phân giải được thì fail-closed.
4. Đích kho phải resolve duy nhất; không hardcode theo tên khách.
5. In/reprint không làm thay đổi InventoryBalance.
6. Phiếu giao chưa nhận không làm tăng tồn kho đích.
7. Kho xác nhận 490/500: chỉ 490 được post; 10 còn pending/discrepancy.
8. WIP remainder chỉ post một lần và không thể bị cấp cho công đoạn khác sau khi đã giữ/chuyển sang staging cho delivery.
9. HU không thể được gắn vào hai phiếu còn hiệu lực hoặc nhận hai lần.
10. Hai người thao tác đồng thời không thể phân chia vượt GoodQty hoặc over-allocate cùng WIP/HU.
11. Re-run/retry cùng idempotency key không post trùng.
12. InventoryBalance khớp InventoryTransaction; SQL Server 2016 RTM tương thích; không có CREATE OR ALTER.
13. Build WinForms và tests production/label/warehouse/SQL integration phải chạy thành công trước khi coi là hoàn tất.

## 11. Lộ trình sửa mã

A. Hoàn thiện contract SQL và stored procedures cho split/validate/release/receiving, sử dụng transaction, locking, idempotency; trước hết đối chiếu migration 248, NHAP_TP và warehouse receiving hiện hữu.

B. Mở rộng repository/service cho lookup khách hàng theo Part, resolve destination, preview distribution, release vouchers và receive confirmation.

C. Bổ sung grid phân chia ngay trong FormDieuHanhSanXuat cạnh vùng ghi nhận OK/NG; WIP remainder hiển thị read-only do server tính; không tự phát hành nếu có dòng lỗi mapping.

D. Sửa pallet/carton report để in theo voucher distribution, hiển thị CustomerNo/CustomerName/destination trên phiếu và tem giao hàng; QR pallet trỏ đến voucher; QR carton giữ HU identity.

E. Tích hợp posting vào canonical InventoryTransaction/InventoryBalance và IFS integration; không coi PCTP send success là IFS posting success.

F. Bổ sung tests: split math, customer lookup cardinality, destination ambiguity, pack-spec split, HU uniqueness, partial receiving, concurrency, duplicate posting, WIP downstream issue exclusion.

G. Build solution, run tests và SQL integration trên DB thử nghiệm; cập nhật README migration order/rollback và status audit. Không tuyên bố đã kiểm chứng khi chưa chạy thực tế.

---

## Implementation status — 2026-12-11

The first implementation pass is now committed on \`fix/customer-label-scan-routing\`.

| Area | Implemented | Remaining |
|---|---|---|
| Production output split | Migration 250 stores each final-operation allocation; SQL computes the unallocated WIP remainder and blocks ordinary WIP consumption from taking allocated-but-not-received quantity. | Admin UI for maintaining destination rules. Rules must be configured before production users can allocate to them. |
| IFS customer / SalesPart lookup | Runtime candidates use \`IFS.FVN_SalesPart\` and \`IFS.FVN_SalesPartCrossReference\`; save validates the exact selected CatalogNo + CustomerPartNo and selected destination RuleId. | Operational validation against each site's synchronized IFS data. |
| Production UI | Final operation of a finished-product LOT opens the distribution dialog. | Reopen/reprint entry point for an already completed execution. |
| Pallet / carton package | Migration 251 creates one voucher per distribution line, pallet identities and sealed carton HUs using the existing HandlingUnit procedures. Grouped print preview shows voucher QR, pallet QR and carton QR; customer/destination snapshots are printed on cartons. | Physical printer/label-format validation at each site. |
| Warehouse receipt | Migration 252 and the warehouse QR form support partial carton receipts. Claim, canonical \`MES.FVN_InventoryTransaction\` MOVE, receipt completion and trigger-driven outbox creation share one UnitOfWork. The posting path uses \`MesStockBalanceRepository.Post\` directly and does not dual-write legacy SlotLot detail. | Site-by-site operational acceptance and permission configuration. |
| IFS MOVE reconciliation | Migration 253 adds a transactional outbox, lease-based claim, acknowledge/retry/dead-letter procedures and a reconciliation view. | The worker that calls the supported IFS API, including credentials, request mapping and external acknowledgement handling, is not implemented. No direct writes to IFS mirror tables are permitted. |

Migrations 250–253 target SQL Server 2016 RTM / compatibility level 130 and avoid \`CREATE OR ALTER\`. They have not yet been applied to the production database. CI/build results must be checked before deployment; repository changes alone are not evidence that SQL deployment or physical printing has passed.

## Phạm vi IFS (cập nhật)

Chưa có API IFS: mục gửi chứng từ sang IFS (mục 6.9, 11.E) được **hoãn**. PCTP chỉ đọc dữ liệu IFS đã đồng bộ. Migration 255 tắt trigger outbox.

## Cập nhật migration 256 - thứ tự chọn kho nhận

| Trường hợp | Rule được xét (lấy mức đầu tiên có) | Không có rule |
|---|---|---|
| Có chọn khách hàng | 1. khách + Part; 2. khách + mọi Part | Chặn, báo lỗi cấu hình |
| Không chọn khách hàng | 1. rule chung của Part; 2. mặc định Site | Chặn, báo lỗi cấu hình |

`40-FG` là tên quy tắc nghiệp vụ; Location thực tế là slot FG ghi trong rule của Site (VN2W: `40-FG-DOMESTIC`).
Công đoạn trung gian không mở màn phân chia. Phiếu Pallet in theo mẫu "Phiếu quản lý nhập hàng thành phẩm" có thêm Khách Hàng / Kho Nhận; QR thùng vẫn chỉ định danh HU.
