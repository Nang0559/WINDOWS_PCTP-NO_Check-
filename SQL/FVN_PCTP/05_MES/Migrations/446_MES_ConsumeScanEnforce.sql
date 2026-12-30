/* 446: SQL chặn hoàn thành công đoạn khi chưa bắn đủ linh kiện (policy 444), trừ khi có bypass đã ghi.
   Quy tắc giống UI: bỏ backflush; dòng đúng OperationNo; dòng chưa gán / ngoài routing kiểm ở công đoạn cuối.
   Vá trên định nghĩa đang chạy (giữ vá 442, 445), có backup. Test trên FVN_PCTP_QA trước. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') OR OBJECT_ID(N'MES.FVN_ConsumeBypassLog',N'U') IS NULL
 THROW 64969,'Sai database hoac chua chay 444.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_ConsumeScan_Assert',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_ConsumeScan_Assert AS RETURN;');
GO
ALTER PROCEDURE MES.usp_FVN_ConsumeScan_Assert @ProductionLotId bigint,@OperationNo nvarchar(40),@InputQty decimal(19,6) AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @OrderId bigint,@Site nvarchar(30),@Part nvarchar(100),@Planned decimal(19,6),@Routing bigint,@LotId bigint,@Final bit;
 SELECT @OrderId=o.ProductionOrderId,@Site=o.SiteCode,@Part=o.ProductPartNo,@Planned=o.PlannedQty,@Routing=o.RoutingId,@LotId=l.MaterialLotId
 FROM MES.FVN_ProductionLot l JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
 WHERE l.ProductionLotId=@ProductionLotId;
 IF @OrderId IS NULL THROW 64975,N'Không xác định được LOT để kiểm tiêu hao.',1;

 IF ISNULL((SELECT TOP(1) RequireScan FROM MES.FVN_ConsumeScanPolicy
    WHERE SiteCode=@Site AND (PartNo=@Part OR PartNo IS NULL)
    ORDER BY CASE WHEN PartNo IS NULL THEN 1 ELSE 0 END),1)=0 RETURN;

 SELECT @Final=IsFinalOutput FROM MES.FVN_ProductionRoutingStep WHERE RoutingId=@Routing AND OperationNo=@OperationNo AND IsActive=1;

 DECLARE @Short TABLE(PartNo nvarchar(100),Missing decimal(19,6));
 INSERT @Short
 SELECT m.ComponentPartNo,n.Need-d.Done
 FROM MES.FVN_ProductionOrderMaterial m
 CROSS APPLY(SELECT CONVERT(decimal(19,6),ROUND(CONVERT(float,m.RequiredQty)*CONVERT(float,@InputQty)/NULLIF(CONVERT(float,@Planned),0),6)) Need) n
 CROSS APPLY(SELECT ISNULL(SUM(g.ConsumedQty),0) Done
   FROM MES.FVN_MaterialExecutionEvent e
   JOIN MES.FVN_FinishedLotGenealogy g ON g.MaterialExecutionEventId=e.MaterialExecutionEventId
   WHERE e.ProductionOrderMaterialId=m.ProductionOrderMaterialId AND e.EventType='CONSUME' AND g.FinishedLotId=@LotId) d
 WHERE m.ProductionOrderId=@OrderId AND m.IsBackflush=0 AND d.Done<n.Need
  AND (LTRIM(RTRIM(m.OperationNo))=LTRIM(RTRIM(@OperationNo))
    OR (@Final=1 AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionRoutingStep s
         WHERE s.RoutingId=@Routing AND s.IsActive=1 AND s.OperationNo=LTRIM(RTRIM(m.OperationNo)))));

 IF NOT EXISTS(SELECT 1 FROM @Short) RETURN;
 IF EXISTS(SELECT 1 FROM MES.FVN_ConsumeBypassLog
   WHERE ProductionLotId=@ProductionLotId AND LTRIM(RTRIM(OperationNo))=LTRIM(RTRIM(@OperationNo))
     AND InputQty=@InputQty AND CreatedAtUtc>=DATEADD(minute,-10,SYSUTCDATETIME())) RETURN;

 DECLARE @Msg nvarchar(2048)=LEFT(N'Chưa bắn đủ linh kiện: '+STUFF((SELECT TOP(10) N'; '+PartNo+N' thiếu '+CONVERT(nvarchar(30),Missing)
   FROM @Short ORDER BY PartNo FOR XML PATH(''),TYPE).value('.','nvarchar(max)'),1,2,N''),2048);
 THROW 64976,@Msg,1;
END;
GO
SET NOCOUNT ON; SET XACT_ABORT ON;
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 64970,'Sai database.',1;
IF @@TRANCOUNT<>0 THROW 64971,'Session dang co transaction mo.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='445' AND MigrationName=N'Require started order') THROW 64972,'Can migration 445 truoc.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='446' AND MigrationName<>N'ConsumeScan enforce') THROW 64973,'So 446 da duoc dung.',1;
BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Name sysname=N'MES.usp_FVN_ProductionOperation_Complete',@Anchor nvarchar(100)=N'SELECT @NextStepId=RoutingStepId',@Def nvarchar(max),@i int;
 SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Name));
 IF @Def IS NULL THROW 64974,'Khong doc duoc SP.',1;
 IF CHARINDEX(N'/*M446*/',@Def)=0
 BEGIN
  IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Anchor,N'')))<>DATALENGTH(@Anchor) THROW 64977,'Anchor khong khop. Khong sua gi.',1;
  IF OBJECT_ID(N'MES.FVN_ModuleBackup_446',N'U') IS NULL
   CREATE TABLE MES.FVN_ModuleBackup_446(ObjectName sysname NOT NULL PRIMARY KEY,OriginalDefinition nvarchar(max) NOT NULL);
  DELETE MES.FVN_ModuleBackup_446 WHERE ObjectName=@Name;
  INSERT MES.FVN_ModuleBackup_446 VALUES(@Name,@Def);
  SET @Def=REPLACE(@Def,@Anchor,N'EXEC /*M446*/ MES.usp_FVN_ConsumeScan_Assert @ProductionLotId,@OperationNo,@InputQty;
   '+@Anchor);
  IF CHARINDEX(N'CREATE OR ALTER',@Def)=0
  BEGIN
   SET @i=CHARINDEX(N'CREATE',@Def);
   WHILE @i>0 AND LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@Def,@i+6,30),NCHAR(13),N' '),NCHAR(10),N' '),NCHAR(9),N' ')) NOT LIKE N'PROC%'
    SET @i=CHARINDEX(N'CREATE',@Def,@i+6);
   IF @i=0 THROW 64978,'Khong tim thay header.',1;
   SET @Def=STUFF(@Def,@i,6,N'ALTER');
  END;
  EXEC sys.sp_executesql @Def;
 END;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='446')
  INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('446',N'ConsumeScan enforce');
 COMMIT;
 PRINT 'OK';
END TRY
BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH;
