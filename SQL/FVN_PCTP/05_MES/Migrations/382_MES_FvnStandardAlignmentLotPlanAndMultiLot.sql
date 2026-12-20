/* 382 - Căn chỉnh kế hoạch LOT và cờ nhiều LOT theo chuẩn tem duy nhất (UNIFIED_LABEL_STANDARD §2.2, §4, §7, §11.3).
   1. LotPlan: QR rộng 850 (QR v3), bỏ MergedLotCode/GH-, thêm ResultLabelId; tem đã quét vào kế hoạch đang mở (và tem kết quả LINKED)
      không còn "rảnh" cho kế hoạch khác; Create/RecordScan khóa theo Site+Loại+Mã (sp_getapplock); Cancel được cả LINKED.
   2. Sổ tem theo LOT dựng trên HU/LabelId: MES.vw_FVN_LotLabelLedger (thay vw_FVN_LotTemLedger; 380 xóa view cũ).
   3. Bỏ khái niệm "chế độ nhiều LOT": cờ MULTILOT_HU_MODE luôn ALLOW (ràng buộc khóa), xóa usp_FVN_HandlingUnit_SetMultiLotMode.
      Chính sách trộn LOT do PackagingSpec/khách hàng quyết định, không phải cờ.
   4. Trigger lifecycle còn literal FVN-HU: (300): đổi điều kiện LIKE sang QR v3 (FVN|). Còn literal ngoài mẫu LIKE sau khi thay = dừng.
   Chạy lại được; SQL Server 2016 SP1. CHƯA chạy thử trên SQL Server. Sau 382 chạy lại 380 để xóa phần đã hết bị tham chiếu. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66830,N'Migration 382 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('357','374','376','378'))<>4 THROW 66831,N'Cần migrations 357, 374, 376 và 378 trước 382.',1;
IF OBJECT_ID(N'MES.FVN_LotPlan',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_LotPlanScan',N'U') IS NULL THROW 66832,N'Thiếu bảng LotPlan (357).',1;
GO
IF EXISTS(SELECT 1 FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_LotPlan') AND name=N'ResultQr' AND max_length<>1700)
    ALTER TABLE MES.FVN_LotPlan ALTER COLUMN ResultQr nvarchar(850) NULL;
IF EXISTS(SELECT 1 FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_LotPlanScan') AND name=N'QrPayload' AND max_length<>1700)
    ALTER TABLE MES.FVN_LotPlanScan ALTER COLUMN QrPayload nvarchar(850) NOT NULL;
IF COL_LENGTH(N'MES.FVN_LotPlan',N'ResultLabelId') IS NULL ALTER TABLE MES.FVN_LotPlan ADD ResultLabelId varchar(36) NULL;
GO
IF COL_LENGTH(N'MES.FVN_LotPlan',N'MergedLotCode') IS NOT NULL ALTER TABLE MES.FVN_LotPlan DROP COLUMN MergedLotCode;
GO
ALTER VIEW MES.vw_FVN_LotPlanFreeHu
AS
SELECT CONVERT(varchar(12),'FG') AS Kind,b.SiteCode,b.HandlingUnitId,b.QrPayload,b.PartNo,b.MaterialLotId,b.InternalLotNo AS LotNo,
       b.EffectiveQty AS AvailQty,b.MinCloseQty AS PackQty,
       MES.ufn_FVN_FgLotFifoKey(b.InternalLotNo) AS FifoKey,
       CONVERT(date,h.CreatedAtUtc) AS FifoDate,h.CreatedAtUtc
FROM MES.vw_FVN_FgCartonBalance b JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=b.HandlingUnitId
WHERE b.IsFree=1 AND b.EffectiveQty>0
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlanScan s JOIN MES.FVN_LotPlan p ON p.LotPlanId=s.LotPlanId
                 WHERE s.HandlingUnitId=b.HandlingUnitId AND p.PlanStatus IN('PLANNED','COMPLETE'))
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlan p WHERE p.PlanStatus='LINKED' AND p.ResultQr=b.QrPayload)
UNION ALL
SELECT 'COMPONENT',b.SiteCode,b.HandlingUnitId,b.QrPayload,b.PartNo,b.MaterialLotId,b.LotNo,
       b.PartNotIssuedQty,CONVERT(decimal(19,6),NULL),
       CONVERT(nvarchar(40),CONVERT(char(8),MES.ufn_FVN_ComponentLotFifoDate(b.LotNo,h.CreatedAtUtc),112)+b.LotNo),
       MES.ufn_FVN_ComponentLotFifoDate(b.LotNo,h.CreatedAtUtc),h.CreatedAtUtc
FROM MES.vw_FVN_HandlingUnitWipBalance b JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=b.HandlingUnitId
WHERE b.CartonMaterialState IN('NOT_ISSUED','PART_AVAILABLE') AND b.PartNotIssuedQty>0
  AND h.HandlingUnitStatus NOT IN('OPEN','VOID','SHIPPED','RETIRED')
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlanScan s JOIN MES.FVN_LotPlan p ON p.LotPlanId=s.LotPlanId
                 WHERE s.HandlingUnitId=b.HandlingUnitId AND p.PlanStatus IN('PLANNED','COMPLETE'))
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_LotPlan p WHERE p.PlanStatus='LINKED' AND p.ResultQr=b.QrPayload);
GO
ALTER PROCEDURE MES.usp_FVN_LotPlan_Create
    @SiteCode nvarchar(30), @Kind varchar(12), @PartNo nvarchar(100), @RequiredQty decimal(19,6),
    @DemandSource varchar(24), @DemandRef nvarchar(120)=NULL, @PackQty decimal(19,6)=NULL,
    @ActorCode nvarchar(128), @IdempotencyKey nvarchar(180)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))); SET @PartNo=LTRIM(RTRIM(ISNULL(@PartNo,N'')));
    IF @SiteCode=N'' OR @PartNo=N'' OR ISNULL(@RequiredQty,0)<=0 THROW 65710,N'Thiếu Site / PartNo hoặc SL yêu cầu <= 0.',1;
    IF @Kind NOT IN('COMPONENT','FG') THROW 65711,N'Kind phải là COMPONENT hoặc FG.',1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'') IS NULL THROW 65712,N'Thiếu ActorCode / IdempotencyKey.',1;

    BEGIN TRANSACTION;
    DECLARE @Res nvarchar(255)=N'LOTPLAN|'+@SiteCode+N'|'+@Kind+N'|'+@PartNo,@Rc int;
    EXEC @Rc=sp_getapplock @Resource=@Res,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
    IF @Rc<0 THROW 65731,N'Mã hàng đang được người khác lập kế hoạch, thử lại.',1;
    DECLARE @Existing bigint=(SELECT LotPlanId FROM MES.FVN_LotPlan WHERE IdempotencyKey=@IdempotencyKey);
    IF @Existing IS NULL
    BEGIN
        DECLARE @Lot TABLE(Seq int IDENTITY(1,1) PRIMARY KEY,MaterialLotId bigint,LotNo nvarchar(120),AvailQty decimal(19,6),PlanQty decimal(19,6));
        /* Tồn rảnh gộp theo LOT, trừ phần các kế hoạch khác đang giữ (chưa hủy) để không cấp trùng. */
        INSERT @Lot(MaterialLotId,LotNo,AvailQty,PlanQty)
        SELECT g.MaterialLotId,g.LotNo,g.AvailQty,0
        FROM (SELECT f.MaterialLotId,f.LotNo,MIN(f.FifoKey) AS FifoKey,MIN(f.CreatedAtUtc) AS FirstAt,
                     SUM(f.AvailQty)-ISNULL(MAX(h.HeldQty),0) AS AvailQty
              FROM MES.vw_FVN_LotPlanFreeHu f
              OUTER APPLY (SELECT SUM(l.PlanQty-l.ConfirmedQty) AS HeldQty FROM MES.FVN_LotPlanLine l JOIN MES.FVN_LotPlan p ON p.LotPlanId=l.LotPlanId
                           WHERE l.MaterialLotId=f.MaterialLotId AND p.PlanStatus IN('PLANNED','COMPLETE')) h
              WHERE f.Kind=@Kind AND f.SiteCode=@SiteCode AND f.PartNo=@PartNo
              GROUP BY f.MaterialLotId,f.LotNo) g
        WHERE g.AvailQty>0
        ORDER BY g.FifoKey,g.FirstAt,g.LotNo;

        DECLARE @Left decimal(19,6)=@RequiredQty,@Seq int=1,@Max int=(SELECT COUNT(*) FROM @Lot),@Take decimal(19,6),@Av decimal(19,6);
        WHILE @Seq<=@Max AND @Left>0
        BEGIN
            SELECT @Av=AvailQty FROM @Lot WHERE Seq=@Seq;
            SET @Take=CASE WHEN @Av<@Left THEN @Av ELSE @Left END;
            UPDATE @Lot SET PlanQty=@Take WHERE Seq=@Seq;
            SET @Left-=@Take; SET @Seq+=1;
        END;

        INSERT MES.FVN_LotPlan(SiteCode,Kind,PartNo,DemandSource,DemandRef,RequiredQty,PackQty,PlannedQty,ShortageQty,LotCount,IdempotencyKey,CreatedBy)
        SELECT @SiteCode,@Kind,@PartNo,@DemandSource,@DemandRef,@RequiredQty,@PackQty,@RequiredQty-@Left,@Left,
               (SELECT COUNT(*) FROM @Lot WHERE PlanQty>0),@IdempotencyKey,@ActorCode;
        SET @Existing=SCOPE_IDENTITY();
        INSERT MES.FVN_LotPlanLine(LotPlanId,LineSeq,MaterialLotId,LotNo,PlanQty)
        SELECT @Existing,ROW_NUMBER() OVER(ORDER BY Seq),MaterialLotId,LotNo,PlanQty FROM @Lot WHERE PlanQty>0;
    END;
    COMMIT;

    SELECT p.LotPlanId,p.Kind,p.PartNo,p.RequiredQty,p.PlannedQty,p.ShortageQty,p.LotCount,p.PlanStatus,
           CONVERT(bit,CASE WHEN p.LotCount>1 THEN 1 ELSE 0 END) AS NeedsMerge,p.PackQty,
           l.LineSeq,l.LotNo,l.PlanQty,l.ConfirmedQty
    FROM MES.FVN_LotPlan p LEFT JOIN MES.FVN_LotPlanLine l ON l.LotPlanId=p.LotPlanId
    WHERE p.LotPlanId=@Existing ORDER BY l.LineSeq;
END;
GO
ALTER PROCEDURE MES.usp_FVN_LotPlan_CheckScan @LotPlanId bigint, @QrPayload nvarchar(850)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Site nvarchar(30),@Kind varchar(12),@Part nvarchar(100),@Status varchar(12);
    SELECT @Site=SiteCode,@Kind=Kind,@Part=PartNo,@Status=PlanStatus FROM MES.FVN_LotPlan WHERE LotPlanId=@LotPlanId;
    IF @Site IS NULL THROW 65715,N'Không tìm thấy kế hoạch.',1;
    SET @QrPayload=LTRIM(RTRIM(ISNULL(@QrPayload,N'')));

    DECLARE @Hu bigint,@Lot bigint,@Avail decimal(19,6),@Msg nvarchar(300)=NULL,@Seq int,@Need decimal(19,6),@Decision varchar(12);
    SELECT TOP(1) @Hu=HandlingUnitId,@Lot=MaterialLotId,@Avail=AvailQty FROM MES.vw_FVN_LotPlanFreeHu
    WHERE Kind=@Kind AND SiteCode=@Site AND QrPayload=@QrPayload;

    IF @Status<>'PLANNED' SET @Msg=N'Kế hoạch không còn ở trạng thái PLANNED.';
    ELSE IF @Hu IS NULL SET @Msg=N'Tem không tồn tại, không rảnh (đã dùng/khóa/đã thay thế) hoặc sai loại hàng. Nếu là tem đã RETIRED, quét tem mới thay thế.';
    ELSE IF EXISTS(SELECT 1 FROM MES.FVN_LotPlanScan WHERE LotPlanId=@LotPlanId AND HandlingUnitId=@Hu) SET @Msg=N'Tem đã được quét vào kế hoạch này.';
    ELSE IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId=@Hu AND c.PartNo=@Part) SET @Msg=N'Sai mã hàng.';
    ELSE
    BEGIN
        SELECT TOP(1) @Seq=l.LineSeq,@Need=l.PlanQty-l.ConfirmedQty FROM MES.FVN_LotPlanLine l
        WHERE l.LotPlanId=@LotPlanId AND l.MaterialLotId=@Lot;
        IF @Seq IS NULL SET @Msg=N'LOT của thùng này không nằm trong kế hoạch.';
        ELSE IF @Need<=0 SET @Msg=N'LOT này đã đủ số lượng theo kế hoạch.';
        ELSE IF EXISTS(SELECT 1 FROM MES.FVN_LotPlanLine e WHERE e.LotPlanId=@LotPlanId AND e.LineSeq<@Seq AND e.ConfirmedQty<e.PlanQty)
            SET @Msg=N'Sai thứ tự FIFO: còn LOT cũ hơn trong kế hoạch chưa đủ. Lấy LOT '+(SELECT TOP(1) e.LotNo FROM MES.FVN_LotPlanLine e WHERE e.LotPlanId=@LotPlanId AND e.LineSeq<@Seq AND e.ConfirmedQty<e.PlanQty ORDER BY e.LineSeq)+N' trước.';
    END;

    IF @Msg IS NOT NULL SET @Decision='REJECT';
    ELSE IF @Avail<=@Need SET @Decision='OK';
    ELSE SET @Decision='NEED_SPLIT';   /* QUY TẮC CHẶT: thùng lớn hơn phần cần => tách, phần dư in tem mới */

    SELECT @Decision AS Decision,@Msg AS Reason,@Hu AS HandlingUnitId,@Seq AS LineSeq,@Avail AS AvailQty,@Need AS NeedQty,
           CASE WHEN @Decision='NEED_SPLIT' THEN @Need END AS TakeQty,
           CASE WHEN @Decision='NEED_SPLIT' THEN @Avail-@Need END AS RemainderQty;
END;
GO
ALTER PROCEDURE MES.usp_FVN_LotPlan_RecordScan @LotPlanId bigint, @QrPayload nvarchar(850), @ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @chk TABLE(Decision varchar(12),Reason nvarchar(300),HandlingUnitId bigint,LineSeq int,AvailQty decimal(19,6),NeedQty decimal(19,6),TakeQty decimal(19,6),RemainderQty decimal(19,6));
    BEGIN TRANSACTION;
    DECLARE @Res nvarchar(255),@Rc int;
    SELECT @Res=N'LOTPLAN|'+SiteCode+N'|'+Kind+N'|'+PartNo FROM MES.FVN_LotPlan WHERE LotPlanId=@LotPlanId;
    IF @Res IS NULL THROW 65715,N'Không tìm thấy kế hoạch.',1;
    EXEC @Rc=sp_getapplock @Resource=@Res,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
    IF @Rc<0 THROW 65731,N'Mã hàng đang được người khác thao tác, thử lại.',1;
    INSERT @chk EXEC MES.usp_FVN_LotPlan_CheckScan @LotPlanId=@LotPlanId,@QrPayload=@QrPayload;
    DECLARE @d varchar(12),@r nvarchar(300),@hu bigint,@seq int,@q decimal(19,6);
    SELECT @d=Decision,@r=Reason,@hu=HandlingUnitId,@seq=LineSeq,@q=AvailQty FROM @chk;
    IF @d='NEED_SPLIT' THROW 65716,N'Thùng lớn hơn phần cần: phải tách (phần dư in tem mới) rồi quét tem mới.',1;
    IF @d<>'OK' THROW 65717,@r,1;
    INSERT MES.FVN_LotPlanScan(LotPlanId,LineSeq,HandlingUnitId,QrPayload,Quantity,ScannedBy) VALUES(@LotPlanId,@seq,@hu,LTRIM(RTRIM(@QrPayload)),@q,@ActorCode);
    UPDATE MES.FVN_LotPlanLine SET ConfirmedQty=ConfirmedQty+@q WHERE LotPlanId=@LotPlanId AND LineSeq=@seq;
    COMMIT;
    SELECT @LotPlanId AS LotPlanId,@seq AS LineSeq,@q AS Quantity,
           (SELECT COUNT(*) FROM MES.FVN_LotPlanLine WHERE LotPlanId=@LotPlanId AND ConfirmedQty<PlanQty) AS LinesStillOpen;
END;
GO
ALTER PROCEDURE MES.usp_FVN_LotPlan_Cancel @LotPlanId bigint
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE MES.FVN_LotPlan SET PlanStatus='CANCELLED',ClosedAtUtc=SYSUTCDATETIME() WHERE LotPlanId=@LotPlanId AND PlanStatus IN('PLANNED','COMPLETE','LINKED');   /* hủy LINKED = nhả giữ tem kết quả */
    IF @@ROWCOUNT<>1 THROW 65723,N'Không hủy được: kế hoạch đã hủy hoặc không tồn tại.',1;
END;
GO
ALTER PROCEDURE MES.usp_FVN_LotPlan_Link @LotPlanId bigint, @ResultQr nvarchar(850)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Qr nvarchar(850)=LTRIM(RTRIM(@ResultQr)),@Label varchar(36);
    SELECT @Label=h.LabelId FROM MES.FVN_HandlingUnit h WHERE h.QrPayload=@Qr;
    IF @Label IS NULL THROW 65724,N'QR kết quả không phải HU đã phát hành (cần LabelId).',1;
    UPDATE MES.FVN_LotPlan SET PlanStatus='LINKED',ResultQr=@Qr,ResultLabelId=@Label,ClosedAtUtc=SYSUTCDATETIME()
    WHERE LotPlanId=@LotPlanId AND PlanStatus='COMPLETE';
    IF @@ROWCOUNT<>1 THROW 65722,N'Chỉ gắn kết quả cho kế hoạch đã COMPLETE.',1;
    SELECT LotPlanId,PlanStatus,ResultQr,ResultLabelId FROM MES.FVN_LotPlan WHERE LotPlanId=@LotPlanId;
END;
GO
IF OBJECT_ID(N'MES.vw_FVN_LotLabelLedger',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_LotLabelLedger;
GO
CREATE VIEW MES.vw_FVN_LotLabelLedger
AS
SELECT ml.SiteCode,ml.PartNo,ml.MaterialLotId,ml.LotNo,
       COUNT(DISTINCT c.HandlingUnitId) AS LabelsIssued,
       COUNT(DISTINCT CASE WHEN lc.LifecycleState IN('AWAITING_RECEIPT','IN_STOCK','RESERVED','HOLD') THEN c.HandlingUnitId END) AS ActiveLabels,
       COUNT(DISTINCT CASE WHEN lc.LifecycleState='RETIRED' THEN c.HandlingUnitId END) AS RetiredLabels,
       COUNT(DISTINCT CASE WHEN lc.LifecycleState='VOID' THEN c.HandlingUnitId END) AS VoidLabels,
       COUNT(DISTINCT CASE WHEN lc.LifecycleState IN('SHIPPED','CONSUMED') THEN c.HandlingUnitId END) AS UsedLabels,
       ISNULL(SUM(CASE WHEN lc.LifecycleState IN('AWAITING_RECEIPT','IN_STOCK','RESERVED','HOLD') THEN c.PackedQty END),0) AS ActiveLabelQty,
       ISNULL((SELECT SUM(l.PlanQty-l.ConfirmedQty) FROM MES.FVN_LotPlanLine l JOIN MES.FVN_LotPlan p ON p.LotPlanId=l.LotPlanId
               WHERE l.MaterialLotId=ml.MaterialLotId AND p.PlanStatus IN('PLANNED','COMPLETE')),0) AS HeldInPlanQty
FROM MES.FVN_MaterialLot ml
JOIN MES.FVN_HandlingUnitContent c ON c.MaterialLotId=ml.MaterialLotId
JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=c.HandlingUnitId
GROUP BY ml.SiteCode,ml.PartNo,ml.MaterialLotId,ml.LotNo;
GO
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL GRANT SELECT ON OBJECT::MES.vw_FVN_LotLabelLedger TO MES_Operator;
GO
IF OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag',N'U') IS NOT NULL
BEGIN
    IF OBJECT_ID(N'MES.tr_FVN_HuFeatureFlag_LegacyModeLocked',N'TR') IS NOT NULL DISABLE TRIGGER MES.tr_FVN_HuFeatureFlag_LegacyModeLocked ON MES.FVN_HandlingUnitFeatureFlag;
    UPDATE MES.FVN_HandlingUnitFeatureFlag SET FlagValue='ALLOW' WHERE FlagCode='MULTILOT_HU_MODE' AND FlagValue<>'ALLOW';
    IF OBJECT_ID(N'MES.tr_FVN_HuFeatureFlag_LegacyModeLocked',N'TR') IS NOT NULL ENABLE TRIGGER MES.tr_FVN_HuFeatureFlag_LegacyModeLocked ON MES.FVN_HandlingUnitFeatureFlag;
    IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_HUFeatureFlag_MultiLotAlways')
        ALTER TABLE MES.FVN_HandlingUnitFeatureFlag WITH CHECK ADD CONSTRAINT CK_FVN_HUFeatureFlag_MultiLotAlways CHECK(FlagCode<>'MULTILOT_HU_MODE' OR FlagValue='ALLOW');
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_SetMultiLotMode',N'P') IS NOT NULL
BEGIN
    IF OBJECT_ID(N'MES.FVN_Purge379Backup',N'U') IS NOT NULL
        INSERT MES.FVN_Purge379Backup(ObjectName,ObjectKind,DefinitionBefore)
        SELECT N'MES.usp_FVN_HandlingUnit_SetMultiLotMode',N'proc',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnit_SetMultiLotMode',N'P'));
    DROP PROCEDURE MES.usp_FVN_HandlingUnit_SetMultiLotMode;
END;
GO
DECLARE @Name nvarchar(300),@Def nvarchar(max),@Sql nvarchar(max),@Patched int=0;
DECLARE tc CURSOR LOCAL FAST_FORWARD FOR
    SELECT OBJECT_SCHEMA_NAME(o.object_id)+N'.'+o.name,m.definition
    FROM sys.triggers o JOIN sys.sql_modules m ON m.object_id=o.object_id
    WHERE o.is_ms_shipped=0 AND CHARINDEX(N'FVN-HU:',m.definition)>0;
OPEN tc; FETCH NEXT FROM tc INTO @Name,@Def;
WHILE @@FETCH_STATUS=0
BEGIN
    IF OBJECT_ID(N'MES.FVN_Purge379Backup',N'U') IS NOT NULL
        INSERT MES.FVN_Purge379Backup(ObjectName,ObjectKind,DefinitionBefore) VALUES(@Name,N'trigger',@Def);
    SET @Sql=REPLACE(@Def,N'LIKE N''FVN-HU:%''',N'LIKE N''FVN|%''');
    IF CHARINDEX(N'FVN-HU:',@Sql)>0 THROW 66833,N'Trigger còn literal FVN-HU: ngoài mẫu LIKE; cần viết lại thủ công.',1;
    SET @Sql=STUFF(@Sql,CHARINDEX(N'CREATE',@Sql),6,N'ALTER');
    EXEC sys.sp_executesql @Sql;
    SET @Patched+=1;
    FETCH NEXT FROM tc INTO @Name,@Def;
END;
CLOSE tc; DEALLOCATE tc;
SELECT @Patched AS TriggersPatched;
GO
IF OBJECT_ID(N'MES.vw_FVN_LotLabelLedger',N'V') IS NOT NULL AND NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='382')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('382',N'FVN standard alignment: LotPlan v3 QR + hold + label ledger, remove multi-lot mode flag, lifecycle triggers v3');
GO
