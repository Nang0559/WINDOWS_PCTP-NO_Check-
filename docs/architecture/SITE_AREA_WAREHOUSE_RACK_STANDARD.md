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

A0 là vị trí ảo cho hàng không cần slot vật lý cụ thể. Capacity = 999,999,999. A0 không map Location IFS. `BulkImportConfig` nhận diện A0 theo tên Warehouse + Rack và giữ hành vi mở màn hình nhập/xem lô số lượng lớn.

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

## Triển khai an toàn

1. Sao lưu database / chạy migration trên staging trước.
2. Chạy 127 trước khi deploy app có Area selector.
3. Gán Area cho các Warehouse còn `UNASSIGNED`.
4. Gán scope AREA cho tài khoản / role.
5. Mở bản đồ và xác nhận tài khoản PART không thấy WIP / FG; thử cả scope SITE, AREA và WAREHOUSE.
6. Không chạy migration 127 trên production trước khi kiểm tra migration output và các Warehouse A0 hiện có.
