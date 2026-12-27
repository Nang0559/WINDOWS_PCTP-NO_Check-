/* 410 - CORQ: xuất nhiều dòng trong một transaction, trừ HU, chặn lệch UOM (không tự quy đổi). Chưa chạy thử. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68410,N'Migration 410 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='408')
    THROW 68411,N'Cần migration 408 trước 410.',1;
BEGIN TRY
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.FVN_CustomerOrderPartHuIssue',N'U') IS NULL
    CREATE TABLE MES.FVN_CustomerOrderPartHuIssue
    (IssueLineId bigint NOT NULL PRIMARY KEY
        REFERENCES MES.FVN_CustomerOrderPartRequestIssueLine(IssueLineId),
     HandlingUnitId bigint NOT NULL REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
     MaterialLotId bigint NOT NULL,
     INDEX IX_FVN_CORQHuIssue_HU(HandlingUnitId,MaterialLotId));

/* Còn lại của HU = đóng gói - đã sang WIP - đã xuất CORQ (trừ phần trả về PART). */
IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitCorqRemaining',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_HandlingUnitCorqRemaining AS SELECT 1 AS Stub;');
EXEC(N'ALTER VIEW MES.vw_FVN_HandlingUnitCorqRemaining AS
SELECT c.HandlingUnitId,c.MaterialLotId,
       CASE WHEN c.MinUom=c.MaxUom THEN c.MinUom END AS Uom,
       CONVERT(decimal(19,6),c.PackedQty-ISNULL(w.Qty,0)-ISNULL(q.Qty,0)) AS RemainingQty
FROM (SELECT HandlingUnitId,MaterialLotId,MIN(Uom) MinUom,MAX(Uom) MaxUom,SUM(PackedQty) PackedQty
      FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId,MaterialLotId) c
OUTER APPLY (SELECT SUM(e.Quantity) Qty FROM MES.FVN_HandlingUnitMaterialEvent e
  WHERE e.HandlingUnitId=c.HandlingUnitId AND e.MaterialLotId=c.MaterialLotId
    AND e.EventType IN(''ISSUE_TO_WIP'',''OPENING_WIP'')) w
OUTER APPLY (SELECT SUM(l.Quantity-l.ReturnedQty) Qty FROM MES.FVN_CustomerOrderPartHuIssue i
  JOIN MES.FVN_CustomerOrderPartRequestIssueLine l ON l.IssueLineId=i.IssueLineId
  WHERE i.HandlingUnitId=c.HandlingUnitId AND i.MaterialLotId=c.MaterialLotId) q;');

/* Luồng cấp WIP không được lấy lại phần CORQ đã xuất. */
IF OBJECT_ID(N'MES.tr_FVN_HUMaterialEvent_CorqGuard',N'TR') IS NULL EXEC(N'CREATE TRIGGER MES.tr_FVN_HUMaterialEvent_CorqGuard ON MES.FVN_HandlingUnitMaterialEvent AFTER INSERT AS RETURN;');
EXEC(N'ALTER TRIGGER MES.tr_FVN_HUMaterialEvent_CorqGuard
ON MES.FVN_HandlingUnitMaterialEvent AFTER INSERT AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM inserted e
   JOIN MES.FVN_CustomerOrderPartHuIssue i ON i.HandlingUnitId=e.HandlingUnitId AND i.MaterialLotId=e.MaterialLotId
   JOIN MES.vw_FVN_HandlingUnitCorqRemaining r ON r.HandlingUnitId=e.HandlingUnitId AND r.MaterialLotId=e.MaterialLotId
   WHERE e.EventType IN(''ISSUE_TO_WIP'',''OPENING_WIP'') AND r.RemainingQty<0)
  THROW 68412,N''HU không đủ số lượng: một phần đã xuất theo CORQ.'',1;
END;');

IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_IssueBatch',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartRequest_IssueBatch AS RETURN 0;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartRequest_IssueBatch
 @RequestId bigint,@LinesJson nvarchar(max),@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 DECLARE @L TABLE(Ord int PRIMARY KEY,MaterialLotId bigint,FromSlotId int,Quantity decimal(19,6),
                  IdempotencyKey nvarchar(180),HandlingUnitId bigint NULL);
 INSERT @L SELECT CONVERT(int,j.[key])+1,v.MaterialLotId,v.FromSlotId,v.Quantity,v.IdempotencyKey,v.HandlingUnitId
 FROM OPENJSON(@LinesJson) j CROSS APPLY OPENJSON(j.value) WITH
  (MaterialLotId bigint,FromSlotId int,Quantity decimal(19,6),IdempotencyKey nvarchar(180),HandlingUnitId bigint) v;
 IF NOT EXISTS(SELECT 1 FROM @L) THROW 68413,N''Không có dòng xuất.'',1;

 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @Site nvarchar(30),@PartUom nvarchar(40),@i int=1,@n int=(SELECT COUNT(*) FROM @L),
          @Lot bigint,@Slot int,@Qty decimal(19,6),@Key nvarchar(180),@Hu bigint,@Line bigint;
  SELECT @Site=r.SiteCode,@PartUom=p.UnitMeas
  FROM MES.FVN_CustomerOrderPartRequest r WITH(UPDLOCK,HOLDLOCK)
  LEFT JOIN IFS.FVN_InventoryPart p ON p.SiteCode=r.SiteCode AND p.PartNo=r.PartNo
  WHERE r.RequestId=@RequestId;
  IF @Site IS NULL THROW 68414,N''Không tìm thấy CORQ request.'',1;

  WHILE @i<=@n
  BEGIN
   SELECT @Lot=MaterialLotId,@Slot=FromSlotId,@Qty=Quantity,@Key=IdempotencyKey,@Hu=HandlingUnitId FROM @L WHERE Ord=@i;
   IF @Hu IS NOT NULL AND NOT EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartRequestIssueLine WHERE IdempotencyKey=@Key)
   BEGIN
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK)
       WHERE HandlingUnitId=@Hu AND SiteCode=@Site AND HandlingUnitStatus=''SEALED'')
      THROW 68415,N''HU không còn SEALED tại Site của request.'',1;
    IF NOT EXISTS(SELECT 1 FROM MES.vw_FVN_HandlingUnitCorqRemaining
       WHERE HandlingUnitId=@Hu AND MaterialLotId=@Lot AND UPPER(LTRIM(RTRIM(Uom)))=UPPER(LTRIM(RTRIM(@PartUom))))
      THROW 68416,N''UOM của HU khác UOM tồn kho IFS; chưa hỗ trợ quy đổi.'',1;
    IF NOT EXISTS(SELECT 1 FROM MES.vw_FVN_HandlingUnitCorqRemaining
       WHERE HandlingUnitId=@Hu AND MaterialLotId=@Lot AND RemainingQty>=@Qty)
      THROW 68417,N''HU không còn đủ số lượng để xuất.'',1;
   END;

   EXEC MES.usp_FVN_CustomerOrderPartRequest_Issue @RequestId,@Lot,@Slot,@Qty,@Key,@ActorCode;

   IF @Hu IS NOT NULL
   BEGIN
    SELECT @Line=IssueLineId FROM MES.FVN_CustomerOrderPartRequestIssueLine WHERE IdempotencyKey=@Key;
    INSERT MES.FVN_CustomerOrderPartHuIssue(IssueLineId,HandlingUnitId,MaterialLotId)
    SELECT @Line,@Hu,@Lot
    WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartHuIssue WHERE IssueLineId=@Line);
   END;
   SET @i+=1;
  END;
  COMMIT;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK;
  THROW;
 END CATCH
END;');

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_CustomerOrderPartRequest_IssueBatch TO MES_Operator;
    GRANT SELECT ON OBJECT::MES.vw_FVN_HandlingUnitCorqRemaining TO MES_Operator;
END;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='410')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('410',N'CORQ atomic batch issue with HU deduction');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
