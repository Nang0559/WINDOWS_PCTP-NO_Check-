# Trợ giúp PCTP/MES/WMS

Trình xem trong ứng dụng dùng `WmsHelpCatalog` làm nguồn nội dung. F1 và nút trợ giúp title bar đi qua `WmsHelpContext`; HelpKey/RouteKey/ContextId explicit được ưu tiên, sau đó mới dùng mapping theo Form type. Key chưa map mở bài “Chưa có bài hướng dẫn riêng” và ghi Trace warning, không rơi về Dashboard.

Các bài chi tiết: [MES production flow](mes-production-flow.md), [PART và cấp linh kiện](mes-components.md), [FG](mes-fg.md), [WMS linh kiện](wms-components.md), [Giao hàng/CORQ](delivery-corq.md). Chất lượng ảnh và form còn chờ xác thực được ghi tại [capture status](capture-status.md).

![Ảnh chụp thật cửa sổ WMS Help, topic MES Control Tower](assets/help-viewer.png)

## Chụp ảnh form

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\capture_help_ui.ps1 `
  -ExePath .\PCTP\bin-menuaudit-final\PCTP.exe `
  -OutDir .\docs\help\assets
```

Đăng nhập, mở đúng form, rồi nhấn Enter trong PowerShell. Chỉ gắn ảnh sau khi kiểm tra title/form, Site và dữ liệu hiển thị; che dữ liệu cá nhân/khách hàng trước khi commit. Ảnh dùng PNG native từ Win32 `PrintWindow`, không phóng đại bằng crop.

## Chụp giao diện bằng công cụ có sẵn trên Windows

Ảnh từng bài được đặt trong `docs/help/assets/` theo tên topic, ví dụ `MES.ProductionFlow.png`, `MES.Components.png`, `WMS.Components.png`. Help viewer tải ảnh tương ứng nếu file có trong output build; nếu thiếu, nó hiện hướng dẫn capture thay vì khung trống. Sau khi chụp, đổi tên PNG theo `ScreenshotFileName` trong `WmsHelpTopic` để viewer gắn tự động.

Lệnh mặc định tự chọn `PCTP.exe` mới nhất trong `PCTP/bin-*`:

```powershell
.\tools\capture_help_ui.ps1
```

Hoặc chỉ định exe/output:

```powershell
.\tools\capture_help_ui.ps1 -ExePath .\PCTP\bin-menuaudit-final\PCTP.exe -OutDir .\docs\help\assets
```

## Chụp ảnh theo HelpKey và kiểm tra coverage

Chạy interactive, đăng nhập app, mở đúng form rồi mở cửa sổ WMS Help. Script liệt kê HWND của PCTP, chọn cửa sổ Help để capture PNG `<HelpKey>.png`, sau đó cập nhật `help-image-manifest.json`:

```powershell
.\tools\capture_help_ui.ps1 -ExePath .\PCTP\bin-menuaudit-final\PCTP.exe -Interactive
```

Menu chỉ hiện HelpKey còn thiếu kèm tiêu đề; Enter chụp key đầu tiên, nhập số để chọn mục khác. Chạy kiểm tra coverage (exit code 1 nếu còn thiếu PNG thật):

```powershell
.\tools\capture_help_ui.ps1 -CheckCoverage
```

`Help.NotMapped` là cảnh báo theo ngữ cảnh, không phải bài trong cây và không yêu cầu ảnh riêng.

## Tự chụp toàn bộ topic Help offline

Sau khi build app, chạy harness capture an toàn; nó chỉ tạo `FormWmsHelp` cho từng topic, không mở form nghiệp vụ và không kết nối/ghi DB. Thành công ghi `<HelpKey>.png` vào assets và `HelpAssets` cạnh exe; lỗi capture được ghi trong manifest ở `skipped` với lý do.

```powershell
dotnet run --project .\tools\HelpCapture\HelpCapture.csproj -c Release -- --capture-help-all .\PCTP\bin-menuaudit-final\PCTP.dll .\docs\help\assets .\docs\help\help-image-manifest.json
```

Additional menu groups now have dedicated topics and articles: [Master/IFS Map](mes-master-data.md), [system configuration](system-configuration.md), and [PCTP AI](pctp-ai.md). The complete per-form family map is in [form-map.md](form-map.md).
