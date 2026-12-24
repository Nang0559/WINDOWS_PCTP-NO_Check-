# Kiểm kê file tem QR/HU — hiện trạng để review

Ngày kiểm kê: 2026-12-24. Phạm vi: tem linh kiện, tem thành phẩm, tem tách/ghép và contract QR v3. Đây là inventory source trong repo, không phải xác nhận DB đã áp đủ migration. Không chạy SQL hay ghi DB khi lập file này.

## 1. Tóm tắt hiện trạng

| Lớp | Hiện trạng trong source | Đánh giá review |
|---|---|---|
| Contract QR / LabelId | `FvnLabelCodec`, `FvnLabelIssuer`, `FvnLabelPrintTable` là đường chung; QR tối đa 850, tem tham chiếu `FVN3R|`/`FVN3RF|` được resolve qua dữ liệu HU | Nền tảng chung đã có; rà caller cũ từng màn vẫn cần thiết |
| Phát hành tem linh kiện | PO phát hành/pre-issue tạo HU và LabelId; receipt và issue dùng HU identity chung | Luồng mới chính là FVN v3/HU |
| In tem linh kiện | PO/tem tách và một số thao tác component dùng FVN_CARTON; cần đối chiếu các service còn truy vấn view/proc cũ | Có cả đường chung và helper legacy; xem bảng C# bên dưới |
| Tem FG | Production output / HU packing dùng LabelId, HU và FVN_CARTON; dữ liệu FVN3R lấy snapshot nội dung HU | Contract QR v3 thống nhất; không đồng nghĩa mọi đường nhập FG/giao đã E2E |
| Tách/ghép | Tách/ghép HU mới có `HandlingUnitOperationService`; in từ HU qua `FvnLabelPrintTable`. Migration 380 đã purge nhiều object staging/report legacy | Một số UI/service legacy còn tồn tại. Ghép LOT ở delivery session bị BLOCKED do thiếu read model thay thế cho `LoadPicks` |
| DB triển khai | Các file 405–407 hỗ trợ reference QR/850/snapshot; DB test trước đó báo đã ghi 405–407 và không còn 4 object legacy nêu trong audit | Cần chạy verifier read-only trên đúng DB đích trước UAT; inventory Git không chứng minh schema runtime |

## 2. Contract và dịch vụ tem dùng chung (C#)

| File | Trách nhiệm | Trạng thái / lưu ý |
|---|---|---|
| `PCTP/Shared/Labels/FvnLabelCodec.cs` | Encode/decode, validate snapshot và reference QR; giới hạn 850 ký tự | Contract cốt lõi |
| `PCTP/Shared/Labels/FvnLabelIssuer.cs` | Phát hành LabelId và chọn QR compact/reference | Tem component compact dài quá ngưỡng nội bộ chuyển reference; không phải giới hạn SQL 120 |
| `PCTP/Shared/Labels/SqlLabelIdAllocator.cs` | Gọi allocator LabelId phía SQL | Caller chung |
| `PCTP/Shared/Labels/FvnLabelBatchValidator.cs` | Validate danh sách trước phát hành/in | Dùng khi lập batch |
| `PCTP/Shared/Labels/FvnLabelPrintModel.cs` | Tạo model tem, kiểm chữ in khớp payload | Guard trước render |
| `PCTP/Shared/Labels/FvnLabelPrintTable.cs` | Bảng dữ liệu in chuẩn duy nhất cho QR v3 | Không map bằng tên cột report legacy |
| `PCTP/Shared/Labels/HandlingUnitLabelData.cs` | Resolve QR FVN3R từ LabelId + snapshot nội dung HU | Đường dữ liệu cho QR reference |
| `PCTP/Shared/Labels/FvnLabelCatalog.cs` | Đăng ký FVN_CARTON / FVN_PALLET | Mẫu chung |
| `PCTP/Shared/Labels/FvnLabelReport.cs` | Render dữ liệu FVN chuẩn | Không tự ghép LOT/qty ngoài snapshot |
| `PCTP/Shared/Labels/LabelCatalog.cs` | Registry mẫu tem | Có thể còn registry legacy cùng tồn tại |
| `PCTP/Shared/Labels/LabelReportService.cs` | Factory/report pipeline | Điểm gọi in chung |
| `PCTP/Shared/Labels/LabelLayoutStore.cs` | Version mẫu tem | Được dùng trong request/print audit |
| `PCTP/Shared/Labels/LabelLayoutGuard.cs` | Validate cấu hình layout | Guard cấu hình |
| `PCTP/Shared/Labels/FormFvnLabelInspector.cs` | UI tra cứu/resolve tem | Hữu ích cho chẩn đoán reference QR |
| `PCTP/Shared/Labels/FormFvnHuTemplateCatalog.cs` | UI cấu hình catalog HU | Kiểm tra version/template |
| `PCTP/Shared/Labels/FormHandlingUnitLabelHistory.cs` | Lịch sử request/print HU | Audit in lại |
| `PCTP/Shared/Labels/LegacySqlHuQrParameterGuard.cs` | Chặn caller SQL tham số QR hẹp | Compatibility guard; không phải contract phát hành |
| `PCTP/Shared/QrKindRegistry.cs` | Phân loại QR FVN v3 và loại QR cũ | Scan dispatch |
| `PCTP/Shared/HuDomain.cs` | Kiểu miền HU | Dùng chung cho thao tác HU |

## 3. Tem linh kiện — C#

| File | Vai trò trong luồng | Trạng thái / lưu ý |
|---|---|---|
| `PCTP/Modules/KhoLinhKien/ComponentLabelCatalog.cs` | Catalog tem linh kiện | Catalog component; đối chiếu với `FvnLabelCatalog.CartonCode` |
| `PCTP/Modules/KhoLinhKien/ComponentPoLabelData.cs` | Dữ liệu label PO | Tầng dữ liệu PO |
| `PCTP/Modules/KhoLinhKien/ComponentPoLabelIssuePlan.cs` | Lập kế hoạch cấp tem theo dòng PO | Phát hành/pre-issue |
| `PCTP/Modules/KhoLinhKien/ComponentPoLabelIssueService.cs` | Service cấp tem PO | Gọi HU/LabelId contract |
| `PCTP/Modules/KhoLinhKien/ComponentPoLabelPrint.cs` | In tem PO | Kiểm request/template/print result |
| `PCTP/Modules/KhoLinhKien/ComponentPoWorkflowActions.cs` | Nút/action PO và phát hành tem | Entry point workflow |
| `PCTP/Modules/KhoLinhKien/ComponentPoUploadAction.cs` | Import PO | Nguồn demand/tem theo PO |
| `PCTP/Modules/KhoLinhKien/ComponentPoTemRows.cs` | Model dòng tem PO | Mapping dữ liệu UI |
| `PCTP/Modules/KhoLinhKien/ComponentPoStatus.cs` | Trạng thái PO | Guard điều kiện phát hành |
| `PCTP/Modules/KhoLinhKien/ComponentPoStatusCodes.cs` | Hằng trạng thái PO | Contract trạng thái |
| `PCTP/Modules/KhoLinhKien/ComponentPoShortfall.cs` | Bù thiếu PO/tem | Nhánh sinh bổ sung |
| `PCTP/Modules/KhoLinhKien/ComponentPoShortfallRules.cs` | Guard bù thiếu | Chống cấp sai số lượng |
| `PCTP/Modules/KhoLinhKien/UI/FormComponentPurchaseOrderDetail.cs` | UI PO, tem và danh sách tem | Entry point operator |
| `PCTP/Modules/KhoLinhKien/UI/FormComponentHuLabelReprint.cs` | In lại tem HU linh kiện | Dùng history/print request |
| `PCTP/Modules/KhoLinhKien/UI/FormKiemKeHangVeScan.cs` | Scan hàng về | Nhận diện QR hàng/tem |
| `PCTP/Modules/KhoLinhKien/ComponentStockFilter.cs` | Lưới tồn/tem linh kiện và fallback đọc | Có đường đọc cũ/fallback; đối chiếu runtime view |
| `PCTP/Modules/NhapKho/ComponentReceiving/ComponentLabelQr.cs` | Legacy component QR parser | Used only where a caller explicitly retains the legacy LOT|STT format; this was not the root CORQ FVN v3 issue. |
| `PCTP/Modules/NhapKho/ComponentReceiving/ComponentReceivingQuery.cs` | Query nhận hàng | Read model receipt |
| `PCTP/Modules/NhapKho/ComponentReceiving/ComponentReceivingRepository.cs` | Repository receipt | Gắn receipt line với HU/LabelPrint |
| `PCTP/Modules/NhapKho/ComponentReceiving/ComponentReceivingService.cs` | Nghiệp vụ nhận linh kiện | Transaction/guard receipt |
| `PCTP/Modules/MesPlanning/UI/ComponentTemLabelPrinter.cs` | In HU component, tem sau tách; lifecycle print | FVN_CARTON chính; hàm legacy FVNG còn bị chặn rõ |
| `PCTP/Modules/MesPlanning/UI/FormTachTemLinhKien.cs` | UI tách tem linh kiện | Thao tác HU, in tem con |
| `PCTP/Modules/MesPlanning/UI/FormGhepLotLinhKien.cs` | UI ghép LOT linh kiện | Kiểm tra đường HU v3; legacy merge label không còn là contract |
| `PCTP/Modules/MesPlanning/UI/FormXuatLinhKienSanXuat.cs` | Xuất PART -> WIP và in nhóm tem | Đã chuyển action in LOT chain sang QR HU có trong hàng chờ; không staging qua proc ghép cũ |
| `PCTP/Modules/MesPlanning/ComponentDemandService.cs` | Component demand và issue workflow | Demand/scan gắn HU |
| `PCTP/Modules/MesPlanning/ComponentDemandRepository.cs` | SQL access cho demand | Truy vết tham số/guard Site, DemandLineId, HU |
| `PCTP/Modules/CustomerOrderPart/CustomerOrderPartIssueScanValidator.cs` | CORQ issue scan validation | Resolves FVN v3 HU/LabelId, validates content LOTs and prepares one allocation per LOT. |
| `PCTP/Modules/CustomerOrderPart/CustomerOrderPartRepository.cs` | CORQ SQL read/write | Reads HU content by QR or reference LabelId, then balances by Site/LOT. |
| `PCTP/Modules/CustomerOrderPart/CustomerOrderPartService.cs` | CORQ service/RBAC | Exposes Site-scoped HU resolver for issue and receive screens. |
| `PCTP/Modules/CustomerOrderPart/FormCustomerOrderPartIssue.cs` | CORQ PART -> FG issue UI | Routes FVN QR through HU resolver; queues every LOT allocation. |
| `PCTP/Modules/CustomerOrderPart/FormCustomerOrderPartReceive.cs` | CORQ FG receive UI | Resolves scanned HU to all LOTs and selects the matching pending receipt row.
| `PCTP/Modules/MesPlanning/HandlingUnitOperationService.cs` | Draft/Post/Cancel split/merge HU | Shared HU transformation service |
| `PCTP/Modules/MesPlanning/ComponentTemSplitCombineRules.cs` | Guard split/merge tem component | Rule trước ghi nhận |
| `PCTP/Modules/MesPlanning/ComponentLotAllocationPlanner.cs` | Chọn LOT/qty khi xử lý component | Allocation/lineage |
| `PCTP/Modules/MesPlanning/LotAllocationService.cs` | LotPlan chung | Phải đối chiếu khi review ghép/tách mới |
| `PCTP/Modules/MesPlanning/LotPlanRules.cs` | Guard LotPlan | Guard Qty/LOT/operation |

## 4. Tem thành phẩm và giao hàng — C#

| File | Vai trò | Trạng thái / lưu ý |
|---|---|---|
| `PCTP/Modules/MesPlanning/ProductionLabels/ProductionLabelCatalog.cs` | Catalog tem lệnh sản xuất cũ/chuyên biệt | Kiểm tra nhánh nào còn phát hành, tránh nhầm với FVN_CARTON |
| `PCTP/Modules/MesPlanning/ProductionLabels/ProductionOrderLabelPrint.cs` | In tem theo lệnh | Caller riêng, cần rà mapping template/QR |
| `PCTP/Modules/MesPlanning/ProductionLabels/ProductionOutputLabelReports.cs` | Report tem output | Đối chiếu với unified report |
| `PCTP/Modules/MesPlanning/ProductionLabels/ProductionLabelData.cs` | Data tem sản xuất | Nguồn data |
| `PCTP/Modules/MesPlanning/ProductionOutputRepository.cs` | SQL output/FG | Output, carton/pallet, receipt |
| `PCTP/Modules/MesPlanning/ProductionOutputReceivingService.cs` | Nhập FG | Guard cộng tồn/receipt/idempotency |
| `PCTP/Modules/MesPlanning/UI/FormProductionOutputDistribution.cs` | Chia output/package | UI distribution |
| `PCTP/Modules/MesPlanning/UI/FormProductionOutputWarehouseReceiving.cs` | Nhập kho FG | Entry point nhận kho |
| `PCTP/Modules/MesPlanning/UI/FormProductionOutputSupplement.cs` | Bổ sung output | Nhánh LOT/label bổ sung |
| `PCTP/Modules/MesPlanning/UI/FormProductionOutputExecutionPicker.cs` | Chọn thực thi/lệnh | Liên kết sản lượng-output |
| `PCTP/Modules/MesPlanning/UI/FormHandlingUnitPacking.cs` | Tạo/in HU và tra label | Đang đọc QR theo Site rồi resolve bằng `HuLabelData.ForCartons`; không còn gọi `ufn_FVN_HandlingUnitLabelMerge` |
| `PCTP/Modules/MesPlanning/UI/FormMesFgFlowConsole.cs` | Console theo dõi luồng FG | UI theo dõi, không thay transaction service |
| `PCTP/Modules/GiaoHangKhach/Services/HuLabelData.cs` | Load QR/snapshot nội dung HU cho in | FVN3R resolver |
| `PCTP/Modules/GiaoHangKhach/Services/HuOperationPrintFlow.cs` | In tem output HU trước Post | Yêu cầu FVN_CARTON, kiểm QR khớp HU output |
| `PCTP/Modules/GiaoHangKhach/Services/FgCartonService.cs` | Đọc/in dữ liệu thùng FG | LabelData đã delegate sang HU v3; `GetCombinePlan` legacy bị chặn |
| `PCTP/Modules/GiaoHangKhach/Services/FgDeliveryHuMergeService.cs` | Ghép HU giao hàng | LoadPicks legacy bị migration 380 loại bỏ; phần lập candidate HU thay thế chưa hoàn chỉnh |
| `PCTP/Modules/GiaoHangKhach/Services/FgDeliveryHuPlan.cs` | DTO kế hoạch ghép delivery | Còn theo schema/proc lịch sử; review mapping trước dùng |
| `PCTP/Modules/GiaoHangKhach/Services/PhieuService.cs` | Phiếu giao và session read model | Không còn gọi `GetCombinePlan` khi nạp read model; không đồng nghĩa thao tác merge đã khả dụng |
| `PCTP/Modules/GiaoHangKhach/Repositories/DeliverySessionReadModelRepository.cs` | Query delivery session / LOT | Read model phiên; cần đối chiếu Site/line và HU availability |
| `PCTP/Presentation/Presenters/PhieuPresenter.cs` | UI action in ghép/tách trong phiếu | Hiện cảnh báo nếu LoadPicks chưa có replacement, dừng trước ghi kho |
| `PCTP/Modules/GiaoHangKhach/SubForm/FormTachLotGiaoHang.cs` | Tách HU trong delivery và in label | Dùng QR HU + FVN_CARTON; legacy staging/report đã bỏ khỏi flow in |
| `PCTP/Modules/GiaoHangKhach/SubForm/FormGhepLotThuCong.cs` | Màn ghép HU thủ công | In draft output qua FVN_CARTON; phần lập kế hoạch màn còn phụ thuộc service legacy và cần review riêng |
| `PCTP/Modules/GiaoHangKhach/Services/TachLotPrintService.cs` | Rule/helpers và legacy report helper | `StageAndLoad`/GHEPLOT legacy bị chặn; rà helper cũ trước khi xóa |
| `PCTP/Modules/GiaoHangKhach/Services/MergeLotChainRules.cs` | Parse chuỗi LOT legacy | Không dùng làm độ dài QR FVN v3 |

## 5. SQL migrations liên quan

Các file dưới đây là lịch sử triển khai/forward change trong Git. Không nên chạy lại migration lịch sử tùy tiện; xác minh `MES.FVN_SchemaMigration`, schema và chính sách deploy trước.

### 5.1. Nền tảng PO/linh kiện, receipt và HU

- `SQL/FVN_PCTP/05_MES/Migrations/031_MES_ComponentPurchaseOrderReleaseAndLabels.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/032_MES_ComponentLotCanonicalReceiptPosting.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/061_MES_ComponentPackSpecAndQrLabels.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/062_MES_ComponentReceiptIdempotencyAndLabelLog.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/063_MES_ComponentPalletLabels.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/186_MES_ComponentHandlingUnitIssueAndConsumption.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/192_MES_ComponentNgReturnAndReplacement.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/214_MES_ComponentLabelIntegrity.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/215_MES_ComponentLabelPrintClaim.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/220_MES_ComponentPoShortfall.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/221_MES_ComponentAggregatedLotNo.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/222_MES_ComponentLabelTemNo.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/224_MES_ComponentTemHandlingUnit.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/226_MES_ComponentLineageViewsAndTemSplitMerge.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/232_MES_ComponentLotCombineFifo.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/233_MES_ComponentTemManualCombineAndSplit.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/234_MES_ComponentTemNumberingAndTemStatus.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/271_MES_ComponentIssueTemMaterialLotCarryoverFix.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/320_MES_ComponentLabelsOnlyAfterReceipt.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/321_MES_ComponentReceiptOriginalLabelAfterReceipt.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/324_MES_ComponentPoTemListShowsHuQr.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/325_MES_ComponentHU_PreIssueAtPoRelease.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/327_MES_ComponentPoHuLifecycleAndReleaseTrigger.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/328_MES_HuLabelLegacyDisposition.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/329_MES_ComponentPoTerminalHuLifecycle.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/330_MES_HuTerminalLabelPrintGuard.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/331_MES_ComponentReceiptReuseSupplierHuPrint.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/337_MES_ComponentPoTemListShowsPreIssuedTag.sql` — hands-off history; không sửa tại inventory.
- `SQL/FVN_PCTP/05_MES/Migrations/338_MES_ComponentPartialReceiptNewTagsBothParts.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/381_MES_FvnComponentPoLabelsAsHandlingUnits.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/387_MES_ComponentPoLabelListV3.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/388_MES_ComponentPoLabelListMakerAndDate.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/392_MES_ComponentPoLabelsUseUnifiedPackagingSpec.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/395_MES_ComponentPoIssuePlanSnapshotColumns.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/396_MES_ComponentPoQrV3PreIssueWidth.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/397_MES_ComponentPoIssueAdoptsPreIssueHu.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/398_MES_FvnCompactComponentPoQr.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/399_MES_ComponentPoIssueLabelIdPairing.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/400_MES_FvnCompactQrValidatorRepair.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/401_MES_FvnHuLabelTemplateCatalog.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/402_MES_ManualDemandRequestIssueGuards.sql` — hands-off guard; review only.
- `SQL/FVN_PCTP/05_MES/Migrations/403_MES_RepairProductionPlanProductPartSourceDrift.sql` — allowed repair outside label scope; unchanged here.
- `SQL/FVN_PCTP/05_MES/Migrations/404_MES_ManualPlanSourceTransitionGuard.sql` — hands-off guard; review only.
- `SQL/FVN_PCTP/05_MES/Migrations/405_MES_FvnReferenceComponentQr.sql`

### 5.2. Thành phẩm, nhập FG, tách/ghép và giao hàng

- `SQL/FVN_PCTP/05_MES/Migrations/065_MES_ProductionOrderLabels.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/209B_MES_CanonicalFgLotRegister.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/250_MES_ProductionOutputDistributionFoundation.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/251_MES_ProductionOutputPalletVoucherAndCartonPackages.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/252_MES_ProductionOutputPartialWarehouseReceiving.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/253_MES_ProductionOutputIfsMoveOutbox.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/254_MES_ProductionOutputGapClosure.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/255_MES_ProductionOutputIfsSendDeferred.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/256_MES_ProductionOutputCustomerRoutingAndPrint.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/257_MES_ProductionOutputCancelAndLabelMode.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/258_MES_ProductionOutputAutoDestination.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/289_MES_DeliverySplitLotLabelPrint.sql` — legacy staging/report; source historical.
- `SQL/FVN_PCTP/05_MES/Migrations/290_MES_FgCartonSplitAndLotCombine.sql` — historical transform.
- `SQL/FVN_PCTP/05_MES/Migrations/291_MES_FgCombinePlanAndPartialPrint.sql` — historical combine plan.
- `SQL/FVN_PCTP/05_MES/Migrations/292_MES_DeliverySessionCancelReleasesFgCombine.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/293_MES_UnifiedHandlingUnitLifecycleAndLabelReprint.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/294_MES_HandlingUnitLabelPrintWorkflow.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/295_MES_ComponentLabelIdentityBeforePrint.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/296_MES_SharedLabelPrintIdentity.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/297_MES_HandlingUnitMultiLotAndLifecycleRules.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/298_MES_HandlingUnitLegacyClassificationAndTransformGuard.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/299_MES_HandlingUnitPhysicalStatusAndOperationPosting.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/300_MES_HandlingUnitPhase1OperationalClosure.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/301_MES_HandlingUnitPhase1ForwardRepair.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/302_MES_HandlingUnitCanonicalRepair.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/303_MES_HandlingUnitReceiptForwardRepair.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/304_MES_FgCombinePlanFromDemand.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/305_MES_FgManualCombine.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/308_MES_HandlingUnitMultiLotCore.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/309_MES_HandlingUnitMultiLotPostingFoundation.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/310_MES_HandlingUnitMultiLotComponentIssuePosting.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/311_MES_FgMultiLotCartonLookupAndLabel.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/312_MES_FgDeliveryHuMergePlan.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/313_MES_HandlingUnitMultiLotAllowFg.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/314_MES_DeliveryMultiLotFifoOrder.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/315_MES_HandlingUnitMergeSourceLotGuard.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/317_MES_DeliveryMultiLotFifoGate.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/332_MES_ProductionOutputWarehouseScope.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/333_MES_ProductionOutputPalletAtomicReceiving.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/334_MES_SlotLevelInventoryLedgerAndFgReceiving.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/335_MES_ProductionOutputLotSupplementAndContinuedNumbering.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/386_MES_ProductionOutputPackageV3AndLabelCleanup.sql` — hands-off history.
- `SQL/FVN_PCTP/05_MES/Migrations/391_MES_ProductionOutputOptionalPalletSpec.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/393_MES_ProductionOutputCartonOnlyWithoutPallet.sql` — hands-off history.
- `SQL/FVN_PCTP/05_MES/Migrations/394_MES_ProductionOutputCartonDirectLineSchemaRepair.sql` — hands-off history.

### 5.3. Unified QR v3, purge và chiều rộng

- `SQL/FVN_PCTP/05_MES/Migrations/349_MES_UnifiedTemIdentity.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/350_MES_HuQrAllocatorAndMergedLot.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/352_MES_QrReadersGuidFreeAndWriters.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/353_MES_ProductionCartonTemQr.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/355_MES_MergedTemLabelText.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/356_MES_ComponentLabelMergedText.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/357_MES_LotFirstAllocationAndTemLedger.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/358_MES_LotPlanHoldAndLotReconciliation.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/359_MES_LotPlanHeldHuGuard.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/360_MES_ComponentReceiptPostScheduledNoInsertExec.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/361_MES_HandlingUnitMergeTopUpRemainder.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/362_MES_TemSplitSharedQrAndMergeGuard.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/363_MES_MergeGuardFixAndStopFvng.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/365_MES_CartonLayoutByPack.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/368_MES_LegacyTransformModeLockedWhenPhase1Active.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/369_MES_SplitHuQrAllocator.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/370_MES_HandlingUnitCreateSharedQrAllocator.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/371_MES_ComponentHuAndLotQrAllocator.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/374_MES_FvnLabelIdentityAllocator.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/375_MES_FvnQrV3ColumnWidth.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/376_MES_FvnQrV3CutoverGate.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/377_MES_FvnQrV3ProcedureParamWidth.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/378_MES_FvnV3HandlingUnitWriters.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/379_MES_FvnRemoveProcessAndPalletLabelsFvn2.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/380_MES_FvnPurgeLegacyLabelArchitecture.sql` — DB objects legacy đã bị drop; các caller C# phải theo HU/FVN v3.
- `SQL/FVN_PCTP/05_MES/Migrations/382_MES_FvnStandardAlignmentLotPlanAndMultiLot.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/383_MES_FvnUnblockPurgeAndReceiptByHandlingUnit.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/384_MES_FvnLabelConfigAlignmentAndFixes.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/405_MES_FvnReferenceComponentQr.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/406_MES_FvnQr850RemainingAndHuUom.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/407_MES_FvnLabelPrintContentSnapshot.sql`

## 6. SQL diagnostics, tests và tài liệu để đánh giá

| File | Dùng để |
|---|---|
| `SQL/FVN_PCTP/05_MES/Diagnostics/VerifyComponentPoHuLifecycle.sql` | Kiểm PO/receipt/HU/print lifecycle |
| `SQL/FVN_PCTP/05_MES/Diagnostics/HandlingUnitContent_ReaderWriterInventory_READONLY.sql` | Inventory reader/writer nội dung HU |
| `SQL/FVN_PCTP/05_MES/Diagnostics/ComponentTemQrCollisionAndHuBalance.sql` | QR collision và số dư HU component |
| `SQL/FVN_PCTP/05_MES/Diagnostics/ComponentTemHandlingUnitBackfill.sql` | Backfill diagnostic; xem kỹ phạm vi trước khi chạy vì không phải verifier thuần đọc |
| `SQL/FVN_PCTP/05_MES/Diagnostics/ComponentHandlingUnitWipReconciliation.sql` | Đối chiếu component HU/WIP |
| `SQL/FVN_PCTP/05_MES/Diagnostics/HuFg14ItemReadiness_READONLY.sql` | Readiness HU/FG |
| `SQL/FVN_PCTP/05_MES/Diagnostics/OPS_PREFLIGHT_WIP_FG_READONLY.sql` | Preflight migration/object readiness |
| `SQL/FVN_PCTP/05_MES/Ops/OPS_AUDIT_QR_WIDTH_READONLY.sql` | Tìm cột/tham số SQL có width hẹp hơn QR 850 |
| `SQL/FVN_PCTP/05_MES/Ops/OPS_AUDIT_HU_QR_WRITERS.sql` | Inventory writer QR HU |
| `SQL/FVN_PCTP/05_MES/Migrations/Diagnostics/FG_Delivery_E2E_Contract_READONLY.sql` | Contract FG/giao hàng read-only |
| `SQL/FVN_PCTP/09_Tests/MES/05_MES_ComponentTemHandlingUnit_RollbackTest.sql` | Kiểm thử rollback HU tem linh kiện trên test DB |
| `SQL/FVN_PCTP/09_Tests/MES/03_MES_ComponentPoShortfall_RollbackTest.sql` | Kiểm thử bù thiếu PO trên test DB |
| `docs/architecture/UNIFIED_LABEL_STANDARD.md` | Contract kiến trúc tem chung |
| `docs/TEM_STANDARD.md` | Tóm tắt chuẩn tem |
| `docs/UNIFIED_LABEL_IMPLEMENTATION_CHECKLIST.md` | Checklist triển khai |
| `docs/LABEL_STANDARD_SQL_AUDIT.md` | Audit SQL theo chuẩn tem |
| `docs/LABEL_STANDARD_SQL_WORKLIST.md` | SQL worklist |
| `docs/LABEL_CUTOVER_WORKLIST.md` | Cutover checklist |
| `docs/COMPONENT_PO_HU_LIFECYCLE.md` | PO/tem/HU/receipt lifecycle |
| `docs/MES_PRODUCTION_OUTPUT_DISTRIBUTION_AND_FG_RECEIVING.md` | Output và nhập FG |
| `docs/FG_DELIVERY_E2E_AUDIT.md` | FG/giao hàng E2E audit |
| `docs/YMVN_GHEPLOT_PARITY.md` | Chênh lệch tem ghép YMVN/legacy |
| `docs/LEGACY_YMVN_GHEPLOT_GAP.md` | Gap legacy tem ghép |

## 7. Object SQL trọng tâm cần đối chiếu theo DB

Tên object dưới đây là nhóm cần inspect từ migration/runtime; object nào tồn tại phụ thuộc migration level thực tế:

- Identity/QR: `MES.FVN_LabelIdentity`, `MES.usp_FVN_Label_Allocate`, `MES.usp_FVN_HandlingUnit_AssignLabelId`, `MES.ufn_FVN_QrV3Json`, writers của `MES.FVN_HandlingUnit`.
- HU/print: `MES.FVN_HandlingUnit`, `MES.FVN_HandlingUnitContent`, `MES.FVN_HandlingUnitLabelPrint`, `MES.FVN_HandlingUnitLabelPrintContent`, `MES.vw_FVN_HandlingUnitLabel`, `MES.vw_FVN_HandlingUnitLabelContent`, print request/complete procedures và terminal guards.
- Component PO/receipt: `MES.FVN_ComponentLot`, PO label plan/issue procedures, component receipt procedures/guards, PO list views/triggers, liên kết `HandlingUnitId` + `LabelId`.
- FG: `MES.FVN_ProductionOutput*`, FG lot/package/slot/ledger tables, output distribution/receive/print procedures và trigger idempotency.
- Transform: `MES.FVN_HandlingUnitOperation*`, split/merge procedures, LotPlan procedures và guard/hold tables.
- Delivery: delivery session/line/HU plan objects và delivery commands. Các proc `usp_FVN_Delivery_FgCombinePlan`, `usp_FVN_Delivery_FgCombinePicks`, `dbo.usp_FVN_Delivery_StageGhepLotPrint`, `dbo.usp_FVN_Report_MergeLotLabel`, `dbo.usp_FVN_Report_SplitLotLabel`, `MES.ufn_FVN_HandlingUnitLabelMerge` thuộc đường legacy đã bị purge theo migration 380; không lấy chúng làm contract hiện hành.

## 8. Ranh giới inventory

- Bao gồm C# app và SQL workspace `SQL/FVN_PCTP/05_MES`; không kiểm chứng object tồn tại trên DB thật/test trong bước tạo tài liệu.
- Danh sách migrations phân biệt lịch sử và đường hiện hành; có file trong Git không có nghĩa được chạy lại.
- Không đưa generated report designer/resources vào danh sách chính vì chúng là layout artifact; nếu cần review bố cục tem riêng, xem `PCTP/Shared/Labels/FvnLabelReport.cs`, `PCTP/Modules/MesPlanning/Reports/HandlingUnitLabelReport.cs`, `PCTP/Modules/KhoLinhKien/Reports/ComponentCartonLabelReport.cs` và các `Reports/*GHEPLOT*` legacy.
- Review CORQ HU/LabelId resolution and multi-LOT allocation against the target DB schema; confirm request FIFO and quantities in the stored procedure before UAT.
