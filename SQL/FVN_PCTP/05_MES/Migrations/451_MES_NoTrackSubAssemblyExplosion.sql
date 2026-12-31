/*
 Migration 451: NO_TRACK đúng nghĩa.
  - BTP NO_TRACK (có BOM): giữ dòng nhu cầu nguồn WIP (MAKE/WIP, còn thiếu = 0), KHÔNG vào yêu cầu linh kiện PART;
    bung BOM đệ quy, linh kiện con do kho PART xuất bằng chứng từ CẤP NO_TRACK.
  - Trong cây NO_TRACK: dừng bung tại BTP có chính sách TRACKED khai báo rõ / legacy ProductionPartPolicy (MAKE_TRACKED),
    hoặc mã mà Accounting Group là BUY. BTP con không khai báo gì thì bung tiếp.
  - Mã NO_TRACK không có BOM: như cũ (linh kiện lá, kho cấp bằng chứng từ).
  - VIRTUAL: KHÔNG đổi ở migration này (xem 452).
 Không sửa dữ liệu. Nhu cầu đã sinh chỉ đổi khi có người gọi Apply/Sync (hoặc mở rà soát / hủy phiếu như 449),
 và chỉ với dòng CHƯA có giao dịch (cấp, phiếu yêu cầu, chứng từ kho, lệnh sản xuất).
 Định nghĩa cũ được lưu ở MES.FVN_MigrationObjectBackup để rollback. Chạy lại an toàn. THROW 64600-64699.
 KIỂM TRA số 451 chưa bị dùng trong MES.FVN_SchemaMigration. CHƯA CHẠY trên SQL Server: áp trên bản sao trước.
 Chạy: sqlcmd -b -f 65001 -d FVN_PCTP -i 451_...sql
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 64600, N'Migration 451 chỉ chạy trong FVN_PCTP.', 1;
IF (SELECT COUNT(DISTINCT MigrationVersion) FROM MES.FVN_SchemaMigration
    WHERE MigrationVersion IN ('194','195','196','198','318','323','449','450')) <> 8
    THROW 64601, N'Cần đủ migration 194, 195, 196, 198, 318, 323, 449, 450.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '451')
BEGIN PRINT N'Migration 451 đã áp dụng; bỏ qua.'; RETURN; END;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @def nvarchar(max), @a nvarchar(max), @p int;

    IF OBJECT_ID(N'MES.FVN_MigrationObjectBackup', N'U') IS NULL
        CREATE TABLE MES.FVN_MigrationObjectBackup
        (
            MigrationVersion varchar(20) NOT NULL, ObjectName nvarchar(256) NOT NULL, Definition nvarchar(max) NOT NULL,
            BackedUpAtUtc datetime2(3) NOT NULL DEFAULT(SYSUTCDATETIME()),
            CONSTRAINT PK_FVN_MigrationObjectBackup PRIMARY KEY (MigrationVersion, ObjectName)
        );
    DELETE MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '451' AND ObjectName = N'MES.usp_FVN_GenerateComponentDemand';
    IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemand')) IS NULL THROW 64602, N'Thiếu đối tượng MES.usp_FVN_GenerateComponentDemand.', 1;
    INSERT MES.FVN_MigrationObjectBackup (MigrationVersion, ObjectName, Definition)
    VALUES ('451', N'MES.usp_FVN_GenerateComponentDemand', OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemand')));
    DELETE MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '451' AND ObjectName = N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy';
    IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy')) IS NULL THROW 64602, N'Thiếu đối tượng MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy.', 1;
    INSERT MES.FVN_MigrationObjectBackup (MigrationVersion, ObjectName, Definition)
    VALUES ('451', N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy', OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy')));
    DELETE MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '451' AND ObjectName = N'MES.usp_FVN_ComponentDemand_SyncNoTrack';
    IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemand_SyncNoTrack')) IS NULL THROW 64602, N'Thiếu đối tượng MES.usp_FVN_ComponentDemand_SyncNoTrack.', 1;
    INSERT MES.FVN_MigrationObjectBackup (MigrationVersion, ObjectName, Definition)
    VALUES ('451', N'MES.usp_FVN_ComponentDemand_SyncNoTrack', OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemand_SyncNoTrack')));
    DELETE MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '451' AND ObjectName = N'MES.usp_FVN_ComponentDemand_Reclassify';
    IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemand_Reclassify')) IS NULL THROW 64602, N'Thiếu đối tượng MES.usp_FVN_ComponentDemand_Reclassify.', 1;
    INSERT MES.FVN_MigrationObjectBackup (MigrationVersion, ObjectName, Definition)
    VALUES ('451', N'MES.usp_FVN_ComponentDemand_Reclassify', OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemand_Reclassify')));
    DELETE MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '451' AND ObjectName = N'MES.vw_FVN_ComponentDemandLineTrackingPolicy';
    IF OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_ComponentDemandLineTrackingPolicy')) IS NULL THROW 64602, N'Thiếu đối tượng MES.vw_FVN_ComponentDemandLineTrackingPolicy.', 1;
    INSERT MES.FVN_MigrationObjectBackup (MigrationVersion, ObjectName, Definition)
    VALUES ('451', N'MES.vw_FVN_ComponentDemandLineTrackingPolicy', OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_ComponentDemandLineTrackingPolicy')));
    DELETE MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '451' AND ObjectName = N'MES.tr_FVN_ComponentRequestLine_BlockNoTrack';
    IF OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_ComponentRequestLine_BlockNoTrack')) IS NULL THROW 64602, N'Thiếu đối tượng MES.tr_FVN_ComponentRequestLine_BlockNoTrack.', 1;
    INSERT MES.FVN_MigrationObjectBackup (MigrationVersion, ObjectName, Definition)
    VALUES ('451', N'MES.tr_FVN_ComponentRequestLine_BlockNoTrack', OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_ComponentRequestLine_BlockNoTrack')));

    IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_FVN_ComponentDemandExpansion_Disposition'
               AND parent_object_id = OBJECT_ID(N'MES.FVN_ComponentDemandExpansion'))
        ALTER TABLE MES.FVN_ComponentDemandExpansion DROP CONSTRAINT CK_FVN_ComponentDemandExpansion_Disposition;
    ALTER TABLE MES.FVN_ComponentDemandExpansion WITH CHECK ADD CONSTRAINT CK_FVN_ComponentDemandExpansion_Disposition
        CHECK (Disposition IN ('BUY_LEAF', 'MAKE_TRACKED', 'VIRTUAL_EXPLODED', 'NO_TRACK_LEAF', 'NO_TRACK_EXPLODED'));

    /* ---- vá MES.usp_FVN_GenerateComponentDemand theo điểm neo (mỗi điểm phải xuất hiện đúng 1 lần) ---- */
    SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemand'));
    IF @def IS NULL THROW 64620, N'Không đọc được MES.usp_FVN_GenerateComponentDemand.', 1;
    SET @a = N'OutputLotType varchar(8) NULL, Disposition varchar(20) NULL';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64621, N'MES.usp_FVN_GenerateComponentDemand: điểm neo #1 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'OutputLotType varchar(8) NULL, Disposition varchar(20) NULL, NtPolicyId bigint NULL'));
    SET @a = N'WHERE BomLevel = @Level;';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64621, N'MES.usp_FVN_GenerateComponentDemand: điểm neo #2 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'WHERE BomLevel = @Level;

   /* 451: NO_TRACK = không theo dõi BTP trên MES nhưng VẪN bung BOM để kho PART cấp linh kiện con. */
   UPDATE ch SET ch.NtPolicyId = pa.NtPolicyId
   FROM #Node ch JOIN #Node pa ON pa.NodeNo = ch.ParentNodeNo WHERE ch.BomLevel = @Level;
   UPDATE #Node SET NtPolicyId = TrackingPolicyId
   WHERE BomLevel = @Level AND NtPolicyId IS NULL AND TrackingMode = ''NO_TRACK'';
   UPDATE #Node SET Disposition = CASE
          WHEN TrackingMode = ''NO_TRACK'' THEN CASE WHEN AltCount >= 1 THEN ''NO_TRACK_EXPLODED'' ELSE ''NO_TRACK_LEAF'' END
          WHEN OutputLotType IS NOT NULL OR (TrackingPolicyId IS NOT NULL AND AltCount >= 1) THEN ''MAKE_TRACKED''
          WHEN AltCount >= 1 AND ISNULL(AccGroupMake, 1) = 1 THEN ''NO_TRACK_EXPLODED''
          ELSE ''NO_TRACK_LEAF'' END
   WHERE BomLevel = @Level AND NtPolicyId IS NOT NULL AND TrackingMode <> ''VIRTUAL'';

   SET @Part = NULL;
   SELECT TOP(1) @Part = n.ComponentPartNo FROM #Node n
   WHERE n.BomLevel = @Level AND n.Disposition = ''NO_TRACK_EXPLODED'' AND n.AltCount > 1 ORDER BY n.NodeNo;
   IF @Part IS NOT NULL
   BEGIN
    SET @Msg = CONCAT(N''NO_TRACK sub-assembly has more than one effective BOM alternative; engineering selection is required: '', @Part);
    THROW 64610, @Msg, 1;
   END;'));
    SET @a = N'WHERE n.BomLevel = @Level AND n.Disposition = ''MAKE_TRACKED'' AND n.UomCode IS NULL ORDER BY n.NodeNo;';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64621, N'MES.usp_FVN_GenerateComponentDemand: điểm neo #3 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'WHERE n.BomLevel = @Level AND n.Disposition IN (''MAKE_TRACKED'',''NO_TRACK_EXPLODED'') AND n.UomCode IS NULL ORDER BY n.NodeNo;'));
    SET @a = N'WHERE BomLevel = @Level AND Disposition = ''VIRTUAL_EXPLODED'')';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64621, N'MES.usp_FVN_GenerateComponentDemand: điểm neo #4 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'WHERE BomLevel = @Level AND Disposition IN (''VIRTUAL_EXPLODED'',''NO_TRACK_EXPLODED''))'));
    SET @a = N'WHERE n.BomLevel = @Level AND n.Disposition = ''VIRTUAL_EXPLODED'';';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64621, N'MES.usp_FVN_GenerateComponentDemand: điểm neo #5 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'WHERE n.BomLevel = @Level AND n.Disposition IN (''NO_TRACK_EXPLODED'',''VIRTUAL_EXPLODED'');'));
    SET @a = N'/* one demand line per part; VIRTUAL parents produce no line, their children do */';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64621, N'MES.usp_FVN_GenerateComponentDemand: điểm neo #6 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'/* 451: dòng trong cây NO_TRACK ghi id chính sách gốc (để chặn đúng kênh yêu cầu sản xuất). */
  UPDATE #Node SET TrackingPolicyId = NtPolicyId
  WHERE NtPolicyId IS NOT NULL AND Disposition IN (''NO_TRACK_LEAF'',''NO_TRACK_EXPLODED'');

  SET @Part = NULL;
  SELECT TOP(1) @Part = n.ComponentPartNo FROM #Node n
  WHERE n.Disposition IN (''MAKE_TRACKED'',''BUY_LEAF'',''NO_TRACK_LEAF'',''NO_TRACK_EXPLODED'')
  GROUP BY n.ComponentPartNo
  HAVING MAX(CASE WHEN n.Disposition = ''NO_TRACK_EXPLODED'' THEN 1 ELSE 0 END) = 1
     AND MAX(CASE WHEN n.Disposition <> ''NO_TRACK_EXPLODED'' THEN 1 ELSE 0 END) = 1;
  IF @Part IS NOT NULL
  BEGIN
   SET @Msg = CONCAT(N''Same part is a NO_TRACK sub-assembly in one BOM branch and something else in another: '', @Part);
   THROW 64611, @Msg, 1;
  END;

  /* one demand line per part; VIRTUAL parents produce no line, their children do */'));
    SET @a = N'WHERE n.Disposition IN (''MAKE_TRACKED'', ''BUY_LEAF'', ''NO_TRACK_LEAF'') AND n.UomCode IS NOT NULL';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64621, N'MES.usp_FVN_GenerateComponentDemand: điểm neo #7 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'WHERE n.Disposition IN (''MAKE_TRACKED'', ''BUY_LEAF'', ''NO_TRACK_LEAF'', ''NO_TRACK_EXPLODED'') AND n.UomCode IS NOT NULL'));
    SET @a = N'IF NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId = @DemandId)';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64621, N'MES.usp_FVN_GenerateComponentDemand: điểm neo #8 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'/* 451: BTP NO_TRACK giữ nguồn WIP, không yêu cầu PART; phần thiếu nằm ở linh kiện con. */
  UPDATE dl SET dl.SupplyMode = ''MAKE'', dl.SourceAreaCode = ''WIP'', dl.NetRequiredQty = 0
  FROM MES.FVN_ComponentDemandLine dl
  WHERE dl.ComponentDemandId = @DemandId
    AND EXISTS (SELECT 1 FROM #Node n WHERE n.ComponentPartNo = dl.ComponentPartNo AND n.Disposition = ''NO_TRACK_EXPLODED'');

  IF NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId = @DemandId)'));
    SET @p = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64622, N'Không nhận diện được header MES.usp_FVN_GenerateComponentDemand.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    SET @def = N'ALTER PROCEDURE MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy
    @ProductionPlanLineId bigint, @ActorCode nvarchar(100), @Apply bit = 0
AS
BEGIN
    /* 451. Trả đúng 7 cột như bản 198 (usp_FVN_ComponentDemand_SyncNoTrack dùng INSERT ... EXEC). */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @ProductionPlanLineId IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'''') IS NULL
        THROW 59090, ''Plan line and actor are required.'', 1;
    DECLARE @DemandId bigint, @Site nvarchar(30), @Parent nvarchar(100), @PlanQty decimal(19,6), @LineCode nvarchar(30), @PlanDate date;
    SELECT @DemandId = h.ComponentDemandId, @Site = h.SiteCode, @Parent = h.ProductPartNo, @PlanQty = h.PlannedQty,
           @LineCode = l.ProductionLineCode, @PlanDate = ISNULL(l.ProductionDate, p.PlanDate)
    FROM MES.FVN_ComponentDemandHeader h
    JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanLineId = h.ProductionPlanLineId
    JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId = l.ProductionPlanId
    WHERE h.ProductionPlanLineId = @ProductionPlanLineId AND h.Status <> ''CANCELLED'';
    IF @DemandId IS NULL THROW 59091, ''Plan line has no component demand.'', 1;

    DECLARE @AsOf datetime2(0) = CAST(@PlanDate AS datetime2(0));
    DECLARE @HasExpansion bit = CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandExpansion WHERE ComponentDemandId = @DemandId) THEN 1 ELSE 0 END;
    DECLARE @HasOrder bit = CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_ProductionOrder WHERE ProductionPlanLineId = @ProductionPlanLineId) THEN 1 ELSE 0 END;

    BEGIN TRY
        BEGIN TRANSACTION;
        /* khóa header để hai phiên không bung cùng một nhu cầu */
        DECLARE @Dummy bigint;
        SELECT @Dummy = ComponentDemandId FROM MES.FVN_ComponentDemandHeader WITH (UPDLOCK, HOLDLOCK) WHERE ComponentDemandId = @DemandId;

        DECLARE @Root TABLE (ComponentDemandLineId bigint PRIMARY KEY, ComponentPartNo nvarchar(100) NOT NULL, OldSupplyMode varchar(4) NULL,
                             PolicyId bigint NULL, AltCount int NOT NULL, RequiredQty decimal(19,6) NOT NULL, OperationNo nvarchar(40) NULL,
                             Action varchar(40) NOT NULL);
        INSERT @Root
        SELECT dl.ComponentDemandLineId, dl.ComponentPartNo, dl.SupplyMode, t.TrackingPolicyId, a.Cnt, dl.RequiredQty, dl.OperationNo,
               CASE WHEN @HasOrder = 1 THEN ''BLOCKED_PRODUCTION_ORDER''
                    WHEN @HasExpansion = 0 THEN ''SKIPPED_LEGACY_DEMAND''
                    WHEN a.Cnt > 1 THEN ''SKIPPED_BOM_AMBIGUOUS''
                    WHEN dl.IssuedQty > 0 THEN ''SKIPPED_ISSUED''
                    WHEN EXISTS (SELECT 1 FROM MES.FVN_ComponentRequestLine rl JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId = rl.ComponentRequestId
                                 WHERE rl.ComponentDemandLineId = dl.ComponentDemandLineId AND r.Status <> ''CANCELLED'') THEN ''SKIPPED_OPEN_REQUEST''
                    WHEN EXISTS (SELECT 1 FROM MES.FVN_WhComponentVoucherLine vl WHERE vl.ComponentDemandLineId = dl.ComponentDemandLineId) THEN ''SKIPPED_VOUCHER''
                    ELSE ''APPLY_NO_TRACK'' END
        FROM MES.FVN_ComponentDemandLine dl
        CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode(@Site, @LineCode, dl.OperationNo, dl.ComponentPartNo, @PlanDate) t
        CROSS APPLY (SELECT COUNT(*) AS Cnt FROM MES.fn_FVN_EffectiveBomAlternatives(@Site, dl.ComponentPartNo, @AsOf)) a
        WHERE dl.ComponentDemandId = @DemandId AND t.TrackingMode = ''NO_TRACK''
          AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandExpansion x WHERE x.ComponentDemandId = dl.ComponentDemandId
                          AND x.ComponentPartNo = dl.ComponentPartNo
                          AND (x.Disposition = ''NO_TRACK_EXPLODED'' OR (a.Cnt = 0 AND x.Disposition = ''NO_TRACK_LEAF'')));

        /* ---- cây BOM dưới từng BTP NO_TRACK (chỉ trong bảng tạm) ---- */
        CREATE TABLE #Node
        (
            Id int IDENTITY(1,1) NOT NULL PRIMARY KEY, ParentId int NULL, RootLineId bigint NOT NULL, NodeNo int NULL, BomLevel int NOT NULL,
            ParentPartNo nvarchar(100) NOT NULL, VirtualParentPartNo nvarchar(100) NULL, ComponentPartNo nvarchar(100) NOT NULL,
            OperationNo nvarchar(40) NULL, QtyPerParent decimal(19,6) NOT NULL, RequiredQty decimal(19,6) NOT NULL, UomCode nvarchar(40) NULL,
            PathText nvarchar(2000) NOT NULL, AltCount int NULL, AccGroupMake bit NULL, TrackingMode varchar(8) NULL, TrackingPolicyId bigint NULL,
            OutputLotType varchar(8) NULL, Disposition varchar(20) NULL, IsRoot bit NOT NULL DEFAULT(0)
        );

        /* gốc = các dòng khai triển hiện có của BTP. Bỏ dòng NO_TRACK_LEAF trùng do bản 198 thêm (cùng quy tắc 450). */
        INSERT #Node (RootLineId, NodeNo, BomLevel, ParentPartNo, VirtualParentPartNo, ComponentPartNo, OperationNo, QtyPerParent, RequiredQty,
                      PathText, AltCount, TrackingPolicyId, Disposition, IsRoot)
        SELECT r.ComponentDemandLineId, x.NodeNo, x.BomLevel, x.ParentPartNo, x.VirtualParentPartNo, x.ComponentPartNo, x.OperationNo,
               x.QtyPerParent, x.RequiredQty, x.PathText, r.AltCount, r.PolicyId, ''NO_TRACK_EXPLODED'', 1
        FROM @Root r
        JOIN MES.FVN_ComponentDemandExpansion x ON x.ComponentDemandId = @DemandId AND x.ComponentPartNo = r.ComponentPartNo
        WHERE r.Action = ''APPLY_NO_TRACK'' AND r.AltCount = 1
          AND NOT (x.Disposition = ''NO_TRACK_LEAF'' AND x.RequiredQty = r.RequiredQty
                   AND EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandExpansion o WHERE o.ComponentDemandId = x.ComponentDemandId
                               AND o.ComponentPartNo = x.ComponentPartNo AND o.Disposition IN (''BUY_LEAF'',''MAKE_TRACKED'')));

        DECLARE @Level int = (SELECT MIN(BomLevel) FROM #Node), @MaxLevel int;
        WHILE @Level IS NOT NULL AND @Level <= 10
        BEGIN
            INSERT #Node (ParentId, RootLineId, BomLevel, ParentPartNo, VirtualParentPartNo, ComponentPartNo, OperationNo, QtyPerParent,
                          RequiredQty, UomCode, PathText)
            SELECT n.Id, n.RootLineId, n.BomLevel + 1, n.ComponentPartNo, n.ComponentPartNo, c.ComponentPartNo, CONVERT(nvarchar(40), c.OperationNo),
                   CONVERT(decimal(19,6), c.QtyPerAssembly), CONVERT(decimal(19,6), n.RequiredQty * c.QtyPerAssembly),
                   CONVERT(nvarchar(40), ip.UnitMeas), n.PathText + c.ComponentPartNo + N''|''
            FROM #Node n
            CROSS APPLY MES.fn_FVN_EffectiveBomAlternatives(@Site, n.ComponentPartNo, @AsOf) alt
            JOIN IFS.FVN_BomComponent c
              ON c.SiteCode = @Site AND c.PartNo = n.ComponentPartNo
             AND c.EngChgLevel = alt.EngChgLevel AND c.BomTypeDb = alt.BomTypeDb AND c.AlternativeNo = alt.AlternativeNo
             AND c.EffectiveInDate <= @AsOf AND (c.EffectiveOutDate IS NULL OR c.EffectiveOutDate >= @AsOf)
             AND c.QtyPerAssembly > 0
            LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = c.ComponentContract AND ip.PartNo = c.ComponentPartNo
            WHERE n.BomLevel = @Level AND n.Disposition IN (''NO_TRACK_EXPLODED'',''VIRTUAL_EXPLODED'');
            IF @@ROWCOUNT = 0
            BEGIN
                SELECT @Level = MIN(BomLevel) FROM #Node WHERE BomLevel > @Level;
                CONTINUE;
            END;

            UPDATE n SET
                n.AltCount = (SELECT COUNT(*) FROM MES.fn_FVN_EffectiveBomAlternatives(@Site, n.ComponentPartNo, @AsOf)),
                n.AccGroupMake = (SELECT TOP(1) CONVERT(bit, CASE WHEN ag.SupplyMode = ''MAKE'' THEN 1 ELSE 0 END)
                                  FROM IFS.FVN_InventoryPart ipx
                                  JOIN MES.FVN_ProductionAccountingGroupConfig ag ON ag.AccountingGroup = LTRIM(RTRIM(ipx.AccountingGroup))
                                  WHERE ipx.SiteCode = @Site AND ipx.PartNo = n.ComponentPartNo),
                n.TrackingMode = t.TrackingMode, n.TrackingPolicyId = t.TrackingPolicyId,
                n.OutputLotType = (SELECT TOP(1) pp.OutputLotType FROM MES.FVN_ProductionPartPolicy pp
                                   WHERE pp.SiteCode = @Site AND pp.PartNo = n.ComponentPartNo AND pp.IsActive = 1)
            FROM #Node n
            CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode(@Site, @LineCode, n.OperationNo, n.ComponentPartNo, @PlanDate) t
            WHERE n.BomLevel = @Level + 1 AND n.ParentId IS NOT NULL;

            UPDATE #Node SET Disposition = CASE WHEN TrackingMode = ''VIRTUAL'' THEN ''VIRTUAL_EXPLODED'' ELSE CASE
          WHEN TrackingMode = ''NO_TRACK'' THEN CASE WHEN AltCount >= 1 THEN ''NO_TRACK_EXPLODED'' ELSE ''NO_TRACK_LEAF'' END
          WHEN OutputLotType IS NOT NULL OR (TrackingPolicyId IS NOT NULL AND AltCount >= 1) THEN ''MAKE_TRACKED''
          WHEN AltCount >= 1 AND ISNULL(AccGroupMake, 1) = 1 THEN ''NO_TRACK_EXPLODED''
          ELSE ''NO_TRACK_LEAF'' END END
            WHERE BomLevel = @Level + 1 AND ParentId IS NOT NULL;
            SET @Level = @Level + 1;
        END;

        /* BOM không dùng được bên trong cây: bỏ qua cả gốc, không áp dở dang */
        UPDATE r SET r.Action = ''SKIPPED_CHILD_BOM''
        FROM @Root r WHERE r.Action = ''APPLY_NO_TRACK'' AND EXISTS (SELECT 1 FROM #Node n WHERE n.RootLineId = r.ComponentDemandLineId
             AND (n.AltCount > 1 AND n.Disposition IN (''NO_TRACK_EXPLODED'',''VIRTUAL_EXPLODED'')
                  OR n.UomCode IS NULL AND n.IsRoot = 0 OR n.BomLevel > 10));   /* BOM vòng lặp cũng rơi vào đây */
        UPDATE r SET r.Action = ''SKIPPED_CHILD_BOM''
        FROM @Root r WHERE r.Action = ''APPLY_NO_TRACK'' AND EXISTS (SELECT 1 FROM #Node n WHERE n.RootLineId = r.ComponentDemandLineId
             AND n.Disposition = ''VIRTUAL_EXPLODED'' AND n.AltCount = 0);
        UPDATE r SET r.Action = ''SKIPPED_HAS_NO_BOM_ROWS''
        FROM @Root r WHERE r.Action = ''APPLY_NO_TRACK'' AND r.AltCount = 1
             AND NOT EXISTS (SELECT 1 FROM #Node n WHERE n.RootLineId = r.ComponentDemandLineId AND n.IsRoot = 0);
        /* linh kiện con trùng một dòng nhu cầu đã có giao dịch / khác kiểu cấp */
        UPDATE r SET r.Action = ''SKIPPED_CHILD_IN_USE''
        FROM @Root r WHERE r.Action = ''APPLY_NO_TRACK'' AND EXISTS
        (
            SELECT 1 FROM #Node n
            JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandId = @DemandId AND dl.ComponentPartNo = n.ComponentPartNo
            WHERE n.RootLineId = r.ComponentDemandLineId AND n.IsRoot = 0
              AND (dl.IssuedQty > 0
                   OR (dl.SupplyMode = ''MAKE'' AND n.Disposition = ''NO_TRACK_LEAF'')
                   OR (dl.SupplyMode = ''BUY'' AND n.Disposition <> ''NO_TRACK_LEAF'')
                   OR EXISTS (SELECT 1 FROM MES.FVN_ComponentRequestLine rl JOIN MES.FVN_ComponentRequest q ON q.ComponentRequestId = rl.ComponentRequestId
                              WHERE rl.ComponentDemandLineId = dl.ComponentDemandLineId AND q.Status <> ''CANCELLED'')
                   OR EXISTS (SELECT 1 FROM MES.FVN_WhComponentVoucherLine vl WHERE vl.ComponentDemandLineId = dl.ComponentDemandLineId))
        );

        IF @Apply = 1 AND EXISTS (SELECT 1 FROM @Root WHERE Action = ''APPLY_NO_TRACK'')
        BEGIN
            DELETE n FROM #Node n JOIN @Root r ON r.ComponentDemandLineId = n.RootLineId WHERE r.Action <> ''APPLY_NO_TRACK'';
            IF EXISTS (SELECT 1 FROM #Node WHERE IsRoot = 0 GROUP BY ComponentPartNo
                       HAVING COUNT(DISTINCT CASE WHEN Disposition = ''NO_TRACK_LEAF'' THEN ''BUY'' ELSE Disposition END) > 1)
                THROW 64612, N''Một linh kiện vừa là BTP vừa là linh kiện cấp trong cây NO_TRACK; kiểm tra BOM / chính sách.'', 1;

            /* 1) BTP gốc: đổi disposition dòng khai triển, nguồn WIP, không còn phải cấp */
            UPDATE x SET x.Disposition = ''NO_TRACK_EXPLODED'', x.TrackingMode = ''NO_TRACK'', x.TrackingPolicyId = r.PolicyId
            FROM MES.FVN_ComponentDemandExpansion x
            JOIN @Root r ON r.ComponentPartNo = x.ComponentPartNo AND r.Action = ''APPLY_NO_TRACK'' AND r.AltCount = 1
            WHERE x.ComponentDemandId = @DemandId;
            UPDATE dl SET dl.SupplyMode = ''MAKE'', dl.SourceAreaCode = ''WIP'', dl.NetRequiredQty = 0
            FROM MES.FVN_ComponentDemandLine dl
            JOIN @Root r ON r.ComponentDemandLineId = dl.ComponentDemandLineId
            WHERE r.Action = ''APPLY_NO_TRACK'' AND r.AltCount = 1;

            /* 2) mã NO_TRACK không có BOM: giữ hành vi 198 (linh kiện lá, kho cấp bằng chứng từ) */
            UPDATE x SET x.Disposition = ''NO_TRACK_LEAF'', x.TrackingMode = ''NO_TRACK'', x.TrackingPolicyId = r.PolicyId
            FROM MES.FVN_ComponentDemandExpansion x
            JOIN @Root r ON r.ComponentPartNo = x.ComponentPartNo AND r.Action = ''APPLY_NO_TRACK'' AND r.AltCount = 0
            WHERE x.ComponentDemandId = @DemandId;
            UPDATE dl SET dl.SupplyMode = ''BUY'', dl.SourceAreaCode = ''PART''
            FROM MES.FVN_ComponentDemandLine dl
            JOIN @Root r ON r.ComponentDemandLineId = dl.ComponentDemandLineId
            WHERE r.Action = ''APPLY_NO_TRACK'' AND r.AltCount = 0;

            /* 3) dòng khai triển con */
            DECLARE @Next int = ISNULL((SELECT MAX(NodeNo) FROM MES.FVN_ComponentDemandExpansion WHERE ComponentDemandId = @DemandId), 0);
            UPDATE n SET n.NodeNo = @Next + s.Seq
            FROM #Node n JOIN (SELECT Id, ROW_NUMBER() OVER (ORDER BY Id) AS Seq FROM #Node WHERE IsRoot = 0) s ON s.Id = n.Id;
            INSERT MES.FVN_ComponentDemandExpansion (ComponentDemandId, NodeNo, ParentNodeNo, BomLevel, ParentPartNo, VirtualParentPartNo,
                   ComponentPartNo, OperationNo, QtyPerParent, RequiredQty, TrackingMode, TrackingPolicyId, Disposition, PathText)
            SELECT @DemandId, n.NodeNo, pa.NodeNo, n.BomLevel, n.ParentPartNo, n.VirtualParentPartNo, n.ComponentPartNo, n.OperationNo,
                   n.QtyPerParent, n.RequiredQty, n.TrackingMode,
                   CASE WHEN n.Disposition IN (''NO_TRACK_LEAF'',''NO_TRACK_EXPLODED'') THEN r.PolicyId ELSE n.TrackingPolicyId END,
                   n.Disposition, n.PathText
            FROM #Node n
            JOIN #Node pa ON pa.Id = n.ParentId
            JOIN @Root r ON r.ComponentDemandLineId = n.RootLineId
            WHERE n.IsRoot = 0;

            /* 4) dòng nhu cầu cho linh kiện con: cộng vào dòng đã có hoặc thêm mới (một dòng / mã) */
            SELECT ComponentPartNo, SUM(RequiredQty) AS Qty, MAX(UomCode) AS UomCode, MAX(OperationNo) AS OperationNo,
                   MAX(Disposition) AS Disposition
            INTO #Child
            FROM #Node WHERE IsRoot = 0 AND Disposition <> ''VIRTUAL_EXPLODED''
            GROUP BY ComponentPartNo;

            UPDATE dl SET dl.RequiredQty = dl.RequiredQty + c.Qty,
                          dl.NetRequiredQty = CASE WHEN c.Disposition = ''NO_TRACK_EXPLODED'' THEN dl.NetRequiredQty ELSE dl.NetRequiredQty + c.Qty END
            FROM MES.FVN_ComponentDemandLine dl JOIN #Child c ON c.ComponentPartNo = dl.ComponentPartNo
            WHERE dl.ComponentDemandId = @DemandId;

            INSERT MES.FVN_ComponentDemandLine (ComponentDemandId, SiteCode, ComponentPartNo, RequiredQty, PartAvailableQty,
                   NetRequiredQty, UomCode, OperationNo, SupplyMode, SourceAreaCode)
            SELECT @DemandId, @Site, c.ComponentPartNo, c.Qty, 0,
                   CASE WHEN c.Disposition = ''NO_TRACK_EXPLODED'' THEN 0
                        WHEN c.Disposition = ''MAKE_TRACKED'' THEN CASE WHEN c.Qty > ISNULL(w.Qty, 0) THEN c.Qty - ISNULL(w.Qty, 0) ELSE 0 END
                        ELSE c.Qty END, c.UomCode, c.OperationNo,
                   CASE WHEN c.Disposition = ''NO_TRACK_LEAF'' THEN ''BUY'' ELSE ''MAKE'' END,
                   CASE WHEN c.Disposition = ''NO_TRACK_LEAF'' THEN ''PART'' ELSE ''WIP'' END
            FROM #Child c
            OUTER APPLY (SELECT SUM(b.OnHandQty - b.ReservedQty) AS Qty
                         FROM MES.FVN_InventoryBalance b
                         JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo
                              AND la.AreaCount = 1 AND la.AreaCode = ''WIP''
                         WHERE b.SiteCode = @Site AND b.PartNo = c.ComponentPartNo AND b.StockState = ''WIP'') w
            WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandLine dl WHERE dl.ComponentDemandId = @DemandId AND dl.ComponentPartNo = c.ComponentPartNo);

            EXEC MES.usp_FVN_ComponentDemand_RefreshNet @ComponentDemandId = @DemandId;
        END;
        COMMIT;

        SELECT @ProductionPlanLineId AS ProductionPlanLineId, @DemandId AS ComponentDemandId, r.ComponentDemandLineId, r.ComponentPartNo,
               r.OldSupplyMode, r.Action, CONVERT(bit, CASE WHEN @Apply = 1 AND r.Action = ''APPLY_NO_TRACK'' THEN 1 ELSE 0 END) AS Applied
        FROM @Root r ORDER BY r.ComponentPartNo;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK;
        THROW;
    END CATCH
END';
    EXEC (@def);

    SET @def = N'ALTER PROCEDURE MES.usp_FVN_ComponentDemand_SyncNoTrack
    @SiteCode nvarchar(30), @ProductionPlanLineId bigint, @ActorCode nvarchar(100),
    @Apply bit = 0, @Quiet bit = 0
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)), N'''') IS NULL OR @ProductionPlanLineId IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'''') IS NULL
        THROW 64510, N''SiteCode, dòng kế hoạch và người thao tác là bắt buộc.'', 1;
    DECLARE @DemandId bigint;
    SELECT @DemandId = ComponentDemandId FROM MES.FVN_ComponentDemandHeader
    WHERE SiteCode = @SiteCode AND ProductionPlanLineId = @ProductionPlanLineId AND Status <> ''CANCELLED'';
    IF @DemandId IS NULL RETURN;

    DECLARE @Nt TABLE (ProductionPlanLineId bigint, ComponentDemandId bigint, ComponentDemandLineId bigint,
                       ComponentPartNo nvarchar(100), OldSupplyMode varchar(4), Action varchar(40), Applied bit);
    DECLARE @Lock nvarchar(100) = CONCAT(N''FVN_NOTRACK_SYNC:'', @DemandId), @Rc int;
    IF @Apply = 1
    BEGIN
        EXEC @Rc = sys.sp_getapplock @Resource = @Lock, @LockMode = ''Exclusive'', @LockOwner = ''Session'', @LockTimeout = 10000;
        IF @Rc < 0 THROW 64511, N''Đang có phiên khác đồng bộ NO_TRACK cho nhu cầu này. Thử lại.'', 1;
    END;
    BEGIN TRY
        INSERT @Nt EXEC MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy
            @ProductionPlanLineId = @ProductionPlanLineId, @ActorCode = @ActorCode, @Apply = @Apply;
        IF @Apply = 1 EXEC sys.sp_releaseapplock @Resource = @Lock, @LockOwner = ''Session'';
    END TRY
    BEGIN CATCH
        IF @Apply = 1 AND APPLOCK_MODE(''public'', @Lock, ''Session'') <> ''NoLock''
            EXEC sys.sp_releaseapplock @Resource = @Lock, @LockOwner = ''Session'';
        THROW;
    END CATCH;

    IF @Quiet = 1 RETURN;

    SELECT v.ComponentDemandLineId, v.ComponentPartNo,
           CASE WHEN v.NetRequiredQty - v.IssuedQty > 0 THEN v.NetRequiredQty - v.IssuedQty ELSE 0 END AS OutstandingQty,
           v.HasNoTrackLeaf,
           CONVERT(bit, CASE WHEN v.PolicyState = ''BLOCKS_REQUEST'' THEN 1 ELSE 0 END) AS BlocksRequest,
           CASE WHEN n.Action IS NOT NULL AND n.Applied = 0 THEN n.Action
                WHEN e.IsBtp = 1 THEN ''BTP_NO_TRACK''
                WHEN n.Applied = 1 THEN ''APPLIED''
                WHEN v.HasNoTrackLeaf = 1 THEN ''READY''
                ELSE ''NOT_EFFECTIVE_AT_PLAN_DATE'' END AS Action
    FROM MES.vw_FVN_ComponentDemandLineTrackingPolicy v
    LEFT JOIN @Nt n ON n.ComponentDemandLineId = v.ComponentDemandLineId
    CROSS APPLY (SELECT CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandExpansion x WHERE x.ComponentDemandId = v.ComponentDemandId
                             AND x.ComponentPartNo = v.ComponentPartNo AND x.Disposition = ''NO_TRACK_EXPLODED'') THEN 1 ELSE 0 END AS IsBtp) e
    WHERE v.ComponentDemandId = @DemandId
      AND (v.TrackingModeToday = ''NO_TRACK'' OR v.TrackingModeAtPlanDate = ''NO_TRACK'' OR v.HasNoTrackLeaf = 1 OR e.IsBtp = 1)
    ORDER BY v.ComponentPartNo;
END';
    EXEC (@def);

    SET @def = N'ALTER VIEW MES.vw_FVN_ComponentDemandLineTrackingPolicy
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
                                      AND x.Disposition=''NO_TRACK_LEAF'') THEN 1 ELSE 0 END) AS HasNoTrackLeaf,
       /* 451: linh kiện con của BTP NO_TRACK cũng thuộc kênh chứng từ kho, chừng nào chính sách gốc còn dùng */
       CASE WHEN now_.TrackingMode=''NO_TRACK'' OR inh.TrackingPolicyId IS NOT NULL THEN ''BLOCKS_REQUEST''
            WHEN plan_.TrackingMode=''NO_TRACK'' THEN ''NO_TRACK_AT_PLAN_DATE_ONLY''
            ELSE ''NOT_NO_TRACK'' END AS PolicyState
FROM MES.FVN_ComponentDemandLine dl
JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=dl.ComponentDemandId
JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId=dh.ProductionPlanLineId
JOIN MES.FVN_ProductionPlan pp ON pp.ProductionPlanId=pl.ProductionPlanId
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=dl.SiteCode AND ip.PartNo=dl.ComponentPartNo
CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode(dl.SiteCode,pl.ProductionLineCode,dl.OperationNo,dl.ComponentPartNo,CONVERT(date,SYSUTCDATETIME())) now_
CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode(dl.SiteCode,pl.ProductionLineCode,dl.OperationNo,dl.ComponentPartNo,CONVERT(date,ISNULL(pl.ProductionDate,pp.PlanDate))) plan_
OUTER APPLY (SELECT TOP(1) x.TrackingPolicyId FROM MES.FVN_ComponentDemandExpansion x
             JOIN MES.FVN_ProductionPartTrackingPolicy a ON a.TrackingPolicyId=x.TrackingPolicyId AND a.IsActive=1 AND a.TrackingMode=''NO_TRACK''
             WHERE x.ComponentDemandId=dl.ComponentDemandId AND x.ComponentPartNo=dl.ComponentPartNo AND x.Disposition=''NO_TRACK_LEAF'') inh
LEFT JOIN MES.FVN_ProductionPartTrackingPolicy pol ON pol.TrackingPolicyId=COALESCE(inh.TrackingPolicyId,
       CASE WHEN now_.TrackingMode=''NO_TRACK'' THEN now_.TrackingPolicyId ELSE plan_.TrackingPolicyId END)
WHERE dh.Status<>''CANCELLED'';';
    EXEC (@def);

    SET @def = N'ALTER TRIGGER MES.tr_FVN_ComponentRequestLine_BlockNoTrack
ON MES.FVN_ComponentRequestLine
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(RequestedQty) RETURN;   /* 451: cập nhật IssuedQty của phiếu cũ không bị chặn */
    DECLARE @N TABLE(ComponentPartNo nvarchar(100) NOT NULL PRIMARY KEY,PartDescription nvarchar(200) NULL);
    INSERT @N(ComponentPartNo,PartDescription)
    SELECT v.ComponentPartNo,MAX(v.ComponentDescription)
    FROM inserted i
    JOIN MES.vw_FVN_ComponentDemandLineTrackingPolicy v ON v.ComponentDemandLineId=i.ComponentDemandLineId
    WHERE v.PolicyState=''BLOCKS_REQUEST''
    GROUP BY v.ComponentPartNo;
    IF EXISTS(SELECT 1 FROM @N)
    BEGIN
        DECLARE @Cnt int=(SELECT COUNT(*) FROM @N),@List nvarchar(1500),@Msg nvarchar(2048);
        SET @List=STUFF((SELECT TOP (6) N''; ''+ComponentPartNo+ISNULL(N'' (''+NULLIF(LEFT(PartDescription,40),N'''')+N'')'',N'''')
                         FROM @N ORDER BY ComponentPartNo FOR XML PATH(N''''),TYPE).value(''.'',''nvarchar(max)''),1,2,N'''');
        SET @Msg=LEFT(CONCAT(N''Không thể gửi yêu cầu linh kiện sản xuất: '',@Cnt,N'' linh kiện thuộc NO_TRACK (BTP không theo dõi hoặc linh kiện con của nó): '',@List,
                             CASE WHEN @Cnt>6 THEN CONCAT(N''; và '',@Cnt-6,N'' linh kiện khác'') ELSE N'''' END,
                             N''. Loại các mã này khỏi phiếu; kho cấp bằng chứng từ kho linh kiện (CẤP NO_TRACK).''),2040);
        THROW 58820,@Msg,1;
    END;
END;';
    EXEC (@def);

    /* ---- vá MES.usp_FVN_ComponentDemand_Reclassify theo điểm neo (mỗi điểm phải xuất hiện đúng 1 lần) ---- */
    SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemand_Reclassify'));
    IF @def IS NULL THROW 64630, N'Không đọc được MES.usp_FVN_ComponentDemand_Reclassify.', 1;
    SET @a = N'WHEN x.TrackingMode = ''NO_TRACK'' THEN ''NO_TRACK_WAREHOUSE''';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64631, N'MES.usp_FVN_ComponentDemand_Reclassify: điểm neo #1 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'WHEN x.TrackingMode = ''NO_TRACK'' OR EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandExpansion nt
                  WHERE nt.ComponentDemandId = d.ComponentDemandId AND nt.ComponentPartNo = d.ComponentPartNo
                    AND nt.Disposition = ''NO_TRACK_LEAF'') THEN ''NO_TRACK_WAREHOUSE'''));
    SET @p = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64632, N'Không nhận diện được header MES.usp_FVN_ComponentDemand_Reclassify.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_ListNoTrackTree', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_ListNoTrackTree;
    SET @def = N'CREATE PROCEDURE MES.usp_FVN_WhVoucher_ListNoTrackTree
    @SiteCode nvarchar(30), @FromDate date = NULL, @ToDate date = NULL
AS
BEGIN
    /* 451: cây yêu cầu NO_TRACK cho kho PART: thành phẩm -> BTP NO_TRACK -> ... -> linh kiện cần xuất. Chỉ đọc. */
    SET NOCOUNT ON;
    ;WITH D AS
    (
        SELECT dh.ComponentDemandId, pl.ProductionPlanLineId, p.PlanNo, ISNULL(pl.ProductionDate, p.PlanDate) AS ProductionDate,
               pl.ProductionLineCode, pl.ProductPartNo, pl.PlannedQty
        FROM MES.FVN_ComponentDemandHeader dh
        JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId = dh.ProductionPlanLineId
        JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId = pl.ProductionPlanId AND p.Status NOT IN (''CANCELLED'',''CLOSED'')
        WHERE dh.SiteCode = @SiteCode AND dh.Status IN (''OPEN'',''PARTIAL'')
          AND (@FromDate IS NULL OR ISNULL(pl.ProductionDate, p.PlanDate) >= @FromDate)
          AND (@ToDate IS NULL OR ISNULL(pl.ProductionDate, p.PlanDate) <= @ToDate)
          AND EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandLine dl
                      JOIN MES.FVN_ComponentDemandExpansion x ON x.ComponentDemandId = dl.ComponentDemandId
                       AND x.ComponentPartNo = dl.ComponentPartNo AND x.Disposition = ''NO_TRACK_LEAF''
                      WHERE dl.ComponentDemandId = dh.ComponentDemandId AND dl.NetRequiredQty - dl.IssuedQty > 0)
    ),
    T AS
    (
        SELECT x.ComponentDemandId, x.NodeNo,
               CASE WHEN x.Disposition IN (''NO_TRACK_LEAF'',''NO_TRACK_EXPLODED'') THEN x.NodeNo END AS NtRootNodeNo,
               0 AS Depth,
               CONVERT(nvarchar(4000), RIGHT(N''000000'' + CONVERT(nvarchar(10), x.NodeNo), 6)) AS SortKey
        FROM MES.FVN_ComponentDemandExpansion x JOIN D ON D.ComponentDemandId = x.ComponentDemandId
        WHERE x.ParentNodeNo IS NULL
        UNION ALL
        SELECT c.ComponentDemandId, c.NodeNo,
               CASE WHEN t.NtRootNodeNo IS NOT NULL THEN t.NtRootNodeNo
                    WHEN c.Disposition IN (''NO_TRACK_LEAF'',''NO_TRACK_EXPLODED'') THEN c.NodeNo END,
               CASE WHEN t.NtRootNodeNo IS NOT NULL THEN t.Depth + 1 ELSE 0 END,
               CONVERT(nvarchar(4000), t.SortKey + N''.'' + RIGHT(N''000000'' + CONVERT(nvarchar(10), c.NodeNo), 6))
        FROM T t
        JOIN MES.FVN_ComponentDemandExpansion c ON c.ComponentDemandId = t.ComponentDemandId AND c.ParentNodeNo = t.NodeNo
    ),
    Rows_ AS
    (
        /* các nhánh NO_TRACK */
        SELECT t.ComponentDemandId, t.NodeNo, t.Depth, t.SortKey, rx.ComponentPartNo AS NoTrackRootPartNo, rx.RequiredQty AS NoTrackRootQty
        FROM T t
        JOIN MES.FVN_ComponentDemandExpansion rx ON rx.ComponentDemandId = t.ComponentDemandId AND rx.NodeNo = t.NtRootNodeNo
        UNION ALL
        /* cùng mã nhưng dùng trực tiếp ngoài cây NO_TRACK: cấp chung một dòng nhu cầu */
        SELECT t.ComponentDemandId, t.NodeNo, 0, t.SortKey, CONVERT(nvarchar(100), N''(dùng trực tiếp)''), x.RequiredQty
        FROM T t
        JOIN MES.FVN_ComponentDemandExpansion x ON x.ComponentDemandId = t.ComponentDemandId AND x.NodeNo = t.NodeNo
        WHERE t.NtRootNodeNo IS NULL AND x.Disposition = ''BUY_LEAF''
          AND EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandExpansion y WHERE y.ComponentDemandId = x.ComponentDemandId
                      AND y.ComponentPartNo = x.ComponentPartNo AND y.Disposition = ''NO_TRACK_LEAF'')
    )
    SELECT D.ProductionPlanLineId, D.PlanNo, D.ProductionDate, D.ProductionLineCode, D.ProductPartNo, D.PlannedQty AS ProductPlannedQty,
           CONCAT(D.PlanNo, N'' · '', D.ProductPartNo, N'' · SL '', FORMAT(D.PlannedQty, ''#,##0.####''),
                  N'' · ngày '', CONVERT(nvarchar(10), D.ProductionDate, 103)) AS UpperRequirement,
           CASE WHEN r.NoTrackRootPartNo = N''(dùng trực tiếp)'' THEN r.NoTrackRootPartNo
                ELSE CONCAT(N''BTP '', r.NoTrackRootPartNo, N'' · cần '', FORMAT(r.NoTrackRootQty, ''#,##0.####'')) END AS NoTrackGroup,
           r.SortKey, x.BomLevel, x.ParentPartNo, x.ComponentPartNo,
           REPLICATE(N''      '', r.Depth) + CASE WHEN r.Depth > 0 THEN N''└ '' ELSE N'''' END + x.ComponentPartNo AS TreeDisplay,
           ip.Description AS PartDescription,
           CASE WHEN x.Disposition = ''NO_TRACK_EXPLODED'' THEN N''BTP không theo dõi (bung tiếp)''
                WHEN x.Disposition = ''MAKE_TRACKED'' THEN N''BTP có theo dõi (cần đủ tồn WIP)''
                WHEN x.Disposition = ''VIRTUAL_EXPLODED'' THEN N''BTP VIRTUAL''
                ELSE N''Linh kiện cấp từ PART'' END AS NodeKind,
           x.QtyPerParent, x.RequiredQty AS NodeQty,
           dl.ComponentDemandLineId,
           CASE WHEN s.IsIssue = 1 THEN dl.RequiredQty END AS LineRequiredQty,
           CASE WHEN s.IsIssue = 1 THEN dl.IssuedQty END AS IssuedQty,
           CASE WHEN s.IsIssue = 1 THEN CASE WHEN dl.NetRequiredQty - dl.IssuedQty > 0 THEN dl.NetRequiredQty - dl.IssuedQty ELSE 0 END END AS OutstandingQty,
           CASE WHEN s.IsIssue = 1 THEN ISNULL(pa.Qty, 0) END AS PartAvailableQty,
           ISNULL(dl.UomCode, ip.UnitMeas) AS UomCode,
           CONVERT(bit, CASE WHEN s.IsIssue = 1 AND dl.NetRequiredQty - dl.IssuedQty > 0 THEN 1 ELSE 0 END) AS CanSelect
    FROM Rows_ r
    JOIN D ON D.ComponentDemandId = r.ComponentDemandId
    JOIN MES.FVN_ComponentDemandExpansion x ON x.ComponentDemandId = r.ComponentDemandId AND x.NodeNo = r.NodeNo
    CROSS APPLY (SELECT CASE WHEN x.Disposition IN (''NO_TRACK_LEAF'',''BUY_LEAF'') THEN 1 ELSE 0 END AS IsIssue) s
    LEFT JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandId = x.ComponentDemandId AND dl.ComponentPartNo = x.ComponentPartNo
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = @SiteCode AND ip.PartNo = x.ComponentPartNo
    OUTER APPLY (SELECT SUM(b.OnHandQty - b.ReservedQty) AS Qty
                 FROM MES.FVN_InventoryBalance b
                 JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo
                      AND la.AreaCount = 1 AND la.AreaCode = ''PART''
                 WHERE b.SiteCode = @SiteCode AND b.PartNo = x.ComponentPartNo AND b.StockState = ''AVAILABLE'') pa
    ORDER BY D.ProductionDate, D.PlanNo, D.ProductionPlanLineId, r.SortKey;
END';
    EXEC (@def);
    IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
        GRANT EXECUTE ON OBJECT::MES.usp_FVN_WhVoucher_ListNoTrackTree TO MES_Operator;

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('451', N'NO_TRACK sub-assembly: keep WIP, explode BOM for warehouse voucher');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '451';
GO
