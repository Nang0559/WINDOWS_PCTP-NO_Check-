# Migration 148 — quản trị khách hàng và Delivery Profile động

## Phạm vi

- Không seed cố định HVN / YMVN / HONDA TRADING.
- IFS vẫn là master khách hàng; PCTP không tạo/sửa khách hàng trong IFS.
- Admin chọn khách hàng đã đồng bộ ở `IFS.FVN_Customer`, sau đó khai báo mapping theo Site trong `MES.FVN_CustomerMap`.
- Một CustomerNo có thể được map tại nhiều Site.
- Thêm/sửa mapping: `MES.usp_FVN_CustomerMap_Save`.
- Xóa mapping trên UI: gọi `MES.usp_FVN_CustomerMap_Delete`; đây là **ngừng hoạt động**, không xóa vật lý.
- Thêm/sửa Delivery Profile: `MES.usp_FVN_DeliveryCustomerProfile_Save` (migration 142).
- Xóa Delivery Profile trên UI: gọi `MES.usp_FVN_DeliveryCustomerProfile_Delete`; đây là **ngừng hoạt động**, audit/historical rows được giữ.

## UI quản trị

Màn hình có sẵn trong **Trung tâm đồng bộ & Map IFS → Khách hàng IFS ↔ PCTP** (`FormCustomerIfsMap`). Tại đây có thể thêm mapping cho bất kỳ khách hàng nào đã đồng bộ từ IFS, sửa ShortName/ConfigKey legacy, ngừng mapping, và mở **Delivery Profile…** (`FormDeliveryCustomerProfile`) để quản lý typed profiles.

Danh sách khách hàng có thể đọc từ `MES.vFVN_CustomerSetup` hoặc `MES.FVN_CustomerMap` kết hợp `IFS.FVN_Customer`. Lọc theo Site, CustomerNo, tên, trạng thái. Không giới hạn CustomerNo bằng danh sách hard-coded.

Thao tác:
1. **Thêm**: chọn Site đang hoạt động + khách hàng IFS đang hiện diện; nhập ShortName/ConfigKey tùy chọn; gọi Save với IsActive=1.
2. **Sửa**: chỉnh ShortName/ConfigKey/trạng thái; gọi Save.
3. **Xóa/ngừng**: xác nhận; gọi CustomerMap_Delete. Procedure sẽ ngừng các Delivery Profile đang hoạt động trước, rồi ngừng mapping khách hàng; không phá lịch sử.
4. **Profile**: thêm/sửa bằng Profile_Save; xóa/ngừng bằng Profile_Delete. Chọn DeliveryMode MP/SP, OrderSource và LabelProfile phù hợp với template đã được ứng dụng đăng ký.

## Audit và bảo toàn lịch sử

Migration tạo `MES.FVN_CustomerMapAudit` append-only. Profile thay đổi vẫn được ghi vào `MES.FVN_DeliveryCustomerProfileAudit` của migration 142. Các thao tác xóa là soft-delete để giữ session/chứng từ và không làm mất khóa lịch sử. Không cho tài khoản ứng dụng trực tiếp sửa/xóa audit; cấp EXECUTE cho procedure quản trị theo role.

## Cài đặt

Chạy migration 148 theo thứ tự sau các migration giao hàng 143–147 (và sau 092, 142), trong database `FVN_PCTP`. Migration được thiết kế rerunnable. Kiểm tra ledger có version 148.

Form WinForms được nối vào màn Customer IFS ↔ PCTP hiện có; quyền dùng `MES.IFS_MAP_CENTER` / `VIEW` và `EDIT` theo Site. Menu đã có trong Trung tâm đồng bộ & Map IFS. Profile form sử dụng migration 142/148 procedures; chạy SQL migration trước khi mở màn hình.

## Migration 149 — runtime configuration for every customer

Run `149_MES_DynamicCustomerDeliveryConfiguration.sql` after migration 148. It adds a per-profile `DeliveryConfigJson` payload and append-only audit. Existing profiles are initialized to `{}`; open the profile form, select the exact Site/Customer/Mode/Source profile, and use **CẤU HÌNH ĐỘNG JSON** to enter the runtime configuration. A profile with `{}` is not executable.

The runtime JSON is nested under `Delivery`. Required identifiers are `TmpTable`, `IfsTable`, `DocQRTable`, and `ViewTablePrefix`; configure the applicable MP/SP/GiaoDB/order-table fields for that customer's actual workflow. `CoGear` requires `GearHistoryColumn`. The plant-name strategy must be `EMPTY`, `FIXED`, or `SHIP_ADDR_NO`; do not store SQL expressions in `NhaMayCase` or `DockFilterExpr`.

After the JSON has been populated:
1. The main **Giao hàng khách hàng** menu opens a dynamic customer picker filtered by the active Site and delivery profiles.
2. The delivery factory resolves the selected customer's profile from SQL; no compiled customer registry or customer-number branch is used for this entry point.
3. Legacy compatibility callers of `CustomerTableConfig` now resolve from the Site-scoped SQL map/profile data.
4. Profile-specific table, customer number, SP dock, and gear-history column values are validated before use.

The old specialized YMVN screens are legacy compatibility code. Use the dynamic main delivery entry point for normal operation; any direct legacy invocation must pass an explicit customer profile or fail closed when multiple eligible profiles exist.
