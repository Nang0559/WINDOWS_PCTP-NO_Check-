/* 358 - Vá 357 và đối soát tồn LOT <-> tem.
   1. Tem đã quét vào một kế hoạch đang mở (và tem kết quả của kế hoạch LINKED) không còn "rảnh" cho kế hoạch khác.
   2. Create / RecordScan khóa theo Site+Loại+Mã (sp_getapplock) để 2 người không được cấp trùng.
   3. MES.vw_FVN_LotStockVsTem: SỔ TỒN CHUẨN = MES.FVN_InventoryBalance theo MaterialLotId; so với SL còn lại trên tem.
      Chỉ cảnh báo, không chặn nghiệp vụ. LINH KIỆN: tồn khu PART. FG: tổng tồn của LOT (cần đối chiếu trên dữ liệu thật).
   SQL Server 2016 RTM. CHƯA chạy thử trên SQL Server. Rollback: chạy lại phần ALTER tương ứng của 357. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65730,N'Migration 358 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='357') THROW 65732,N'Cần migration 357.',1;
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
ALTER PROCEDURE MES.usp_FVN_LotPlan_RecordScan @LotPlanId bigint, @QrPayload nvarchar(120), @ActorCode nvarchar(128)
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
IF OBJECT_ID(N'MES.vw_FVN_LotStockVsTem',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_LotStockVsTem;
GO
CREATE VIEW MES.vw_FVN_LotStockVsTem
AS
WITH Tem AS
(
    SELECT 'COMPONENT' AS Kind,b.SiteCode,b.PartNo,b.MaterialLotId,b.HandlingUnitId,b.PartNotIssuedQty AS Qty
    FROM MES.vw_FVN_HandlingUnitWipBalance b
    WHERE b.PartNotIssuedQty>0 AND b.HandlingUnitStatus NOT IN('OPEN','VOID','SHIPPED','RETIRED')
      AND EXISTS(SELECT 1 FROM MES.FVN_ComponentLot c WHERE c.MaterialLotId=b.MaterialLotId)
    UNION ALL
    SELECT 'FG',b.SiteCode,b.PartNo,b.MaterialLotId,b.HandlingUnitId,b.EffectiveQty
    FROM MES.vw_FVN_FgCartonBalance b JOIN MES.FVN_MaterialLot m ON m.MaterialLotId=b.MaterialLotId AND m.LotType='FG'
    WHERE b.EffectiveQty>0 AND b.HandlingUnitStatus NOT IN('OPEN','VOID','SHIPPED','RETIRED')
),
TemByLot AS
(
    -- Gom sẵn tem chờ in quá 24h rồi LEFT JOIN: SQL Server không cho SUM() bọc EXISTS (lỗi 130).
    SELECT t.Kind,t.SiteCode,t.PartNo,t.MaterialLotId,COUNT(*) AS ActiveTem,SUM(t.Qty) AS TemQty,
           SUM(CASE WHEN o.HandlingUnitId IS NULL THEN 0 ELSE 1 END) AS PrintOverdueTem
    FROM Tem t
    LEFT JOIN (SELECT DISTINCT p.HandlingUnitId FROM MES.FVN_HandlingUnitLabelPrint p
               WHERE p.PrintStatus='REQUESTED' AND p.RequestedAtUtc<DATEADD(HOUR,-24,SYSUTCDATETIME())) o
           ON o.HandlingUnitId=t.HandlingUnitId
    GROUP BY t.Kind,t.SiteCode,t.PartNo,t.MaterialLotId
),
Stock AS
(
    SELECT 'COMPONENT' AS Kind,b.SiteCode,b.PartNo,b.MaterialLotId,SUM(b.OnHandQty) AS StockQty
    FROM MES.FVN_InventoryBalance b
    JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=b.SiteCode AND la.LocationNo=b.LocationNo AND la.AreaCount=1 AND la.AreaCode='PART'
    WHERE EXISTS(SELECT 1 FROM MES.FVN_ComponentLot c WHERE c.MaterialLotId=b.MaterialLotId)
    GROUP BY b.SiteCode,b.PartNo,b.MaterialLotId
    UNION ALL
    SELECT 'FG',b.SiteCode,b.PartNo,b.MaterialLotId,SUM(b.OnHandQty)
    FROM MES.FVN_InventoryBalance b JOIN MES.FVN_MaterialLot m ON m.MaterialLotId=b.MaterialLotId AND m.LotType='FG'
    GROUP BY b.SiteCode,b.PartNo,b.MaterialLotId
)
SELECT k.Kind,k.SiteCode,k.PartNo,m.LotNo,
       ISNULL(s.StockQty,0) AS StockQty,ISNULL(t.TemQty,0) AS TemQty,
       ISNULL(s.StockQty,0)-ISNULL(t.TemQty,0) AS DiffQty,        -- >0: hàng chưa có tem; <0: tem vượt tồn
       ISNULL(t.ActiveTem,0) AS ActiveTem,ISNULL(t.PrintOverdueTem,0) AS PrintOverdueTem
FROM (SELECT Kind,SiteCode,PartNo,MaterialLotId FROM Stock UNION SELECT Kind,SiteCode,PartNo,MaterialLotId FROM TemByLot) k
JOIN MES.FVN_MaterialLot m ON m.MaterialLotId=k.MaterialLotId
LEFT JOIN Stock s ON s.Kind=k.Kind AND s.SiteCode=k.SiteCode AND s.PartNo=k.PartNo AND s.MaterialLotId=k.MaterialLotId
LEFT JOIN TemByLot t ON t.Kind=k.Kind AND t.SiteCode=k.SiteCode AND t.PartNo=k.PartNo AND t.MaterialLotId=k.MaterialLotId;
GO
IF OBJECT_ID(N'MES.vw_FVN_LotStockVsTem',N'V') IS NOT NULL AND DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT SELECT ON OBJECT::MES.vw_FVN_LotStockVsTem TO MES_Operator;
GO
IF OBJECT_ID(N'MES.vw_FVN_LotStockVsTem',N'V') IS NOT NULL
   AND NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='358')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('358',N'LotPlan tem hold + applock, LOT stock vs tem reconciliation');
GO
