# Form Ã¢â€ â€™ HelpKey Ã¢â€ â€™ topic

Global F1 and title-bar `?` are attached in `WmsHelpOverlay.Start()`/`Application.Idle`. `WmsTitleBarForm` owns its own button/F1. `Main_APP` opens Dashboard Help; `WmsControlCenterBar` requests the same key explicitly. Resolver checks explicit `HelpKey`, `FormKey`, `RouteKey`, `ContextId` (property or tagged key) first, then the form alias table.

| Form family / class alias | HelpKey | Topic in app / file |
|---|---|---|
| `Main_APP` | `Dashboard` | `WMS Ã‚Â· HÃ†Â°Ã¡Â»â€ºng dÃ¡ÂºÂ«n sÃ¡Â»Â­ dÃ¡Â»Â¥ng` / `WmsHelpCatalog` |
| `FormMesProductionControlTower` | `MES.ProductionFlow` | MES Control Tower Ã‚Â· DÃƒÂ²ng chÃ¡ÂºÂ£y sÃ¡ÂºÂ£n xuÃ¡ÂºÂ¥t / [article](mes-production-flow.md) |
| `FormCustomerOrderPart*` | `MES.CORQ` | MES Ã‚Â· CORQ vÃƒÂ  PART theo Ã„â€˜Ã†Â¡n khÃƒÂ¡ch / [article](corq.md) |
| `FormMesComponentControlTower`, `FormYeuCauVaXuatLinhKien`, request/review/picking/issue forms | `MES.Components` | MES Ã‚Â· Linh kiÃ¡Â»â€¡n PART vÃƒÂ  yÃƒÂªu cÃ¡ÂºÂ§u cÃ¡ÂºÂ¥p phÃƒÂ¡t / [article](mes-components.md) |
| `FormUploadKeHoachSanXuat`, `FormProductionPlanWorkflow`, `FormManualBomManagement` | `MES.Planning` | MES Ã‚Â· KÃ¡ÂºÂ¿ hoÃ¡ÂºÂ¡ch vÃƒÂ  xÃƒÂ¡c nhÃ¡ÂºÂ­n FIRM / `WmsHelpCatalog` |
| `FormDieuHanhSanXuat`, `FormProductionWorkflowTimeline`, output execution picker | `MES.Execution` | MES Ã‚Â· Ã„ÂiÃ¡Â»Âu hÃƒÂ nh lÃ¡Â»â€¡nh vÃƒÂ  cÃƒÂ´ng Ã„â€˜oÃ¡ÂºÂ¡n / `WmsHelpCatalog` |
| FG Control Tower/Flow Console, output distribution/receiving/supplement, HU packing | `MES.FinishedGoods` | MES Ã‚Â· ChÃ¡Â»â€˜t OK, Ã„â€˜ÃƒÂ³ng gÃƒÂ³i vÃƒÂ  nhÃ¡ÂºÂ­p kho FG / [article](mes-fg.md) |
| `FormKhoLinhKien`, PO/receipt/HU lifecycle forms | `WMS.Components` | WMS Ã‚Â· PO linh kiÃ¡Â»â€¡n vÃƒÂ  nhÃ¡ÂºÂ­n hÃƒÂ ng PART / [article](wms-components.md) |
| stocktake/control tower and incoming stocktake forms | `WMS.Stocktake` | WMS Ã‚Â· KiÃ¡Â»Æ’m kÃƒÂª vÃƒÂ  Ã„â€˜Ã¡Â»â€˜i soÃƒÂ¡t tÃ¡Â»â€œn / `WmsHelpCatalog` |
| rack/location/slot forms | `WMS.Storage` | WMS Ã‚Â· VÃ¡Â»â€¹ trÃƒÂ­, slot vÃƒÂ  khu vÃ¡Â»Â±c kho / `WmsHelpCatalog` |
| `HVN_PGH`, `Edit_DH`, delivery dialogs and CORQ forms | `GiaoHang.HVN` | Giao hÃƒÂ ng khÃƒÂ¡ch Ã‚Â· HVN/CORQ / [article](delivery-corq.md) |
| YMVN delivery forms | `GiaoHang.YMVN` | Giao hÃƒÂ ng YMVN / `WmsHelpCatalog` |
| traceability, stock/quality reports | `BaoCao.TraCuu` | BÃƒÂ¡o cÃƒÂ¡o vÃƒÂ  tra cÃ¡Â»Â©u / `WmsHelpCatalog` |
| quality/abnormal forms | `XuLyHangLoi` | XÃ¡Â»Â­ lÃƒÂ½ hÃƒÂ ng lÃ¡Â»â€”i / `WmsHelpCatalog` |
| QR reader management | `QR.MachineSwitch` | QuÃ¡ÂºÂ£n lÃƒÂ½ mÃƒÂ¡y Ã„â€˜Ã¡Â»Âc QR / `WmsHelpCatalog` |
| IFS/Master setup forms (map center, Site, Work Center, Line/Shift/Gear, warehouse map, sales parts, pack spec) | `MES.MasterData` | [mes-master-data.md](mes-master-data.md) |
| Security, document/data/menu designers, LOT, history/data lifecycle, label tools | `System.Configuration` | [system-configuration.md](system-configuration.md) |
| PCTP AI model, SQL/source settings, knowledge admin, assistant | `PCTP.AI` | [pctp-ai.md](pctp-ai.md) |
| `FormModuleFlow` | `HelpKey` derived from module key (`MES.Components`, `MES.ProductionFlow`, `MES.FinishedGoods`, `GiaoHang.HVN`, `WMS.Stocktake`, `MES.MasterData`, `System.Configuration`) | `WmsHelpCatalog` |
| `UiScreenRuntimeForm` | Explicit `HelpKey` by known screen code; unknown screen uses safe fallback | `WMS.Components`, `MES.Planning`, `MES.Execution`, `MES.FinishedGoods`, `MES.CORQ` or fallback |
