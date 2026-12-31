/* 451 VERIFY - CHỈ ĐỌC. Chạy trong FVN_PCTP. Mặc định: ProductionPlanLineId 46, ComponentDemandId 77, Site VN2W. */
SET NOCOUNT ON;
DECLARE @Site nvarchar(30) = N'VN2W', @PlanLineId bigint = 46, @DemandId bigint = 77;

/* 1. Sổ migration */
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration
WHERE MigrationVersion IN ('194','195','196','198','318','323','449','450','451','452')
ORDER BY MigrationVersion;

/* 2. Dòng nhu cầu. Sau đồng bộ: 22110-K0R-V001-SEAL = MAKE / WIP / Net 0; linh kiện con = BUY / PART */
SELECT dl.ComponentDemandLineId, dl.ComponentPartNo, dl.SupplyMode, dl.SourceAreaCode,
       dl.RequiredQty, dl.NetRequiredQty, dl.IssuedQty, dl.UomCode, v.PolicyState, v.HasNoTrackLeaf
FROM MES.FVN_ComponentDemandLine dl
LEFT JOIN MES.vw_FVN_ComponentDemandLineTrackingPolicy v ON v.ComponentDemandLineId = dl.ComponentDemandLineId
WHERE dl.ComponentDemandId = @DemandId
ORDER BY dl.ComponentPartNo;

/* 3. Cây khai triển */
SELECT NodeNo, ParentNodeNo, BomLevel, ParentPartNo, ComponentPartNo, QtyPerParent, RequiredQty,
       TrackingMode, TrackingPolicyId, Disposition, PathText
FROM MES.FVN_ComponentDemandExpansion WHERE ComponentDemandId = @DemandId
ORDER BY PathText;

/* 4. Giao dịch đã phát sinh: tất cả = 0 thì Apply mới được phép đổi */
SELECT
 (SELECT COUNT(*) FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId = @DemandId AND IssuedQty > 0) AS LinesIssued,
 (SELECT COUNT(*) FROM MES.FVN_ComponentRequest WHERE ComponentDemandId = @DemandId AND Status <> 'CANCELLED') AS ActiveRequests,
 (SELECT COUNT(*) FROM MES.FVN_WhComponentVoucher WHERE ComponentDemandId = @DemandId) AS Vouchers,
 (SELECT COUNT(*) FROM MES.FVN_ProductionOrder WHERE ProductionPlanLineId = @PlanLineId) AS ProductionOrders;

/* 5. Phải RỖNG: linh kiện thuộc NO_TRACK nằm trong phiếu yêu cầu PART đang mở */
SELECT r.RequestNo, r.Status, v.ComponentPartNo, rl.RequestedQty, rl.IssuedQty
FROM MES.FVN_ComponentRequestLine rl
JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId = rl.ComponentRequestId AND r.Status IN ('REQUESTED','PARTIAL')
JOIN MES.vw_FVN_ComponentDemandLineTrackingPolicy v ON v.ComponentDemandLineId = rl.ComponentDemandLineId
WHERE v.SiteCode = @Site AND v.PolicyState = 'BLOCKS_REQUEST';

/* 6. Phải RỖNG: BTP đã bung nhưng còn bị tính phải cấp, hoặc không phải MAKE/WIP */
SELECT dl.ComponentDemandId, dl.ComponentPartNo, dl.SupplyMode, dl.SourceAreaCode, dl.NetRequiredQty, dl.IssuedQty
FROM MES.FVN_ComponentDemandLine dl
WHERE dl.SiteCode = @Site
  AND EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandExpansion x WHERE x.ComponentDemandId = dl.ComponentDemandId
              AND x.ComponentPartNo = dl.ComponentPartNo AND x.Disposition = 'NO_TRACK_EXPLODED')
  AND (dl.SupplyMode <> 'MAKE' OR dl.SourceAreaCode <> 'WIP' OR dl.NetRequiredQty <> 0);

/* 7. Số lượng dòng nhu cầu phải khớp tổng cây khai triển (xem các dòng lệch) */
SELECT dl.ComponentPartNo, dl.RequiredQty, x.ExpandedQty
FROM MES.FVN_ComponentDemandLine dl
CROSS APPLY (SELECT SUM(RequiredQty) AS ExpandedQty FROM MES.FVN_ComponentDemandExpansion e
             WHERE e.ComponentDemandId = dl.ComponentDemandId AND e.ComponentPartNo = dl.ComponentPartNo) x
WHERE dl.ComponentDemandId = @DemandId AND ISNULL(x.ExpandedQty, 0) <> dl.RequiredQty;

/* 8. Vì sao BTP con bung / dừng: Accounting Group, legacy policy, số phương án BOM */
SELECT e.ComponentPartNo, e.Disposition, ip.AccountingGroup, g.SupplyMode AS GroupSupplyMode,
       pp.OutputLotType AS LegacyPolicyOutput,
       (SELECT COUNT(*) FROM MES.fn_FVN_EffectiveBomAlternatives(@Site, e.ComponentPartNo, '2027-02-01')) AS BomAlternatives
FROM (SELECT DISTINCT ComponentPartNo, Disposition FROM MES.FVN_ComponentDemandExpansion WHERE ComponentDemandId = @DemandId) e
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = @Site AND ip.PartNo = e.ComponentPartNo
LEFT JOIN MES.FVN_ProductionAccountingGroupConfig g ON g.AccountingGroup = LTRIM(RTRIM(ip.AccountingGroup))
LEFT JOIN MES.FVN_ProductionPartPolicy pp ON pp.SiteCode = @Site AND pp.PartNo = e.ComponentPartNo AND pp.IsActive = 1
ORDER BY e.ComponentPartNo;

/* 9. CẢNH BÁO cấu hình (không tự sửa): NO_TRACK nhưng lý do ghi "theo dõi sản xuất" (không có chữ "chưa/không") */
SELECT TrackingPolicyId, PartNo, TrackingMode, Reason, EffectiveFrom, IsActive, UpdatedBy
FROM MES.FVN_ProductionPartTrackingPolicy
WHERE SiteCode = @Site AND IsActive = 1 AND TrackingMode = 'NO_TRACK'
  AND Reason LIKE N'%theo dõi sản xuất%' AND Reason NOT LIKE N'%chưa%' AND Reason NOT LIKE N'%không%';
