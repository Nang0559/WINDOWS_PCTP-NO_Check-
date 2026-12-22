# Trợ giúp PCTP/MES/WMS

Trình xem trong ứng dụng dùng `WmsHelpCatalog` làm nguồn nội dung. F1 và nút trợ giúp title bar đi qua `WmsHelpContext`; HelpKey/RouteKey/ContextId explicit được ưu tiên, sau đó mới dùng mapping theo Form type. Key chưa map mở bài “Chưa có bài hướng dẫn riêng” và ghi Trace warning, không rơi về Dashboard.

Các bài chi tiết: [MES production flow](mes-production-flow.md), [PART và cấp linh kiện](mes-components.md), [FG](mes-fg.md), [WMS linh kiện](wms-components.md), [Giao hàng/CORQ](delivery-corq.md). Chất lượng ảnh và form còn chờ xác thực được ghi tại [capture status](capture-status.md).

![Ảnh chụp thật cửa sổ WMS Help, topic MES Control Tower](assets/help-viewer.png)

## Chụp ảnh form

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\capture_help_ui.ps1 `
  -ExePath .\PCTP\bin-helpverified\PCTP.exe `
  -OutDir .\docs\help\assets
```

Đăng nhập, mở đúng form, rồi nhấn Enter trong PowerShell. Chỉ gắn ảnh sau khi kiểm tra title/form, Site và dữ liệu hiển thị; che dữ liệu cá nhân/khách hàng trước khi commit. Ảnh dùng PNG native từ Win32 `PrintWindow`, không phóng đại bằng crop.

## Chụp giao diện bằng công cụ có sẵn trên Windows

Ảnh từng bài được đặt trong `docs/help/assets/` theo tên topic, ví dụ `mes-production-flow.png`, `mes-components.png`, `wms-components.png`. Help viewer tải ảnh tương ứng nếu file có trong output build; nếu thiếu, nó hiện hướng dẫn capture thay vì khung trống. Sau khi chụp, đổi tên PNG theo `ScreenshotFileName` trong `WmsHelpTopic` để viewer gắn tự động.

Lệnh mặc định tự chọn `PCTP.exe` mới nhất trong `PCTP/bin-*`:

```powershell
.\tools\capture_help_ui.ps1
```

Hoặc chỉ định exe/output:

```powershell
.\tools\capture_help_ui.ps1 -ExePath .\PCTP\bin-helpverified\PCTP.exe -OutDir .\docs\help\assets
```
