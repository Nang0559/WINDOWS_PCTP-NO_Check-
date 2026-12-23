# MENU_AUDIT_OVERNIGHT — checkpoint 2026-12-22

## Phạm vi, bằng chứng và giới hạn

Đã đi theo 8 nhánh menu được yêu cầu, kể cả các nhánh thu gọn. Nguồn menu là `PCTP/Shell/Main_APP.Menu.cs` + `Main_APP.cs`; route F1 là `PCTP/Shell/Help/WmsHelpContext.cs`, `WmsHelpService.cs`, `FormModuleFlow.cs` và `UiScreenRuntimeForm.cs`. SQL được rà tĩnh trong `SQL/FVN_PCTP/{02_MasterData,03_Warehouse,04_Delivery,05_MES,06_Programmability,08_Security,09_Tests}` cùng hướng dẫn `SQL/FVN_PCTP/05_MES/README.md`; không kết nối DB và không chạy migration. Tài liệu/topic/ảnh được kiểm qua `docs/help/` và manifest.

`PASS` có nghĩa là source/route/topic contract kiểm được tĩnh. `WARN` nghĩa là cần fixture/quyền/DB test để xác nhận hành vi thật. Ảnh tự động chụp là PNG thật của cửa sổ `FormWmsHelp` cho từng topic theo tùy chọn đã cho phép; chúng không được ghi nhãn là ảnh form vận hành. Màn hình nghiệp vụ cần account/data DB vẫn cần UAT chụp riêng.

## 1. WMS — Linh kiện PART

| Menu | Trạng thái | Lệch/lớp và bằng chứng | Tự quyết, tác động và kiểm chứng |
|---|---|---|---|
| Sơ đồ chức năng | FIXED | C#: `FormModuleFlow.HelpKey` theo module; topic `MES.Components`. | Dùng key theo module thay vì Dashboard; không đổi quyền mở stage. Contract build. |
| Điều hành linh kiện MES | PASS | C#: `FormKhoLinhKien` → `WMS.Components`; SQL: `03_Warehouse`/MES component schema; MD: `wms-components.md`. | Giữ handler và service hiện có; DB/site/LOT cần UAT. |
| Upload PO | WARN | C#: `UiScreenRuntimeForm` nhận `WMS.Components` cho `COMPONENT_PO`; SQL: UI screen catalog/layout phụ thuộc DB; MD: WMS Components. | Không giả lập layout DB; yêu cầu kiểm tra menu screen đã approve và PO fixture. |
| Kiểm kê hàng về (QR) | WARN | C#: incoming-HU aliases → `WMS.Components`; SQL: receipt/slot prerequisites; MD: WMS Components. | Giữ reader hiện có; chưa xác nhận QR/LOT/slot bằng DB fixture. |
| Tách/Ghép/Vòng đời HU linh kiện | PASS | C#: HU lifecycle/merge aliases → `WMS.Components`; SQL: HU contract và unique identity giữ nguyên; MD: WMS Components. | Không đổi `LabelId`, QR hoặc uniqueness; kiểm source/build. |
| Chứng từ NO_TRACK/bổ sung/trả thừa | PASS | C#: request/voucher aliases → `MES.Components`; SQL: demand/request guards 402/403/404 được giữ; MD: `mes-components.md`. | Không hạ guard; DB test cần xác nhận trạng thái và Site. |
| Soạn FIFO | PASS | C#: `FormLotPlanPicking` → `MES.Components`; SQL: issue/FIFO source tĩnh; MD: PART article. | Giữ logic FIFO; không sửa KhoCore. |
| Xuất PART → WIP | PASS | C#: request/issue → `MES.Components`; SQL: 402/403/404 không đổi; MD: PART article. | Chỉ ghi nhận source contract; chưa xác nhận tồn/LOT thật. |
| Xuất PART theo CORQ | PASS | C#: `FormCustomerOrderPart*` → `MES.CORQ`; SQL: CORQ legacy/canonical tách kênh; MD: `corq.md`. | Không ép HU lên kênh legacy khi schema chưa chứng minh. |
| Quét xuất PART → FG | PASS | C#: CORQ issue/receive → `MES.CORQ`; SQL: dispatch/receive mapping đọc tĩnh; MD: CORQ article. | Giữ Site/LOT/Qty guard hiện có; runtime cần DB test. |
| Truy xuất & giám sát | PASS | C#: `FormTruyXuatLinhKien` + component Control Tower → `MES.Components`; ảnh topic có manifest. | Thêm alias cụ thể để tránh fallback; không suy diễn reader thiếu. |

## 2. Sản xuất MES

| Menu | Trạng thái | Lệch/lớp và bằng chứng | Tự quyết, tác động và kiểm chứng |
|---|---|---|---|
| Sơ đồ chức năng | FIXED | C#: `FormModuleFlow` sản xuất → `MES.ProductionFlow`; ảnh/manifest có. | Không đổi stage action. |
| MES Control Tower — Dòng chảy sản xuất | PASS | C#: `FormMesProductionControlTower`; SQL/readme + ADL-09 ghi KPI scope; MD: `mes-production-flow.md`. | Giữ Control Tower read-only; DB UAT vẫn cần Site/date fixture. |
| Kế hoạch sản xuất | PASS | C#: planning/runtime aliases → `MES.Planning`; SQL: ProductPartSource và 402/403/404 được giữ; MD: FIRM instructions. | Không sửa guard/migration; cần test IFS/MANUAL trên DB test. |
| Điều hành sản xuất MES | PASS | C#: `FormDieuHanhSanXuat` → `MES.Execution`; SQL: workflow source được giữ; MD: execution topic. | Không sửa nghiệp vụ cốt lõi; workflow fixture chưa có. |
| BOM | PASS | C#: `FormManualBomManagement` → `MES.Planning`; SQL: BOM/revision source tĩnh; MD: planning topic. | Không suy luận hiệu lực BOM từ DB offline. |

## 3. Kho thành phẩm

| Menu | Trạng thái | Lệch/lớp và bằng chứng | Tự quyết, tác động và kiểm chứng |
|---|---|---|---|
| Sơ đồ chức năng | FIXED | C#: `FormModuleFlow` thành phẩm → `MES.FinishedGoods`. | Giữ navigation và quyền từng stage. |
| Bản đồ kho | PASS | C#: `MainStockSV` → `WMS.Storage`; SQL: warehouse/location sources; Help topic/ảnh có. | Không gọi `KhoCore` ngoài luồng hiện hữu. |
| Tồn kho thành phẩm | PASS | C#: `TONKHOTP` → `MES.FinishedGoods`; SQL: stock view/read path; MD: FG article. | Không xác nhận số dư runtime khi không có DB. |
| Điều chỉnh tồn kho LOT | PASS | C#: `FormDieuChinhTonKhoLot` → `MES.FinishedGoods`; SQL: guarded adjustment source tĩnh. | Giữ quyền/transaction; yêu cầu DB test cho số lượng và audit. |
| Chuyển/Thu hồi nội bộ | PASS | C#: `FormChuyenHangNoiBo`/`FormThuHoiHangNoiBo` → `MES.FinishedGoods`; SQL: transfer source reviewed. | Giữ workflow giao dịch; không tự chạy posting. |
| Tách/Ghép/Vòng đời HU FG | PASS | C#: packing/HU lifecycle aliases → `MES.FinishedGoods`; HU v3/LabelId không đổi. | Ảnh là Help topic; HU thực cần test scan. |
| Nhận PART → FG | PASS | C#: CORQ receive → `MES.CORQ`; SQL: channel-specific receipt source. | Không gộp stock ngoài service hiện có. |
| Control Tower kho TP | PASS | C#: `FormMesFgControlTower` → `MES.FinishedGoods`; SQL view/runtime cần DB. | Giữ read-only; WARN runtime data chưa có. |
| Quản lý luồng dữ liệu kho TP | PASS | C#: `FormMesFgFlowConsole` → `MES.FinishedGoods`; MD: `mes-fg.md`. | Giữ console/service; chưa xác minh ledger DB. |

## 4. Giao hàng

| Menu | Trạng thái | Lệch/lớp và bằng chứng | Tự quyết, tác động và kiểm chứng |
|---|---|---|---|
| Sơ đồ chức năng | FIXED | C#: flow key `GIAOHANG` → `GiaoHang.HVN`. | Không đổi handler. |
| Upload đơn hàng khách | PASS | C#: upload center → `GiaoHang.HVN`; SQL: order staging source; MD: `delivery-corq.md`. | Import/sample DB chưa chạy; WARN runtime. |
| Quản lý/Lịch sử upload | PASS | C#: manage/import-history aliases → `GiaoHang.HVN`. | Giữ upload/validation workflow; DB fixture cần UAT. |
| Phiếu giao hàng | PASS | C#: picker/HVN/YMVN forms → delivery topics; SQL: channel separation giữ nguyên. | Không đoán FK pallet/chứng từ cho legacy. |
| Hàng chờ giao | PASS | C#: `FormHangChoGiao` → `GiaoHang.HVN`; SQL: stock export source. | Chống trùng/xuất vượt tồn cần DB UAT. |
| Truy xuất giao hàng (QR/LOT) | PASS | C#: report/trace → `BaoCao.TraCuu`; QR topic assets có. | Chỉ kết luận quan hệ có trong source; không claim mọi CORQ legacy có HU link. |
| Cấu hình máy đọc QR/giờ/tem | FIXED | C#: QR reader, `UF_CHANGETIME`, `FormLabelCenter` route tới QR/system topic. | Không đổi QR payload hoặc identity. |

## 5. Kiểm kê kho & Nhập kho / QC / Xử lý lỗi

| Menu | Trạng thái | Lệch/lớp và bằng chứng | Tự quyết, tác động và kiểm chứng |
|---|---|---|---|
| Lịch sử kho/QC/in tem HU | PASS | C#: reports and label history route; `BaoCao.TraCuu`; SQL read path only. | Không thêm ghi nghiệp vụ vào report. |
| Kiểm kê MES (PART/WIP/FG) | PASS | C#: `FormMesStocktake` → `WMS.Stocktake`; SQL stocktake flow source. | Giữ Area/Site scope; DB fixture needed. |
| Control Tower kiểm kê | PASS | C#: stocktake tower/console → `WMS.Stocktake`; topic asset exists. | Read-only role/scope chưa UAT. |
| Nhập FG — QR | WARN | C#: `FormNhapKhoTienTrinh` → `NhapKho.QR`; SQL: receipt/QR needs DB. | Không tự nhận dữ liệu mẫu hoặc chạy receipt. |
| Phiếu chờ xử lý | PASS | C#: `FormQuanLyTienTrinhHangLoi` → `XuLyHangLoi`; source workflow. | Giữ owner transaction/service. |
| Quản lý tiến trình | PASS | C#: abnormal workflow route → `XuLyHangLoi`; MD catalog topic. | DB transition fixture chưa có. |
| QC chờ định hướng/xác nhận cuối | FIXED | C#: `FormQCDinhHuong`, `FormQCXacNhanCuoi`, initial-QC/rework aliases → `XuLyHangLoi`. | Bổ sung route alias; không đổi status/quantity logic. |

## 6. Thiết lập Master (IFS & Map)

| Menu | Trạng thái | Lệch/lớp và bằng chứng | Tự quyết, tác động và kiểm chứng |
|---|---|---|---|
| Sơ đồ chức năng | FIXED | `ModuleFlowCatalog.Master` → `MES.MasterData`. | Route tĩnh. |
| Đồng bộ & Map IFS | FIXED | map center/sync forms → `MES.MasterData`; article + image. | Không gọi đồng bộ thật trong audit. |
| Khách hàng & Delivery Profile | PASS | `FormCustomerIfsMap` → `MES.MasterData`; SQL master mapping source. | Customer fixture/DB not available. |
| Quy cách đóng gói | PASS | `FormFvnPackagingSpec` → `MES.MasterData`; không nối reader WIP/FG tùy tiện. | Giữ schema/validation, cần DB values để xác nhận. |
| Rule PART → FG | PASS | `FormCustomerOrderPartRules` → `MES.CORQ`. | Không đổi rule SQL. |
| ⑦ Inventory/Sales Part | FIXED | `FormSalesPartInventoryVariant` → `MES.MasterData`. | Route alias added; giữ dữ liệu IFS source read-only. |
| ⑧ Cross Reference IFS | FIXED | `FormSalesPartManagement` → `MES.MasterData`. | Route alias added; write-back IFS không được suy diễn. |
| Đồng bộ IFS → FVN_PCTP | PASS | `FormIfsSync` → `MES.MasterData`; SQL/catalog dependency noted. | Không chạy sync. |
| Khai báo Site | FIXED | `FormSiteSetup` → `MES.MasterData`. | Route alias added, SQL untouched. |
| ① Work Center/bộ phận | FIXED | `FormDepartmentCodeCrossRef` → `MES.MasterData`. | Map source tĩnh; DB check deferred. |
| ② Chuyền 5 ↔ 3 ký tự | FIXED | `FormLineCodeCrossRef` → `MES.MasterData`. | Route alias added. |
| ③ Work Center ↔ Bộ phận | FIXED | `FormWorkCenterDepartmentLink` → `MES.MasterData`. | Route alias added. |
| ④ Chuyền theo Site | FIXED | `FormProductionLineSetup` → `MES.MasterData`. | Route alias added. |
| ④a Ca/Gear | FIXED | `FormShiftGearSetup` → `MES.MasterData`. | Route alias added. |
| ④b Mã hàng theo chuyền | FIXED | `FormProductionLinePart` → `MES.MasterData`. | Route alias added. |
| ④c SemiTrack | FIXED | `FormProductionPartTrackingPolicy` → `MES.MasterData`; `ProductPartSource` guards remain unchanged. | No migration changes; fixture deferred. |
| ⑤ Warehouse/Location + ⑤b Area + ⑥ Rack/Slot | FIXED | warehouse map/area/rack forms → `MES.MasterData` or `WMS.Storage`. | Mapping source documented; Site/Location values require DB test. |

## 7. Cấu hình hệ thống

| Menu | Trạng thái | Lệch/lớp và bằng chứng | Tự quyết, tác động và kiểm chứng |
|---|---|---|---|
| Sơ đồ chức năng | FIXED | `ModuleFlowCatalog.HeThong` → `System.Configuration`. | Dynamic flow key. |
| Công cụ MES dùng chung | PASS | HU QR inspector → `System.Configuration`; HU v3 identity preserved. | Không đổi QR. |
| Tài khoản & phân quyền | PASS | `FormSecurityAdministration` → `System.Configuration`; SQL authorization remains. | No permission/data fixture available. |
| Thiết kế chứng từ/nguồn dữ liệu/menu | PASS | Document designer, `UiDataSourceForm`, menu designer route → System topic. | Existing approval guards unchanged. |
| Quy tắc & cấu trúc LOT | PASS | Lot code/layout forms → `System.Configuration`; SQL source reviewed. | No formula changes without fixture. |
| HOT/WARM/COLD | PASS | Unified history → `System.Configuration`; lifecycle article. | Data retention state unavailable. |
| Vòng đời dữ liệu | PASS | `FormDataLifecycleAdmin` route. | No lifecycle operation executed. |
| Bắt buộc FIFO | WARN | Existing legacy handler retained; SQL/function config must be validated against deployed data. | No policy assumption or DB edit. |
| Image Control | FIXED | `FrmImageControl` → `System.Configuration`. | Alias added; runtime files not altered. |
| Đổi mật khẩu/Đăng xuất | WARN | Shell actions may not create an independent help form; user/session flow not opened in capture. | No credential/session action executed. |

## 8. PCTP AI

| Menu | Trạng thái | Lệch/lớp và bằng chứng | Tự quyết, tác động và kiểm chứng |
|---|---|---|---|
| PCTP AI: Model | FIXED | `FormAiSettings` → `PCTP.AI`; topic/PNG/manifest added. | No model endpoint/settings read or edited. |
| Kết nối SQL & mã nguồn | FIXED | `FormAiDataSettings` → `PCTP.AI`; guidance forbids secret output. | No secret/config inspected. |
| Tài liệu kiến thức | FIXED | `FormAiKnowledgeAdmin` → `PCTP.AI`. | No private/production docs ingested. |
| PCTP AI Assistant | FIXED | `FormAiAssistant` → `PCTP.AI`; docs include guard, timeout/retry/fallback, anti-invention and log hygiene. | This is contract guidance; model runtime not available. |

## Checkpoint tổng hợp

| Cụm | Kết quả | Lý do/tác động |
|---|---|---|
| 1–8 — C# route/topic | FIXED/PASS | Bổ sung dedicated `MES.MasterData`, `System.Configuration`, `PCTP.AI`; explicit routes cho flow module, UI runtime known screens, inventory/quality/config forms. Unknown dynamic screen vẫn fail-safe về banner fallback. |
| 1–8 — SQL | WARN | Đã đối chiếu source/readme và guards 402/403/404 tĩnh; DB test/fixtures không được cấp trong phiên, không kết luận runtime tồn tại/trạng thái guard. Không sửa SQL/migration. |
| 1–8 — Markdown/ảnh | FIXED | Có 28 HelpKey PNG thật từ cửa sổ Help, manifest 28 entries, 0 skipped; bổ sung bài Master/System/AI. PNG là topic-view capture, không phải ảnh nghiệp vụ thật. |
| Safety | PASS | Không chạm 337, 386–394, 402–404, KhoCore, ReceiptComplete, QR/LabelId hoặc hu guards. Không đọc/ghi secret, không áp SQL DB. |

## Lệnh kiểm chứng nhanh

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\capture_help_ui.ps1 -CheckCoverage
dotnet build .\PCTP\PCTP.Net10.csproj -c Release --no-restore -p:IntermediateOutputPath=obj-menuaudit-final\Release\net10.0-windows\ -p:OutDir=bin-menuaudit-final\
dotnet test .\PCTP.QC.Tests\PCTP.QC.Tests.csproj -c Release --no-build --no-restore -p:OutDir=bin-menuaudit-tests\ --filter FullyQualifiedName~WmsHelpMappingContractTests --blame-hang-timeout 30s
git diff --check
```

### Kết quả chạy checkpoint

- App isolated Release: `bin-menuaudit-final`, build đạt 0 lỗi (MSB3539 và DX1000 warnings). HelpCapture Release build đạt 0 lỗi/0 cảnh báo. QC test project compile đạt 0 lỗi, có 20 warnings hiện hữu.
- `HelpCapture --capture-help-all`: `28 captured, 0 skipped`; manifest có 28 topic, 0 skipped, đủ window title. `capture_help_ui.ps1 -CheckCoverage`: đạt đủ 28 PNG + manifest entries.
- Focused VSTest (`WmsHelpMappingContractTests`, `--blame-hang-timeout 30s`) chỉ in nhận diện test assembly rồi im lặng; không phát kết quả trong khoảng 40 giây và đã dừng tiến trình. Trạng thái test runtime: `BLOCKED` bởi testhost; không claim pass.
- `git diff --check`: đạt. SQL/DB behavior: `WARN/BLOCKED` do không có DB fixture/connection trong lượt này.
