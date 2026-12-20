# Worklist C# còn lại sau migration 383 (commit b79661aa)

Sinh tự động bằng quét văn bản; số dòng tính theo commit b79661aa. Không build được C# trong môi trường này.


## 6.2-A Lớp còn gọi thủ tục/bảng/view sẽ bị 380 xóa

| Lớp | Tệp | Số dòng | Mẫu còn dùng (tối đa 6) |
|---|---|---|---|
| ComponentDemandRepository | Modules/MesPlanning/ComponentDemandRepository.cs | 12 | FVN_ComponentLotCombine, FVN_ComponentLotCombineLine, usp_FVN_ComponentHU_LabelData, usp_FVN_ComponentHU_Merge, usp_FVN_ComponentHU_Split, usp_FVN_ComponentHU_SplitMulti |
| FgCartonService | Modules/GiaoHangKhach/Services/FgCartonService.cs | 6 | FVN_FgLotCombine, usp_FVN_Delivery_FgCombinePlan, usp_FVN_Delivery_RecordFgLotCombine, usp_FVN_FgLotCombine_CartonQrs, usp_FVN_FgLotCombine_MarkPrinted, usp_FVN_FgLotCombine_SetPrintQr |
| FgManualCombineService | Modules/GiaoHangKhach/Services/FgManualCombineService.cs | 5 | usp_FVN_Delivery_StageGhepLotPrint, usp_FVN_FgLotCombine_Void, usp_FVN_FgManualCombine, usp_FVN_FgManualCombine_List, usp_FVN_Report_MergeLotLabel |
| TachLotPrintService | Modules/GiaoHangKhach/Services/TachLotPrintService.cs | 4 | usp_FVN_Report_MergeLotLabel, usp_FVN_Report_SplitLotLabel |
| SqlRepository | Infrastructure/Repositories/SqlRepository.cs | 3 | usp_FVN_Delivery_StageGhepLotPrint, usp_FVN_Report_MergeLotLabel |
| ISqlRepository | Domain/Interfaces/ISqlRepository.cs | 3 | FVN_DeliveryGhepLotPrintTmp, usp_FVN_Delivery_StageGhepLotPrint, usp_FVN_Report_MergeLotLabel |
| ComponentTemLabelPrinter | Modules/MesPlanning/UI/ComponentTemLabelPrinter.cs | 2 | usp_FVN_ComponentHU_LabelData |
| MergeLotChainRules | Modules/GiaoHangKhach/Services/MergeLotChainRules.cs | 2 | usp_FVN_Report_MergeLotLabel |
| HuLabelData | Modules/GiaoHangKhach/Services/HuLabelData.cs | 2 | usp_FVN_Delivery_StageGhepLotPrint, usp_FVN_Report_MergeLotLabel |
| FgDeliveryHuPlan | Modules/GiaoHangKhach/Services/FgDeliveryHuPlan.cs | 1 | usp_FVN_Delivery_FgCombinePicks |
| FgDeliveryHuMergeService | Modules/GiaoHangKhach/Services/FgDeliveryHuMergeService.cs | 2 | FVN_FgLotCombine, usp_FVN_Delivery_FgCombinePicks |
| FormTachLotGiaoHang | Modules/GiaoHangKhach/SubForm/FormTachLotGiaoHang.cs | 1 | usp_FVN_Report_SplitLotLabel |
| DeliverySessionReadModelRepository | Modules/GiaoHangKhach/Repositories/DeliverySessionReadModelRepository.cs | 2 | usp_FVN_Delivery_StageGhepLotPrint, usp_FVN_Report_MergeLotLabel |
| ComponentPackSplit | Modules/KhoLinhKien/ComponentPackSplit.cs | 1 | usp_FVN_ComponentHU_Split |

## 6.2-B Lớp còn đọc/ghi QR cũ (FVN1|, FVNFG|, FVN-HU:, FVN2|, FVNG|, GH-) hoặc QrKindRegistry

| Lớp | Tệp | Số dòng | Mẫu còn dùng (tối đa 6) |
|---|---|---|---|
| ComponentLabelQr | Modules/NhapKho/ComponentReceiving/ComponentLabelQr.cs | 11 | FVN2|, QrKindRegistry |
| ComponentPoLabelPrint | Modules/KhoLinhKien/ComponentPoLabelPrint.cs | 1 | QrKindRegistry |
| FormKiemKeHangVeScan | Modules/KhoLinhKien/UI/FormKiemKeHangVeScan.cs | 2 | FVN2|, QrKindRegistry |
| WarehouseVoucherRules | Modules/MesPlanning/WarehouseVoucherRules.cs | 6 | QrKindRegistry |
| ProductionExecutionService | Modules/MesPlanning/ProductionExecutionService.cs | 6 | QrKindRegistry |
| DeliveryScanRouter | Modules/GiaoHangKhach/Services/DeliveryScanRouter.cs | 4 | QrKindRegistry |
| PhieuService | Modules/GiaoHangKhach/Services/PhieuService.cs | 4 | QrKindRegistry |
| MergedTemLabel | Shared/Labels/MergedTemLabel.cs | 2 | QrKindRegistry |
| ComponentPalletLabel | Modules/KhoLinhKien/ComponentPalletLabel.cs | 3 | FVN2|, QrKindRegistry |
| ComponentTemSplitCombineRules | Modules/MesPlanning/ComponentTemSplitCombineRules.cs | 3 | FVNG|, QrKindRegistry |
| QrKindRegistry | Shared/QrKindRegistry.cs | 26 | FVN-HU:, FVN1|, FVN2|, FVNFG|, FVNG|, FVNWIP| |

## Nhóm bảng/thủ tục tem trước nhận hàng cũ (cản việc xóa)

| Tệp | Dòng | Đối tượng |
|---|---|---|
| Modules/KhoLinhKien/Reports/ComponentCartonLabelReport.cs | 7 | ComponentPO_LabelData |
| Modules/MesPlanning/ComponentFlowBadgeCounter.cs | 27, 76 | usp_FVN_ComponentFlow_Grid |
| Modules/MesPlanning/ComponentFlowService.cs | 44 | usp_FVN_ComponentFlow_Grid |
| Modules/KhoLinhKien/ComponentLabelCatalog.cs | 25 | ComponentPO_LabelData |
| Modules/KhoLinhKien/ComponentPalletLabel.cs | 92 | ComponentPO_PalletLabelLog |
| Modules/KhoLinhKien/ComponentPoLabelPrint.cs | 34, 49, 70, 115, 144 | ComponentLabel_Release, ComponentLabel_Reserve, ComponentPO_LabelData, ComponentPO_LabelLog |
| Modules/KhoLinhKien/ComponentPoShortfall.cs | 61 | FVN_ComponentLotLabelHistory |
| Modules/KhoLinhKien/ComponentPoStatus.cs | 295 | FVN_ComponentLotLabelHistory |
| Modules/NhapKho/ComponentReceiving/ComponentReceivingQuery.cs | 76 | FVN_ComponentLotLabelHistory |
| Modules/MesPlanning/UI/ComponentTemLabelPrinter.cs | 524 | ComponentPO_LabelData |
| Modules/MesPlanning/UI/FormMesComponentControlTower.cs | 23 | usp_FVN_ComponentFlow_Grid |
| Shared/Labels/HandlingUnitLabelService.cs | 93 | usp_FVN_LabelPrint_Request |
| Modules/MesPlanning/HandlingUnitOperationService.cs | 682 | usp_FVN_LabelPrint_Request |
| Modules/MesPlanning/ProductionLabels/ProductionLabelCatalog.cs | 77 | ProductionOrder_LabelData |
| Modules/MesPlanning/ProductionLabels/ProductionLabelData.cs | 9 | ProductionOrder_LabelData |
| Modules/MesPlanning/ProductionLabels/ProductionOrderLabelPrint.cs | 19, 22, 65, 92, 108, 128 | FVN_ProductionOrderLabel, ProductionOrder_LabelBuild, ProductionOrder_LabelContext, ProductionOrder_LabelData, ProductionOrder_LabelLog |
| Modules/MesPlanning/ProductionLabels/ProductionStatusCodes.cs | 124 | ProductionOrder_LabelBuild |
