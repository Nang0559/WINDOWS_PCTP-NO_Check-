# Form → HelpKey → topic

Global F1 and title-bar `?` are attached in `WmsHelpOverlay.Start()`/`Application.Idle`. `WmsTitleBarForm` owns its own button/F1. `Main_APP` opens Dashboard Help; `WmsControlCenterBar` requests the same key explicitly. Resolver checks explicit `HelpKey`, `FormKey`, `RouteKey`, `ContextId` (property or tagged key) first, then the form alias table.

| Form family / class alias | HelpKey | Topic in app / file |
|---|---|---|
| `Main_APP` | `Dashboard` | `WMS · Hướng dẫn sử dụng` / `WmsHelpCatalog` |
| `FormMesProductionControlTower` | `MES.ProductionFlow` | MES Control Tower · Dòng chảy sản xuất / [article](mes-production-flow.md) |
| `FormCustomerOrderPart*` | `MES.CORQ` | MES · CORQ và PART theo đơn khách / [article](corq.md) |
| `FormMesComponentControlTower`, `FormYeuCauVaXuatLinhKien`, request/review/picking/issue forms | `MES.Components` | MES · Linh kiện PART và yêu cầu cấp phát / [article](mes-components.md) |
| `FormUploadKeHoachSanXuat`, `FormProductionPlanWorkflow`, `FormManualBomManagement` | `MES.Planning` | MES · Kế hoạch và xác nhận FIRM / `WmsHelpCatalog` |
| `FormDieuHanhSanXuat`, `FormProductionWorkflowTimeline`, output execution picker | `MES.Execution` | MES · Điều hành lệnh và công đoạn / `WmsHelpCatalog` |
| FG Control Tower/Flow Console, output distribution/receiving/supplement, HU packing | `MES.FinishedGoods` | MES · Chốt OK, đóng gói và nhập kho FG / [article](mes-fg.md) |
| `FormKhoLinhKien`, PO/receipt/HU lifecycle forms | `WMS.Components` | WMS · PO linh kiện và nhận hàng PART / [article](wms-components.md) |
| stocktake/control tower and incoming stocktake forms | `WMS.Stocktake` | WMS · Kiểm kê và đối soát tồn / `WmsHelpCatalog` |
| rack/location/slot forms | `WMS.Storage` | WMS · Vị trí, slot và khu vực kho / `WmsHelpCatalog` |
| `HVN_PGH`, `Edit_DH`, delivery dialogs and CORQ forms | `GiaoHang.HVN` | Giao hàng khách · HVN/CORQ / [article](delivery-corq.md) |
| YMVN delivery forms | `GiaoHang.YMVN` | Giao hàng YMVN / `WmsHelpCatalog` |
| traceability, stock/quality reports | `BaoCao.TraCuu` | Báo cáo và tra cứu / `WmsHelpCatalog` |
| quality/abnormal forms | `XuLyHangLoi` | Xử lý hàng lỗi / `WmsHelpCatalog` |
| QR reader management | `QR.MachineSwitch` | Quản lý máy đọc QR / `WmsHelpCatalog` |
| no alias or invalid key | `Help.NotMapped` | Chưa có bài hướng dẫn riêng; Trace warning emitted |

Resolver contract tests verify route key presence, business titles/search, and each Markdown image asset exists. Form-specific screenshots that require operator/DB login remain marked in [capture status](capture-status.md).
