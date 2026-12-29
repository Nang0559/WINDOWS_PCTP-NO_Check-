# Phân lô audit Tem + Tồn kho
> **Nguồn chuẩn:** đây là mục lục audit hiện hành. `docs/audit_lots.md.bak` chỉ là bản chụp lưu trữ cũ để đối chiếu, không dùng làm nguồn quyết định triển khai hoặc danh sách file hiện tại.


## Lô 1 - Hậu-380, LockTemNo/NextTemNo

SQL:
- SQL/FVN_PCTP/05_MES/Migrations/234_MES_ComponentTemNumberingAndTemStatus.sql
- SQL/FVN_PCTP/05_MES/Migrations/349_MES_UnifiedTemIdentity.sql
- SQL/FVN_PCTP/05_MES/Migrations/354A_MES_TemNextNoSargable.sql
- SQL/FVN_PCTP/05_MES/Migrations/369_MES_SplitHuQrAllocator.sql
- SQL/FVN_PCTP/05_MES/Migrations/370_MES_HandlingUnitCreateSharedQrAllocator.sql
- SQL/FVN_PCTP/05_MES/Migrations/371_MES_ComponentHuAndLotQrAllocator.sql
- SQL/FVN_PCTP/05_MES/Migrations/380_MES_FvnPurgeLegacyLabelArchitecture.sql
- SQL/FVN_PCTP/05_MES/Migrations/381_MES_FvnComponentPoLabelsAsHandlingUnits.sql
- SQL/FVN_PCTP/05_MES/Migrations/382_MES_FvnStandardAlignmentLotPlanAndMultiLot.sql
- SQL/FVN_PCTP/05_MES/Migrations/383_MES_FvnUnblockPurgeAndReceiptByHandlingUnit.sql
- SQL/FVN_PCTP/05_MES/Migrations/384_MES_FvnLabelConfigAlignmentAndFixes.sql
- SQL/FVN_PCTP/05_MES/Migrations/Diagnostics/354_NEXTTEMNO_PARITY_READONLY.sql
- SQL/FVN_PCTP/05_MES/Diagnostics/337A_354A_SKIPPED_CHECK_READONLY.sql
- SQL/FVN_PCTP/05_MES/Migrations/Rollback/380_ROLLBACK.sql
- SQL/FVN_PCTP/05_MES/Migrations/414_MES_ReceiptAllocationKeepTemNo.sql
- SQL/FVN_PCTP/05_MES/Migrations/417_MES_ComponentLotUniqueTemNo.sql
- SQL/FVN_PCTP/05_MES/Migrations/418_MES_DropBrokenLegacyTemProcs.sql

App:
- PCTP/Modules/MesPlanning/ComponentDemandRepository.cs
- PCTP/Modules/MesPlanning/ComponentDemandService.cs
- PCTP/Modules/MesPlanning/UI/ComponentTemLabelPrinter.cs
- PCTP/Shared/Labels/HandlingUnitLabelService.cs
- PCTP/Shared/Labels/MergedTemLabel.cs
- PCTP/Shared/QrKindRegistry.cs
- PCTP/Modules/GiaoHangKhach/Services/FgDeliveryHuMergeService.cs
- PCTP/Modules/GiaoHangKhach/Services/FgManualCombineService.cs
- PCTP/Modules/GiaoHangKhach/Services/FgCartonService.cs
- PCTP/Modules/GiaoHangKhach/SubForm/FormGhepLotThuCong.cs

Test:
- PCTP.QC.Tests/ComponentTemNumberingContractTests.cs
- PCTP.QC.Tests/FvnV3WritersAndPurgeMigration378379Tests.cs
- PCTP.QC.Tests/FvnStandardAlignment382Tests.cs

## Lô 2 - Gộp/tách HU

SQL:
- SQL/FVN_PCTP/05_MES/Migrations/235_MES_ComponentCombineHoldGuard.sql
- SQL/FVN_PCTP/05_MES/Migrations/299_MES_HandlingUnitPhysicalStatusAndOperationPosting.sql
- SQL/FVN_PCTP/05_MES/Migrations/308_MES_HandlingUnitMultiLotCore.sql
- SQL/FVN_PCTP/05_MES/Migrations/309_MES_HandlingUnitMultiLotPostingFoundation.sql
- SQL/FVN_PCTP/05_MES/Migrations/315_MES_HandlingUnitMergeSourceLotGuard.sql
- SQL/FVN_PCTP/05_MES/Migrations/361_MES_HandlingUnitMergeTopUpRemainder.sql
- SQL/FVN_PCTP/05_MES/Migrations/362_MES_TemSplitSharedQrAndMergeGuard.sql
- SQL/FVN_PCTP/05_MES/Migrations/363_MES_MergeGuardFixAndStopFvng.sql
- SQL/FVN_PCTP/05_MES/Migrations/366_MES_UnifiedCartonLifecycleRules.sql
- SQL/FVN_PCTP/05_MES/Migrations/367_MES_NoWholeCartonTopUpGuard.sql
- SQL/FVN_PCTP/05_MES/Migrations/372_MES_HandlingUnitSameLotPartialMerge.sql
- SQL/FVN_PCTP/05_MES/Migrations/378_MES_FvnV3HandlingUnitWriters.sql
- SQL/FVN_PCTP/05_MES/Migrations/389_MES_MultiLotHuReaderFixes.sql
- SQL/FVN_PCTP/05_MES/Migrations/390_MES_MultiLotHuPostCoverageAndRegistry.sql
- SQL/FVN_PCTP/05_MES/Migrations/411_MES_CorqIssuedHuSplitMergeGuard.sql

App:
- PCTP/Modules/MesPlanning/HandlingUnitOperationService.cs
- PCTP/Modules/MesPlanning/HuLifecycleService.cs
- PCTP/Shared/HuDomain.cs
- PCTP/Modules/MesPlanning/ComponentTemSplitCombineRules.cs
- PCTP/Modules/MesPlanning/UI/FormHandlingUnitPacking.cs
- PCTP/Modules/MesPlanning/UI/FormTachTemLinhKien.cs
- PCTP/Modules/KhoLinhKien/UI/FormGhepHaiLotHu.cs
- PCTP/Modules/GiaoHangKhach/SubForm/FormHuLifecycle.cs
- PCTP/Modules/GiaoHangKhach/SubForm/FormTachLotGiaoHang.cs
- PCTP/Modules/GiaoHangKhach/Services/HuOperationPrintFlow.cs
- PCTP/Modules/KhoLinhKien/ComponentPackSplit.cs

Test:
- PCTP.QC.Tests/HandlingUnitMergeSourceLotGuardTests.cs
- PCTP.QC.Tests/FgMergeThroughHuOperationContractTests.cs
- PCTP.QC.Tests/FgSplitThroughHuOperationContractTests.cs

## Lô 3 - SlotLot/Balance/Confirm giao hàng

SQL:
- SQL/FVN_PCTP/05_MES/Migrations/019_PCTP_SlotLotProjectionContract.sql
- SQL/FVN_PCTP/05_MES/Migrations/135_MES_CanonicalInventoryBalanceViews.sql
- SQL/FVN_PCTP/05_MES/Migrations/136_MES_CanonicalFifoLocationAllocation.sql
- SQL/FVN_PCTP/05_MES/Migrations/140_MES_DeliveryPreflightAndLocationPostingAdapter.sql
- SQL/FVN_PCTP/05_MES/Migrations/141_MES_DeliveryConfirmSessionIssue.sql
- SQL/FVN_PCTP/05_MES/Migrations/147_MES_DeliveryLegacyWriteFence.sql
- SQL/FVN_PCTP/05_MES/Migrations/202_MES_DeliveryStockProcedureFromLedger.sql
- SQL/FVN_PCTP/05_MES/Migrations/270_MES_CustomerOrderPartSlotProjectionAndFgDeliveryScope.sql
- SQL/FVN_PCTP/05_MES/Migrations/317_MES_DeliveryMultiLotFifoGate.sql
- SQL/FVN_PCTP/05_MES/Migrations/334_MES_SlotLevelInventoryLedgerAndFgReceiving.sql
- SQL/FVN_PCTP/05_MES/Migrations/412_MES_CorqIssuedHuDeliveryClaimGuard.sql
- SQL/FVN_PCTP/05_MES/Migrations/413_MES_DeliveryLegacySessionGapGuard.sql
- SQL/FVN_PCTP/05_MES/Migrations/415_MES_SlotLotAfterSessionConfirm.sql
- SQL/FVN_PCTP/03_Warehouse/Diagnostics/A0_SlotLot_Diagnose_Repair.sql
- SQL/FVN_PCTP/05_MES/Migrations/Rollback/415_ROLLBACK.sql
- SQL/FVN_PCTP/05_MES/Migrations/416_MES_DeliveryIssueBySlot.sql
- SQL/FVN_PCTP/05_MES/Migrations/419_MES_FixStock2405LotFilter.sql
- SQL/FVN_PCTP/05_MES/Migrations/420_MES_DeliveryGapGuardFailClosed.sql
- SQL/FVN_PCTP/05_MES/Migrations/421_MES_DeliveryFenceFailClosed.sql
- SQL/FVN_PCTP/05_MES/Migrations/422_MES_CorqGuardAllActiveClaims.sql

App:
- PCTP/Modules/GiaoHangKhach/Repositories/DeliverySessionReadModelRepository.cs
- PCTP/Modules/GiaoHangKhach/HVN/Controls/DeliverySessionExecutionForm.cs
- PCTP/Modules/GiaoHangKhach/Services/LegacyDeliverySessionWriteGuard.cs
- PCTP/Modules/GiaoHangKhach/Services/DeliveryStockCommandHandler.cs
- PCTP/Modules/GiaoHangKhach/Repositories/FvnDeliveryPendingGate.cs
- PCTP/Modules/GiaoHangKhach/Repositories/DeliveryHangChoGiaoPostStep.cs
- PCTP/Modules/GiaoHangKhach/Services/DocQRService.cs
- PCTP/Modules/GiaoHangKhach/Services/DocQRScanEngine.cs
- PCTP/Modules/GiaoHangKhach/Services/FgDeliveryHuPlan.cs
- PCTP/Infrastructure/Stock/MesStockBalanceRepository.cs
- PCTP/Infrastructure/Stock/LegacyStockSlotRepositoryAdapter.cs
- PCTP/Modules/KhoCore/Repositories/BulkStockSlotRepository.cs
- PCTP/Modules/KhoCore/Repositories/SlotRepository.cs
- PCTP/Modules/KhoCore/Application/Services/StockMovementService.cs

Test:
- PCTP.QC.Tests/StockLedgerSingleWriterGuardTests.cs
- PCTP.QC.Tests/DeliverySessionLegacyWriteGuardTests.cs
- PCTP.QC.Tests/DeliveryConfirmStockWiringContractTests.cs

## Lô 4 - Nhập kho, xuất linh kiện/WIP, kiểm kê

SQL:
- SQL/FVN_PCTP/05_MES/Migrations/186_MES_ComponentHandlingUnitIssueAndConsumption.sql
- SQL/FVN_PCTP/05_MES/Migrations/204_MES_StocktakePartWipFg.sql
- SQL/FVN_PCTP/05_MES/Migrations/205_MES_StocktakeHardening.sql
- SQL/FVN_PCTP/05_MES/Migrations/206_MES_StocktakeControls.sql
- SQL/FVN_PCTP/05_MES/Migrations/248_MES_FgReceiptMoveFromWip.sql
- SQL/FVN_PCTP/05_MES/Migrations/252_MES_ProductionOutputPartialWarehouseReceiving.sql
- SQL/FVN_PCTP/05_MES/Migrations/271_MES_ComponentIssueTemMaterialLotCarryoverFix.sql
- SQL/FVN_PCTP/05_MES/Migrations/321_MES_ComponentReceiptOriginalLabelAfterReceipt.sql
- SQL/FVN_PCTP/05_MES/Migrations/333_MES_ProductionOutputPalletAtomicReceiving.sql
- SQL/FVN_PCTP/05_MES/Migrations/358_MES_LotPlanHoldAndLotReconciliation.sql
- SQL/FVN_PCTP/05_MES/Migrations/359_MES_LotPlanHeldHuGuard.sql
- SQL/FVN_PCTP/05_MES/Migrations/360_MES_ComponentReceiptPostScheduledNoInsertExec.sql
- SQL/FVN_PCTP/05_MES/Migrations/397_MES_ComponentPoIssueAdoptsPreIssueHu.sql
- SQL/FVN_PCTP/05_MES/Migrations/410_MES_CorqIssueBatchHandlingUnit.sql

App:
- PCTP/Modules/NhapKho/ComponentReceiving/ComponentReceivingService.cs
- PCTP/Modules/NhapKho/ComponentReceiving/ComponentReceivingRepository.cs
- PCTP/Modules/MesPlanning/ProductionOutputReceivingService.cs
- PCTP/Modules/MesPlanning/ProductionOutputRepository.cs
- PCTP/Modules/NhapKho/Services/NhapTpReceivingService.cs
- PCTP/Modules/MesPlanning/UI/FormXuatLinhKienSanXuat.cs
- PCTP/Modules/MesPlanning/LotAllocationService.cs
- PCTP/Modules/MesPlanning/ComponentLotAllocationPlanner.cs
- PCTP/Modules/MesPlanning/WarehouseVoucherRepository.cs
- PCTP/Modules/MesPlanning/ComponentNgReturnService.cs
- PCTP/Modules/KhoCore/Repositories/MesStocktakeRepository.cs
- PCTP/Modules/KhoLinhKien/UI/FormKiemKeHangVeScan.cs

Test:
- PCTP.QC.Tests/HandlingUnitMultiLotComponentIssuePostingTests.cs
- PCTP.QC.Tests/ProductionOutputDistributionContractTests.cs
- PCTP.QC.Tests/StocktakeMigrationContractTests.cs
