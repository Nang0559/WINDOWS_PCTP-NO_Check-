/*
 Migration 318: làm rõ lỗi "NO_TRACK part cannot be requested through production ComponentRequest".

 Lỗi gốc: migration 188 chặn (THROW 58820) mọi dòng yêu cầu linh kiện sản xuất có chính sách NO_TRACK hiệu lực HÔM NAY, thông báo tiếng Anh, không nói
 linh kiện nào và vì sao. Người vận hành không biết phải sửa chính sách hay đổi cách cấp. Migration 318 KHÔNG đổi quy tắc chặn:
  1. MES.vw_FVN_ComponentDemandLineTrackingPolicy: mỗi dòng nhu cầu cùng chế độ theo dõi hôm nay (điều mà trigger dùng) và theo NGÀY KẾ HOẠCH
     (điều mà phân loại nhu cầu 189/190/198 dùng), chính sách nào áp dụng (Id, phạm vi dây chuyền/công đoạn, hiệu lực, lý do, người khai báo), đã có dòng
     khai triển NO_TRACK_LEAF chưa, và PolicyState (BLOCKS_REQUEST / NO_TRACK_AT_PLAN_DATE_ONLY / NOT_NO_TRACK).
  2. MES.usp_FVN_ComponentDemand_ListNoTrack: liệt kê các dòng NO_TRACK theo phiếu rà soát, dòng kế hoạch, nhu cầu hoặc cả Site, kèm hướng dẫn tiếng Việt.
  3. MES.tr_FVN_ComponentRequestLine_BlockNoTrack: cùng điều kiện chặn và cùng mã lỗi 58820, nhưng thông báo tiếng Việt, nêu số lượng, mã và tên linh kiện
     (tối đa 6, còn lại ghi "và N linh kiện khác"), cách xử lý.
 Cần 188 (chính sách NO_TRACK) và 198 (áp chính sách lên nhu cầu đã sinh). THROW 63180-63189. SQL Server 2016 RTM, không CREATE OR ALTER.
 Chưa chạy trên SQL Server. Rollback: Rollback/318_ROLLBACK.sql (khôi phục trigger bản 188, bỏ view và thủ tục).
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 63180,N'Migration 318 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('188','198'))<>2 THROW 63181,N'Cần migration 188 và 198 trước 318.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='318') THROW 63182,N'Migration 318 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.fn_FVN_ProductionPartTrackingMode',N'IF') IS NULL OR OBJECT_ID(N'MES.FVN_ProductionPartTrackingPolicy',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentDemandExpansion',N'U') IS NULL OR OBJECT_ID(N'MES.tr_FVN_ComponentRequestLine_BlockNoTrack',N'TR') IS NULL
   OR COL_LENGTH(N'MES.FVN_ComponentDemandLine',N'SupplyMode') IS NULL OR COL_LENGTH(N'MES.FVN_ComponentDemandLine',N'SourceAreaCode') IS NULL
    THROW 63183,N'Thiếu đối tượng nền của 187/188/189/198; dừng trước khi thay đổi.',1;
GO

/* ---------- 1. View: chính sách theo từng dòng nhu cầu ---------- */
IF OBJECT_ID(N'MES.vw_FVN_ComponentDemandLineTrackingPolicy',N'V') IS NULL
    EXEC(N'CREATE VIEW MES.vw_FVN_ComponentDemandLineTrackingPolicy AS SELECT CONVERT(int,1) AS Placeholder;');
GO
ALTER VIEW MES.vw_FVN_ComponentDemandLineTrackingPolicy
AS
SELECT dl.SiteCode,dh.ComponentDemandId,dl.ComponentDemandLineId,dh.ProductionPlanLineId,
       pl.ProductionLineCode,dl.OperationNo,dl.ComponentPartNo,ip.Description AS ComponentDescription,dl.UomCode,
       dl.RequiredQty,dl.NetRequiredQty,dl.IssuedQty,dl.SupplyMode,dl.SourceAreaCode,
       CONVERT(date,ISNULL(pl.ProductionDate,pp.PlanDate)) AS PlanDate,
       CONVERT(date,SYSUTCDATETIME()) AS TodayUtc,
       now_.TrackingMode AS TrackingModeToday,now_.TrackingPolicyId AS TrackingPolicyIdToday,
       plan_.TrackingMode AS TrackingModeAtPlanDate,plan_.TrackingPolicyId AS TrackingPolicyIdAtPlanDate,
       pol.ProductionLineCode AS PolicyLineCode,pol.OperationNo AS PolicyOperationNo,pol.EffectiveFrom AS PolicyEffectiveFrom,
       pol.EffectiveTo AS PolicyEffectiveTo,pol.Reason AS PolicyReason,pol.CreatedBy AS PolicyCreatedBy,pol.CreatedAtUtc AS PolicyCreatedAtUtc,
       CONVERT(bit,CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandExpansion x
                                    WHERE x.ComponentDemandId=dl.ComponentDemandId AND x.ComponentPartNo=dl.ComponentPartNo
                                      AND x.Disposition='NO_TRACK_LEAF') THEN 1 ELSE 0 END) AS HasNoTrackLeaf,
       CASE WHEN now_.TrackingMode='NO_TRACK' THEN 'BLOCKS_REQUEST'
            WHEN plan_.TrackingMode='NO_TRACK' THEN 'NO_TRACK_AT_PLAN_DATE_ONLY'
            ELSE 'NOT_NO_TRACK' END AS PolicyState
FROM MES.FVN_ComponentDemandLine dl
JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=dl.ComponentDemandId
JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId=dh.ProductionPlanLineId
JOIN MES.FVN_ProductionPlan pp ON pp.ProductionPlanId=pl.ProductionPlanId
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=dl.SiteCode AND ip.PartNo=dl.ComponentPartNo
CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode(dl.SiteCode,pl.ProductionLineCode,dl.OperationNo,dl.ComponentPartNo,CONVERT(date,SYSUTCDATETIME())) now_
CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode(dl.SiteCode,pl.ProductionLineCode,dl.OperationNo,dl.ComponentPartNo,CONVERT(date,ISNULL(pl.ProductionDate,pp.PlanDate))) plan_
LEFT JOIN MES.FVN_ProductionPartTrackingPolicy pol ON pol.TrackingPolicyId=CASE WHEN now_.TrackingMode='NO_TRACK' THEN now_.TrackingPolicyId ELSE plan_.TrackingPolicyId END
WHERE dh.Status<>'CANCELLED';
GO

/* ---------- 2. Thủ tục liệt kê dòng NO_TRACK ---------- */
IF OBJECT_ID(N'MES.usp_FVN_ComponentDemand_ListNoTrack',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentDemand_ListNoTrack AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentDemand_ListNoTrack
    @SiteCode nvarchar(30),@ComponentDemandReviewId bigint=NULL,@ProductionPlanLineId bigint=NULL,@ComponentDemandId bigint=NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'') IS NULL THROW 63184,N'SiteCode là bắt buộc.',1;
    /* Không truyền bộ lọc nào = mọi nhu cầu chưa hủy của Site (có thể dài). */
    SELECT v.SiteCode,v.ComponentDemandId,v.ComponentDemandLineId,v.ProductionPlanLineId,v.ProductionLineCode,v.OperationNo,
           v.ComponentPartNo,v.ComponentDescription,v.UomCode,v.RequiredQty,v.NetRequiredQty,v.IssuedQty,v.SupplyMode,v.SourceAreaCode,
           rl.ComponentDemandReviewId,rl.ApprovedQty,
           v.PlanDate,v.TodayUtc,v.TrackingModeToday,v.TrackingModeAtPlanDate,v.PolicyState,v.HasNoTrackLeaf,
           COALESCE(v.TrackingPolicyIdToday,v.TrackingPolicyIdAtPlanDate) AS TrackingPolicyId,
           CASE WHEN v.PolicyLineCode IS NULL AND v.PolicyOperationNo IS NULL THEN N'Toàn Site'
                ELSE CONCAT(CASE WHEN v.PolicyLineCode IS NOT NULL THEN CONCAT(N'Dây chuyền ',v.PolicyLineCode) ELSE N'' END,
                            CASE WHEN v.PolicyLineCode IS NOT NULL AND v.PolicyOperationNo IS NOT NULL THEN N', ' ELSE N'' END,
                            CASE WHEN v.PolicyOperationNo IS NOT NULL THEN CONCAT(N'Công đoạn ',v.PolicyOperationNo) ELSE N'' END) END AS PolicyScope,
           v.PolicyEffectiveFrom,v.PolicyEffectiveTo,v.PolicyReason,v.PolicyCreatedBy,v.PolicyCreatedAtUtc,
           CASE WHEN v.PolicyState='BLOCKS_REQUEST' AND v.HasNoTrackLeaf=0
                THEN N'Nhu cầu này sinh TRƯỚC khi khai báo NO_TRACK nên chưa chuyển sang cấp trực tiếp từ kho. Xem trước bằng MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy (@Apply=0); nếu khai báo NO_TRACK là sai thì vô hiệu hóa chính sách.'
                WHEN v.PolicyState='BLOCKS_REQUEST'
                THEN N'Đã phân loại NO_TRACK: kho cấp trực tiếp bằng chứng từ kho linh kiện (cấp NO_TRACK), không đưa vào yêu cầu linh kiện sản xuất. Bỏ dòng này khỏi phiếu gửi.'
                ELSE N'Chính sách NO_TRACK có hiệu lực theo ngày kế hoạch nhưng chưa có hiệu lực hôm nay; kiểm tra ngày hiệu lực của chính sách.' END AS Advice
    FROM MES.vw_FVN_ComponentDemandLineTrackingPolicy v
    LEFT JOIN MES.FVN_ComponentDemandReviewLine rl ON rl.ComponentDemandLineId=v.ComponentDemandLineId AND rl.ComponentDemandReviewId=@ComponentDemandReviewId
    WHERE v.SiteCode=@SiteCode
      AND (v.TrackingModeToday='NO_TRACK' OR v.TrackingModeAtPlanDate='NO_TRACK')
      AND (@ProductionPlanLineId IS NULL OR v.ProductionPlanLineId=@ProductionPlanLineId)
      AND (@ComponentDemandId IS NULL OR v.ComponentDemandId=@ComponentDemandId)
      AND (@ComponentDemandReviewId IS NULL OR rl.ComponentDemandReviewLineId IS NOT NULL)
    ORDER BY v.ProductionPlanLineId,v.ComponentPartNo;
END;
GO

/* ---------- 3. Trigger: cùng điều kiện chặn, thông báo tiếng Việt ---------- */
ALTER TRIGGER MES.tr_FVN_ComponentRequestLine_BlockNoTrack
ON MES.FVN_ComponentRequestLine
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @N TABLE(ComponentPartNo nvarchar(100) NOT NULL PRIMARY KEY,PartDescription nvarchar(200) NULL);
    INSERT @N(ComponentPartNo,PartDescription)
    SELECT dl.ComponentPartNo,MAX(ip.Description)
    FROM inserted i
    JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandLineId=i.ComponentDemandLineId
    JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=dl.ComponentDemandId
    JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId=dh.ProductionPlanLineId
    CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode
        (dl.SiteCode,pl.ProductionLineCode,dl.OperationNo,dl.ComponentPartNo,CONVERT(date,SYSUTCDATETIME())) pm
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=dl.SiteCode AND ip.PartNo=dl.ComponentPartNo
    WHERE pm.TrackingMode='NO_TRACK'
    GROUP BY dl.ComponentPartNo;
    IF EXISTS(SELECT 1 FROM @N)
    BEGIN
        DECLARE @Cnt int=(SELECT COUNT(*) FROM @N),@List nvarchar(1500),@Msg nvarchar(2048);
        SET @List=STUFF((SELECT TOP (6) N'; '+ComponentPartNo+ISNULL(N' ('+NULLIF(LEFT(PartDescription,40),N'')+N')',N'')
                         FROM @N ORDER BY ComponentPartNo FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,2,N'');
        SET @Msg=LEFT(CONCAT(N'Không thể gửi yêu cầu linh kiện sản xuất: ',@Cnt,N' linh kiện đang khai báo NO_TRACK (không theo dõi sản xuất): ',@List,
                             CASE WHEN @Cnt>6 THEN CONCAT(N'; và ',@Cnt-6,N' linh kiện khác') ELSE N'' END,
                             N'. Loại các mã này khỏi phiếu gửi; kho cấp trực tiếp bằng chứng từ kho linh kiện (cấp NO_TRACK). ',
                             N'Nếu khai báo NO_TRACK là sai, vô hiệu hóa chính sách ở màn Chính sách theo dõi linh kiện rồi gửi lại. ',
                             N'Chi tiết: MES.usp_FVN_ComponentDemand_ListNoTrack.'),2040);
        THROW 58820,@Msg,1;
    END;
END;
GO

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT SELECT ON OBJECT::MES.vw_FVN_ComponentDemandLineTrackingPolicy TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentDemand_ListNoTrack TO MES_Operator;
END;
GO
IF ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_ComponentRequestLine_BlockNoTrack',N'TR')),N'') NOT LIKE N'%Không thể gửi yêu cầu linh kiện%'
   OR ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemand_ListNoTrack',N'P')),N'')=N''
   OR OBJECT_ID(N'MES.vw_FVN_ComponentDemandLineTrackingPolicy',N'V') IS NULL
    THROW 63185,N'Hậu kiểm 318 thất bại; không ghi sổ migration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='318')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('318',N'NO_TRACK policy visibility per demand line and Vietnamese block message');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='318';
GO
