# Chuẩn Site → Area → Warehouse → Rack → Slot

## Quy ước

- **Site**: nhà máy / site MES.
- **Area**: `PART` (Kho linh kiện), `WIP` (Kho sản xuất), `FG` (Kho thành phẩm).
- **Warehouse**: thuộc đúng một Site và một Area; kho vận hành vật lý gắn Kho IFS + Location IFS theo quy tắc hiện có.
- **Rack → Slot**: layout vật lý của Warehouse.
- **AreaCode ở Warehouse** dùng nhóm / lọc Bản đồ kho và phân quyền. AreaCode của Slot trong `dbo.FVN_InventoryAreaSlot` vẫn là dữ liệu MES theo migration 096. Chênh lệch giữa Warehouse.AreaCode và Slot.AreaCode được báo trong `MES.vw_FVN_WarehouseAreaAssignment`; không tự đổi tồn hoặc Location.

## Bản đồ kho và phân quyền

Bản đồ `MainStockSV` có bộ chọn Area. Danh sách Area được lấy từ scope hiệu lực của chức năng `WAREHOUSE.STOCK_VIEW`:

- Scope `AREA=PART`: chỉ Bản đồ Kho linh kiện.
- Scope `AREA=WIP`: chỉ Bản đồ Kho sản xuất.
- Scope `AREA=FG`: chỉ Bản đồ Kho thành phẩm.
- Scope `SITE` hoặc `ALL` vẫn cascade xuống Area theo `UserSession`.
- Service kiểm tra quyền AREA trước khi truy vấn; SQL repository truyền AreaCode vào query để không tải Rack / Slot của Area khác. Scope WAREHOUSE hiện có vẫn được áp dụng tiếp.

Trong **Quản lý tài khoản / vai trò → Phạm vi dữ liệu**, chọn `AREA` và giá trị PART / WIP / FG. Không cấp quyền AREA nghĩa là không thấy khu vực nào (fail-closed).

## A0

Mỗi Site có ba A0:

| Area | Warehouse A0 | Rack | Slot |
|---|---|---|---:|
| FG | `KHO_AO_NHAP_LOAT` (tên legacy được giữ) | `RACK_AO` | 1 |
| PART | `KHO_AO_PART` | `RACK_AO` | 1 |
| WIP | `KHO_AO_WIP` | `RACK_AO` | 1 |

A0 là vị trí ảo cho hàng không cần slot vật lý cụ thể. Capacity = 999,999,999. A0 không cần map Kho/Location IFS thật: migration 213 gắn mỗi A0 với một Kho + Location IFS ảo (`A0-PART`, `A0-WIP`, `A0-FG`, `SourceRowKey='VIRTUAL_A0'`) để sổ kho (khóa theo Location) nhận hàng được ngay; đồng bộ INVENTORY_LOCATION không tắt các dòng ảo này. Kho thật vẫn phải map Location IFS. `BulkImportConfig` nhận diện A0 theo tên Warehouse + Rack và giữ hành vi mở màn hình nhập/xem lô số lượng lớn.

## Migration

Chạy trong `FVN_PCTP`, sau 126:

```powershell
sqlcmd -b -I -f 65001 -S "192.168.200.14\BRAVO" -d "FVN_PCTP" -i "SQL\FVN_PCTP\05_MES\Migrations\127_MES_SiteAreaWarehouse.sql"
```

Migration 127 seed 3 Area cho Site đang hoạt động, thêm `dbo.FVN_Warehouse.AreaCode`, backfill chỉ khi Slot có một Area duy nhất, tạo A0 riêng từng Area, thêm view hierarchy / assignment và mở rộng data-scope `AREA`. Kho chưa rõ Area được giữ `NULL` để gán tay, không đoán theo tên.

## Gán Area cho Warehouse

- Warehouse tạo mới từ form khai báo có chọn Area bắt buộc.
- Warehouse đã có / tạo hàng loạt từ IFS: mở **Thiết lập master → Map Kho PCTP ↔ Kho IFS**, chọn Warehouse, chọn Area rồi bấm **Gán khu vực**.
- Không đổi Area A0 hệ thống.
- Không gán Area khi các Slot đang thuộc Area khác; sửa / đồng bộ Area Slot theo quy trình migration 096 trước.

Kiểm tra sau migration:

```sql
SELECT * FROM MES.vw_FVN_WarehouseAreaAssignment
WHERE AssignmentStatus <> 'OK'
ORDER BY SiteCode, WarehouseName;

SELECT SiteCode, AreaCode, AreaName
FROM dbo.FVN_Area
ORDER BY SiteCode, AreaCode;

SELECT SiteCode, AreaCode, WarehouseId, WarehouseName, RackName
FROM MES.vw_FVN_SiteAreaWarehouseRack
WHERE WarehouseName IN (N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP')
ORDER BY SiteCode, AreaCode;
```

## Chuyển hàng nội bộ (migration 128)

Chuyển nội bộ là chuyển giữa các Kho chuẩn của Site, giống lệnh chuyển kho TT của IFS — không còn vị trí gõ tay.

- **Kho đích** = một Warehouse của cùng Site, **cùng Area** với Slot nguồn, đang hoạt động, đã gắn Kho IFS, không phải A0 và khác Kho nguồn. Chuyển giữa các Area có chứng từ riêng (cấp phát / nhập thành phẩm), không đi qua chuyển nội bộ.
- Kho nguồn hoặc đích chưa gán Area (`AreaCode` NULL) bị **chặn cứng**.
- Cần quyền `WAREHOUSE.MOVE` với scope WAREHOUSE **và** AREA trên cả Kho nguồn lẫn Kho đích; danh sách tồn nội bộ / lần chuyển có thể thu hồi chỉ hiện các Area trong scope.
- `PCTP_InternalLocation` thêm `SiteCode, AreaCode, WarehouseId` (mỗi Kho tối đa một vị trí / Site); `PCTP_InternalTransfer` thêm `SiteCode, AreaCode, SourceWarehouseId, DestWarehouseId`; `PCTP_InternalStock` / `PCTP_InternalReturn` thêm `SiteCode, AreaCode` (Return thêm `TargetWarehouseId`).
- **Thu hồi** chỉ về Slot cùng Site + cùng Area với lần chuyển gốc.
- Vị trí nội bộ cũ (chuỗi tự do) không bị đoán: chỉ tự gán khi tên trùng đúng một Kho của Site đã phát sinh chuyển; còn lại xem `MES.vw_FVN_InternalLocationAssignment` (`UNMAPPED`, ...) và gán tay bằng `MES.usp_FVN_InternalLocation_MapToWarehouse(@LocationId, @SiteCode, @WarehouseId, @ActorCode)`. Lần chuyển cũ chưa gán không thu hồi được cho tới khi gán.

```powershell
sqlcmd -b -I -f 65001 -S "192.168.200.14\BRAVO" -d "FVN_PCTP" -i "SQL\FVN_PCTP\05_MES\Migrations\128_MES_InternalTransferSiteAreaWarehouse.sql"
```

## Dashboard FG và chặn cứng Area

- `GetTongTonRackThat` / `GetTongTonKhoTam` (Dashboard nhập kho FG) lọc theo Site hiện tại và `AreaCode = 'FG'`; Kho chưa gán Area không còn được cộng vào FG.
- `StockMovementService` (MOVE): Slot nguồn hoặc đích thuộc Kho chưa gán Area → từ chối (trước đây bỏ qua kiểm tra Area). Gán hết Area bằng `MES.vw_FVN_WarehouseAreaAssignment` + `MES.usp_FVN_Warehouse_SetAreaCode` **trước** khi deploy bản app này.

## Triển khai an toàn

1. Sao lưu database / chạy migration trên staging trước.
2. Chạy 127 (rồi 128) trước khi deploy app tương ứng.
3. Gán Area cho các Warehouse còn `UNASSIGNED` (bắt buộc trước bản có chặn cứng).
4. Gán scope AREA cho tài khoản / role.
5. Mở bản đồ và xác nhận tài khoản PART không thấy WIP / FG; thử cả scope SITE, AREA và WAREHOUSE.
6. Không chạy migration 127 trên production trước khi kiểm tra migration output và các Warehouse A0 hiện có.
