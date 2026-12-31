/* 454: Cho tiêu hao phần dư của thùng linh kiện ở 30-WIP cho lệnh khác (có xác nhận + vết).
   Không sửa/xóa dữ liệu cũ. Chạy lại được. SQL 2016. Chạy bằng sqlcmd -b -f 65001. Test trên QA trước.
   Nếu định nghĩa đang chạy không khớp giả định, script DỪNG và không đổi gì. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 65300,N'Sai database.',1;
IF @@TRANCOUNT<>0 THROW 65301,N'Session đang có transaction mở.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='454' AND MigrationName<>N'CrossOrder remnant consume')
 THROW 65302,N'Số 454 đã được dùng.',1;
IF COL_LENGTH(N'MES.FVN_ComponentRequest',N'ProductionPlanLineId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentRequestLine',N'ComponentRequestId') IS NULL
 OR COL_LENGTH(N'MES.FVN_HandlingUnitMaterialEvent',N'ComponentRequestLineId') IS NULL
 THROW 65303,N'Cấu trúc bảng yêu cầu cấp không khớp giả định. Không sửa gì.',1;

BEGIN TRY
BEGIN TRANSACTION;

IF OBJECT_ID(N'MES.FVN_CrossOrderConsumeConfirm',N'U') IS NULL
 CREATE TABLE MES.FVN_CrossOrderConsumeConfirm(
  ConfirmId bigint IDENTITY PRIMARY KEY, HandlingUnitId bigint NOT NULL, ProductionLotId bigint NOT NULL,
  OriginPlanLines nvarchar(400) NULL, RemainingQtyAtConfirm decimal(19,6) NOT NULL,
  ConfirmedBy nvarchar(128) NOT NULL, CreatedAtUtc datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME());

/* Chỉ đọc: thùng này có đang dùng chéo dòng kế hoạch so với lệnh của LOT không. */
IF OBJECT_ID(N'MES.usp_FVN_CrossOrderConsume_Check',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CrossOrderConsume_Check AS RETURN;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_CrossOrderConsume_Check @HandlingUnitQrPayload nvarchar(850),@ProductionLotId bigint AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Hu bigint,@Line bigint;
 SELECT @Line=o.ProductionPlanLineId FROM MES.FVN_ProductionLot l
  JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId WHERE l.ProductionLotId=@ProductionLotId;
 SELECT @Hu=h.HandlingUnitId FROM MES.FVN_HandlingUnit h
  JOIN MES.FVN_ProductionLot l ON l.ProductionLotId=@ProductionLotId
  JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId AND o.SiteCode=h.SiteCode
  WHERE h.QrPayload=@HandlingUnitQrPayload;
 IF @Hu IS NULL RETURN;
 DECLARE @Origin TABLE(PlanLineId bigint NULL);
 INSERT @Origin
  SELECT DISTINCT r.ProductionPlanLineId
  FROM MES.FVN_HandlingUnitMaterialEvent e
  LEFT JOIN MES.FVN_ComponentRequestLine rl ON rl.ComponentRequestLineId=e.ComponentRequestLineId
  LEFT JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId=rl.ComponentRequestId
  WHERE e.HandlingUnitId=@Hu AND e.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''OPENING_WIP'');
 SELECT @Hu AS HandlingUnitId,
  CONVERT(bit,CASE WHEN EXISTS(SELECT 1 FROM @Origin WHERE PlanLineId=@Line) THEN 0 ELSE 1 END) AS IsCrossOrder,
  STUFF((SELECT N'',''+CONVERT(nvarchar(20),PlanLineId) FROM @Origin WHERE PlanLineId IS NOT NULL FOR XML PATH('''')),1,1,N'''') AS OriginPlanLines,
  ISNULL((SELECT SUM(WipRemainingQty) FROM MES.vw_FVN_HandlingUnitWipBalance WHERE HandlingUnitId=@Hu),0) AS RemainingQty
 WHERE EXISTS(SELECT 1 FROM @Origin);
END');

IF OBJECT_ID(N'MES.usp_FVN_CrossOrderConsume_Confirm',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CrossOrderConsume_Confirm AS RETURN;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_CrossOrderConsume_Confirm @HandlingUnitQrPayload nvarchar(850),@ProductionLotId bigint,@ActorCode nvarchar(128) AS
BEGIN
 SET NOCOUNT ON;
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'''') IS NULL THROW 65310,N''Thiếu người xác nhận.'',1;
 DECLARE @r TABLE(Hu bigint,IsCross bit,Origin nvarchar(400),Remain decimal(19,6));
 INSERT @r EXEC MES.usp_FVN_CrossOrderConsume_Check @HandlingUnitQrPayload,@ProductionLotId;
 INSERT MES.FVN_CrossOrderConsumeConfirm(HandlingUnitId,ProductionLotId,OriginPlanLines,RemainingQtyAtConfirm,ConfirmedBy)
  SELECT Hu,@ProductionLotId,Origin,Remain,@ActorCode FROM @r WHERE IsCross=1 AND Remain>0;
 IF @@ROWCOUNT=0 THROW 65311,N''Thùng không còn tồn WIP hoặc không phải trường hợp dùng chéo lệnh.'',1;
END');

/* Điều kiện chặn thật, thay cho chặn "đã bàn giao cho lệnh khác". */
IF OBJECT_ID(N'MES.usp_FVN_CrossOrderConsume_Assert',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CrossOrderConsume_Assert AS RETURN;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_CrossOrderConsume_Assert @HuId bigint,@ProductionLotId bigint,@ProductionOrderMaterialId bigint AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Order bigint,@Site nvarchar(30);
 SELECT @Order=o.ProductionOrderId,@Site=o.SiteCode FROM MES.FVN_ProductionLot l
  JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId WHERE l.ProductionLotId=@ProductionLotId;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE HandlingUnitId=@HuId AND SiteCode=@Site)
  THROW 65320,N''Thùng khác Site với lệnh sản xuất.'',1;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE HandlingUnitId=@HuId AND HandlingUnitStatus=''SEALED'')
   OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@HuId
      AND LifecycleState IN(''HOLD'',''VOID'',''RETIRED'',''CONSUMED'',''SHIPPED''))
  THROW 65321,N''Thùng bị khóa/hủy hoặc không còn SEALED.'',1;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent c
   JOIN MES.FVN_ProductionOrderMaterial m ON m.ComponentPartNo=c.PartNo
   WHERE c.HandlingUnitId=@HuId AND m.ProductionOrderMaterialId=@ProductionOrderMaterialId AND m.ProductionOrderId=@Order)
  THROW 65322,N''Mã linh kiện của thùng không thuộc dòng BOM của lệnh này.'',1;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent WHERE HandlingUnitId=@HuId
     AND EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''OPENING_WIP''))
   OR ISNULL((SELECT SUM(WipRemainingQty) FROM MES.vw_FVN_HandlingUnitWipBalance WHERE HandlingUnitId=@HuId),0)<=0
  THROW 65323,N''Thùng chưa cấp ra WIP hoặc đã hết số lượng.'',1;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_CrossOrderConsumeConfirm WHERE HandlingUnitId=@HuId
     AND ProductionLotId=@ProductionLotId AND CreatedAtUtc>=DATEADD(minute,-10,SYSUTCDATETIME()))
  THROW 65324,N''Dùng thùng của lệnh khác: cần xác nhận trên màn hình trước khi ghi tiêu hao.'',1;
END');

/* Truy vết: mọi lần tiêu hao chéo dòng kế hoạch (suy ra từ sổ sự kiện, không ghi đè lịch sử cấp). */
IF OBJECT_ID(N'MES.vw_FVN_CrossOrderConsume',N'V') IS NULL
 EXEC(N'CREATE VIEW MES.vw_FVN_CrossOrderConsume AS SELECT 1 AS x;');
EXEC(N'ALTER VIEW MES.vw_FVN_CrossOrderConsume AS
SELECT e.HandlingUnitMaterialEventId,e.HandlingUnitId,e.SiteCode,e.PartNo,e.MaterialLotId,e.Quantity,e.EventAtUtc,e.ActorCode,
  e.ProductionLotId,o.ProductionOrderId,o.ProductionPlanLineId AS ConsumingPlanLineId
FROM MES.FVN_HandlingUnitMaterialEvent e
JOIN MES.FVN_ProductionLot l ON l.ProductionLotId=e.ProductionLotId
JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
WHERE e.EventType=''CONSUME_FROM_WIP''
 AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent i
   JOIN MES.FVN_ComponentRequestLine rl ON rl.ComponentRequestLineId=i.ComponentRequestLineId
   JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId=rl.ComponentRequestId
   WHERE i.HandlingUnitId=e.HandlingUnitId AND i.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'')
     AND r.ProductionPlanLineId=o.ProductionPlanLineId)');

/* Vá SP tiêu hao: thay đúng câu THROW chặn bằng lời gọi Assert. */
DECLARE @Name sysname=N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit',
 @Key nvarchar(100)=N'không thể tiêu hao ở lệnh này',@Def nvarchar(max),@New nvarchar(max),
 @p int,@start int,@end int,@i int;
SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Name));
IF @Def IS NULL THROW 65330,N'Không đọc được SP tiêu hao.',1;
IF CHARINDEX(N'/*M454*/',@Def)=0
BEGIN
 IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Key,N'')))/DATALENGTH(@Key)<>1
  THROW 65331,N'SP không chứa đúng 1 câu chặn. Chạy 454_CHECK_READONLY.sql và gửi lại kết quả.',1;
 IF (SELECT COUNT(*) FROM sys.parameters WHERE object_id=OBJECT_ID(@Name)
     AND name IN(N'@ProductionLotId',N'@ProductionOrderMaterialId'))<>2 OR CHARINDEX(N'@HuId',@Def)=0
  THROW 65332,N'Tên tham số/biến của SP khác giả định. Không sửa gì.',1;
 SET @p=CHARINDEX(@Key,@Def);
 SET @i=CHARINDEX(N'WORHT',REVERSE(LEFT(@Def,@p)) COLLATE Latin1_General_CI_AS);
 SET @start=@p-@i-3; /* vị trí chữ T của THROW */
 IF @i=0 OR @p-@start>120 OR UPPER(SUBSTRING(@Def,@start,5))<>N'THROW'
  THROW 65333,N'Không xác định được câu THROW. Không sửa gì.',1;
 SET @end=CHARINDEX(N'''',@Def,@p);                 /* đóng chuỗi thông báo */
 SET @end=CHARINDEX(N',',@Def,@end)+1;              /* dấu phẩy trước state */
 WHILE SUBSTRING(@Def,@end,1) IN(N' ',NCHAR(9),NCHAR(13),NCHAR(10)) SET @end+=1;
 IF SUBSTRING(@Def,@end,1) NOT LIKE N'[0-9]' THROW 65334,N'Cú pháp THROW khác giả định.',1;
 WHILE SUBSTRING(@Def,@end,1) LIKE N'[0-9]' SET @end+=1;
 IF SUBSTRING(@Def,@end,1)=N';' SET @end+=1;
 SET @New=STUFF(@Def,@start,@end-@start,
  N'BEGIN /*M454*/ EXEC MES.usp_FVN_CrossOrderConsume_Assert @HuId,@ProductionLotId,@ProductionOrderMaterialId; END;');
 SET @i=CHARINDEX(N'CREATE',@New);
 WHILE @i>0 AND LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@New,@i+6,30),NCHAR(13),N' '),NCHAR(10),N' '),NCHAR(9),N' ')) NOT LIKE N'PROC%'
  SET @i=CHARINDEX(N'CREATE',@New,@i+6);
 IF @i=0 THROW 65335,N'Không tìm thấy header.',1;
 SET @New=STUFF(@New,@i,6,N'ALTER');
 IF OBJECT_ID(N'MES.FVN_ModuleBackup_454',N'U') IS NULL
  CREATE TABLE MES.FVN_ModuleBackup_454(ObjectName sysname NOT NULL PRIMARY KEY,
   OriginalDefinition nvarchar(max) NOT NULL,PatchedDefinition nvarchar(max) NULL);
 DELETE MES.FVN_ModuleBackup_454 WHERE ObjectName=@Name;
 INSERT MES.FVN_ModuleBackup_454(ObjectName,OriginalDefinition) VALUES(@Name,@Def);
 EXEC sys.sp_executesql @New;
 UPDATE MES.FVN_ModuleBackup_454 SET PatchedDefinition=OBJECT_DEFINITION(OBJECT_ID(@Name)) WHERE ObjectName=@Name;
END;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='454')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('454',N'CrossOrder remnant consume');
COMMIT;
PRINT 'OK';
END TRY
BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH;
GO
