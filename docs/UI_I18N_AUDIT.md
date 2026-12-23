# UI internationalization audit — 2026-12-23

## Scope and method

Static UI-source sweep under `PCTP/` covered 159 C# files declaring a Form/UserControl-like type. The sweep looked for hard-coded display text, tab captions, column headers, and `FvnGridLocalizer` use. It is not a runtime visual inspection. `FvnGridLocalizer` applies to DevExpress `GridView`; WinForms `DataGridView` columns require explicit Vietnamese `HeaderText` while preserving `Name` and `DataPropertyName`.

## Fixed

| Form | Tab/Grid | Status | File changed |
|---|---|---|---|
| `FormProductStructureGraphic` | All six tabs, toolbar, revision/summary labels, tree/context actions, Graphical Structure grid and Where-Used grid | FIXED | `PCTP/Modules/MesBom/FormProductStructureGraphic.cs` |

Localized tab captions: **Cấu trúc BOM**, **Nơi sử dụng**, **Phiên bản**, **Lệnh thay đổi kỹ thuật**, **Phân bổ chi phí sản phẩm phụ**, **Thuộc tính**. Main grid captions include Dòng, Mã linh kiện, Mô tả linh kiện, ĐVT, SL trên mỗi cụm, Công đoạn, Tỷ lệ hao hụt, Hạng mục tiêu hao, Tiêu hao cụm ảo, Ngày hiệu lực từ/đến. Where-Used columns and actions are Vietnamese too. Data column keys and export data headers remain unchanged (`Name`/`DataPropertyName` and `DataTable.ColumnName` are still technical keys).

The form uses WinForms `DataGridView`, so the existing `FvnGridLocalizer` contract was left unchanged; display captions are assigned locally. Other `FvnGridLocalizer` call sites were not altered.

Grid values `ConsumptionItem=Consumed` and `PhantomConsume=Not Phantom Consume` are localized through `FvnGridLocalizer.LocalizeValue` during cell formatting. The bound `DataTable` retains raw values; the CSV path reads the data table and is unchanged.

## WARN inventory

The static sweep found mixed English/technical UI literals or display text candidates in the following files. These are WARN for contextual review, not confirmed untranslated screens: product terms such as Site, LOT, BOM, MES, PART, WIP, FG, UOM, IFS, UTC and technical export/data labels may be intentional. Files already use Vietnamese text extensively; the candidate scan cannot infer whether each token is a UI label, identifier, sample, or explanatory text. No business/SQL behavior was changed in these files.

| Form/UserControl | Tab/Grid or candidate surface | Status | File |
|---|---|---|---|
| `FormAiAssistant` | assistant status/message text | WARN | `PCTP/AI/FormAiAssistant.cs` |
| `FormAiDataSettings` | configuration labels | WARN | `PCTP/AI/FormAiDataSettings.cs` |
| `FormAiKnowledgeAdmin` | question/history grid | WARN | `PCTP/AI/FormAiKnowledgeAdmin.cs` |
| `LoginForm` | sign-in surface | WARN | `PCTP/Security/LoginForm.cs` |
| `WmsControlCenterBar` | search/help strip | WARN | `PCTP/Shell/Widgets/WmsControlCenterBar.cs` |
| `WmsFgHomePanel` | FG dashboard | WARN | `PCTP/Shell/Widgets/WmsFgHomePanel.cs` |
| `WmsRoleInsightPanel` | role insight grid | WARN | `PCTP/Shell/Widgets/WmsRoleInsightPanel.cs` |
| `FormFvnHuTemplateCatalog` | template catalogue | WARN | `PCTP/Shared/Labels/FormFvnHuTemplateCatalog.cs` |
| `FormFvnLabelInspector` | sample/content grids | WARN | `PCTP/Shared/Labels/FormFvnLabelInspector.cs` |
| `FormFvnPackagingSpec` | packaging specification grid | WARN | `PCTP/Shared/Labels/FormFvnPackagingSpec.cs` |
| `FormCustomerOrderPartIssue` | issue instruction/status text | WARN | `PCTP/Modules/CustomerOrderPart/FormCustomerOrderPartIssue.cs` |
| `FormCustomerOrderPartQueue` | IFS outbox tab | WARN | `PCTP/Modules/CustomerOrderPart/FormCustomerOrderPartQueue.cs` |
| `FormUnifiedHistory` | BOM/production timeline | WARN | `PCTP/Modules/DataLifecycle/FormUnifiedHistory.cs` |
| `FormDepartmentCodeCrossRef` | Work Center mapping grid | WARN | `PCTP/Modules/IfsSync/FormDepartmentCodeCrossRef.cs` |
| `FormIfsMapCenter` | IFS map grid | WARN | `PCTP/Modules/IfsSync/FormIfsMapCenter.cs` |
| `FormIfsSync` | sync status surface | WARN | `PCTP/Modules/IfsSync/FormIfsSync.cs` |
| `FormLineCodeCrossRef` | line mapping grid | WARN | `PCTP/Modules/IfsSync/FormLineCodeCrossRef.cs` |
| `FormLotCodeRuleAdmin` | LOT rule editor | WARN | `PCTP/Modules/IfsSync/FormLotCodeRuleAdmin.cs` |
| `FormWarehouseCreate` | warehouse/site form | WARN | `PCTP/Modules/IfsSync/FormWarehouseCreate.cs` |
| `FormWarehouseIfsMap` | IFS location map | WARN | `PCTP/Modules/IfsSync/FormWarehouseIfsMap.cs` |
| `FormHangChoGiao` | delivery queue | WARN | `PCTP/Modules/KhoVatLy/FormHangChoGiao.cs` |
| `FormManualBomManagement` | BOM/revision grids | WARN | `PCTP/Modules/MesBom/FormManualBomManagement.cs` |
| `FormChuyenHangNoiBo` | internal transfer lookup | WARN | `PCTP/Modules/XuatKho/FormChuyenHangNoiBo.cs` |
| `FormDoiChieuPhieuGiao` | delivery reconciliation grid | WARN | `PCTP/Modules/XuLyHangLoi/FormDoiChieuPhieuGiao.cs` |
| `FormReworkProcess` | rework status/history | WARN | `PCTP/Modules/XuLyHangLoi/FormReworkProcess.cs` |
| `FormComponentRequestBoard` | request/status board | WARN | `PCTP/Modules/MesPlanning/UI/FormComponentRequestBoard.cs` |
| `FormComponentSupplierReplacement` | supplier replacement form | WARN | `PCTP/Modules/MesPlanning/UI/FormComponentSupplierReplacement.cs` |
| `FormHandlingUnitPacking` | HU packing grid | WARN | `PCTP/Modules/MesPlanning/UI/FormHandlingUnitPacking.cs` |
| `FormLotPlanPicking` | LOT picking grid | WARN | `PCTP/Modules/MesPlanning/UI/FormLotPlanPicking.cs` |
| `FormMesComponentControlTower` | component tower | WARN | `PCTP/Modules/MesPlanning/UI/FormMesComponentControlTower.cs` |
| `FormMesFgControlTower` | FG tower | WARN | `PCTP/Modules/MesPlanning/UI/FormMesFgControlTower.cs` |
| `FormMesProductionControlTower` | production demand grids | WARN | `PCTP/Modules/MesPlanning/UI/FormMesProductionControlTower.cs` |
| `FormProductionOutputDistribution` | output distribution | WARN | `PCTP/Modules/MesPlanning/UI/FormProductionOutputDistribution.cs` |
| `FormProductionOutputWarehouseReceiving` | FG receipt tabs | WARN | `PCTP/Modules/MesPlanning/UI/FormProductionOutputWarehouseReceiving.cs` |
| `FormProductionPartTrackingPolicy` | tracking policy grid | WARN | `PCTP/Modules/MesPlanning/UI/FormProductionPartTrackingPolicy.cs` |
| `ProductionPlanTargetPanel` | upload/target controls | WARN | `PCTP/Modules/MesPlanning/UI/ProductionPlanTargetPanel.cs` |
| `FormKhoLinhKien` | PO/HU tabs | WARN | `PCTP/Modules/KhoLinhKien/UI/FormKhoLinhKien.cs` |
| `FormDieuChinhTonKhoLot` | stock adjustment screen | WARN | `PCTP/Modules/KhoCore/UI/FormDieuChinhTonKhoLot.cs` |
| `FormDeliveryCustomerPicker` | customer picker | WARN | `PCTP/Modules/GiaoHangKhach/HVN/FormDeliveryCustomerPicker.cs` |
| `FormHuLifecycle` | HU/event grids | WARN | `PCTP/Modules/GiaoHangKhach/SubForm/FormHuLifecycle.cs` |
| `FormItemFifoConfig` | FIFO configuration grids | WARN | `PCTP/Modules/GiaoHangKhach/SubForm/FormItemFifoConfig.cs` |
| `DeliverySessionExecutionForm` | delivery session grid/actions | WARN | `PCTP/Modules/GiaoHangKhach/HVN/Controls/DeliverySessionExecutionForm.cs` |
| `DocumentDesignerForm` | document designer/detail tab | WARN | `PCTP/Framework/Documents/UI/DocumentDesignerForm.cs` |

The WARN row for `FormDieuChinhTonKhoLot` is informational only: `KhoCore` is hands-off and was not edited. The list should be confirmed in a Vietnamese UI runtime review before translating ambiguous technical tokens.

## Validation

Run the isolated Release build, `git diff --check`, and `git status --short` from the repository root. The UI audit does not include database or business-flow validation.
