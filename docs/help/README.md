# Trợ giúp PCTP/MES/WMS

Trình xem trong ứng dụng dùng `WmsHelpCatalog` làm nguồn nội dung. F1 và nút trợ giúp title bar đi qua `WmsHelpContext`; HelpKey/RouteKey/ContextId explicit được ưu tiên, sau đó mới dùng mapping theo Form type. Key chưa map mở bài “Chưa có bài hướng dẫn riêng” và ghi Trace warning, không rơi về Dashboard.

Các bài chi tiết: [MES production flow](mes-production-flow.md), [PART và cấp linh kiện](mes-components.md), [FG](mes-fg.md), [WMS linh kiện](wms-components.md), [Giao hàng/CORQ](delivery-corq.md). Chất lượng ảnh và form còn chờ xác thực được ghi tại [capture status](capture-status.md).

![Ảnh chụp thật cửa sổ WMS Help, topic MES Control Tower](assets/help-viewer.png)

## Chụp ảnh form

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\help\Capture-PctpWindow.ps1 `
  -AppPath .\PCTP\bin-helpfinal\PCTP.exe `
  -WindowTitle "MES CONTROL TOWER" `
  -OutputPath .\docs\help\assets\mes-production-flow.png
```

Đăng nhập, mở đúng form, rồi nhấn Enter trong PowerShell. Chỉ gắn ảnh sau khi kiểm tra title/form, Site và dữ liệu hiển thị; che dữ liệu cá nhân/khách hàng trước khi commit. Ảnh dùng PNG native từ Win32 `PrintWindow`, không phóng đại bằng crop.
