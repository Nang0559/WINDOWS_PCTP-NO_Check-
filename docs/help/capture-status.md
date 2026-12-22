# Trạng thái chụp giao diện

## Điều kiện phiên chụp hiện tại

Đã mở bản Release thật `PCTP.exe` trong Windows session 9. Ứng dụng dừng ở màn đăng nhập yêu cầu tên người dùng và mật khẩu; phiên làm việc này không có thông tin đăng nhập test được cấp, nên không thể vào dữ liệu/form MES hoặc WMS để chụp chúng. Chụp `PrintWindow` vẫn hoạt động dù `CopyFromScreen` báo invalid handle. Không dùng dữ liệu hoặc screenshot giả.

Ảnh xác nhận gate đăng nhập:

![PCTP login gate; no credentials entered](assets/login-gate.png)

Ảnh Help viewer chụp thật bằng harness WinForms/Win32 `PrintWindow`; form Help và bài MES đã render nhưng chưa gắn screenshot nghiệp vụ vì thiếu login:

![WMS Help viewer, MES production-flow topic](assets/help-viewer.png)

Ảnh chẩn đoán viewer cũ dùng WebView2; đã bỏ phụ thuộc runtime ngoài trong bản hiện tại để dialog lỗi không chặn Help:

![Earlier WebView2 runtime error capture](assets/capture-help-runtime.png)

## Ma trận ảnh form

| Form/topic | Trạng thái ảnh | Ghi chú |
|---|---|---|
| Login gate | Đã chụp | Ảnh thật, không có dữ liệu nhạy cảm/đăng nhập. |
| MES Control Tower · `MES.ProductionFlow` | Chưa chụp | Cần tài khoản DB test và Site scope. |
| MES Component Console · `MES.Components` | Chưa chụp | Cần tài khoản DB test, Demand/LOT mẫu. |
| MES CORQ · `MES.CORQ` | Chưa chụp | Cần request/LOT mẫu trên DB test. |
| MES kế hoạch · `MES.Planning` | Chưa chụp | Cần quyền plan test; không tự FIRM dữ liệu DB. |
| MES execution · `MES.Execution` | Chưa chụp | Cần order/LOT fixture test. |
| MES FG · `MES.FinishedGoods` | Chưa chụp | Cần output/package/receipt mẫu; không thực hiện ghi kho. |
| WMS PART/PO · `WMS.Components` | Chưa chụp | Cần PO/tem mẫu trên DB test. |
| Giao hàng/CORQ · `GiaoHang.HVN` | Chưa chụp | Cần chứng từ test; không xuất kho. |

Tool chụp lại các form sau khi operator đăng nhập/mở màn hình: `scripts/help/Capture-PctpWindow.ps1`. Help viewer hiển thị rõ “chưa có ảnh” cho topic chưa có PNG đã xác thực.
