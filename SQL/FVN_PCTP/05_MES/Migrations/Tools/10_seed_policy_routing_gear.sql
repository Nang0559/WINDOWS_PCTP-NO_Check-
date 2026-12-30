/* Policy FG + Routing 1 buoc + gear mac dinh cho VN2W / 2210A-K0S-V003.
   Mac dinh DRY-RUN (@Apply=0: chay roi ROLLBACK). Idempotent, khong sua dong da co.
   CHUA CHAY tren SQL Server. Chay 00_preflight truoc, backup DB (COPY_ONLY) truoc khi @Apply=1. */
SET NOCOUNT ON; SET XACT_ABORT ON;

DECLARE @Apply bit=0;
DECLARE @ConfirmProd sysname=NULL;           /* FVN_PCTP: dien N'FVN_PCTP' */
DECLARE @DefaultGear nvarchar(10)=NULL;      /* 1 ky tu 0-9/A-Z, do SAN XUAT chot */
DECLARE @TransferMode nvarchar(20)=NULL;     /* DIRECT hoac VIA_WIP, chot theo BOM/IFS */
DECLARE @OperationNo nvarchar(20)=NULL;      /* cong doan cuoi theo IFS routing/demand */
DECLARE @Actor nvarchar(100)=N'MIG-SEED-2210A';
DECLARE @Site nvarchar(30)=N'VN2W', @Part nvarchar(100)=N'2210A-K0S-V003';

IF DB_NAME() NOT IN(N'FVN_PCTP_QA',N'FVN_PCTP') THROW 64500,'Sai database.',1;
IF DB_NAME()=N'FVN_PCTP' AND ISNULL(@ConfirmProd,N'')<>N'FVN_PCTP' THROW 64501,'Chua xac nhan chay production (@ConfirmProd).',1;
IF @@TRANCOUNT<>0 THROW 64502,'Session dang co transaction mo.',1;
IF @DefaultGear IS NULL OR LEN(@DefaultGear)<>1 OR @DefaultGear NOT LIKE N'[0-9A-Z]' THROW 64503,'Dien @DefaultGear.',1;
IF ISNULL(@TransferMode,N'') NOT IN(N'DIRECT',N'VIA_WIP') THROW 64504,'Dien @TransferMode.',1;
IF @OperationNo IS NULL THROW 64505,'Dien @OperationNo.',1;

DECLARE @From date=(SELECT MIN(ISNULL(l.ProductionDate,p.PlanDate))
 FROM MES.FVN_ProductionPlanLine l JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId=l.ProductionPlanId
 WHERE l.SiteCode=@Site AND l.ProductPartNo=@Part);
IF @From IS NULL THROW 64506,'Khong co dong ke hoach cho Part.',1;

/* Gia tri theo cot. Cot khong ton tai se bo qua; neu preflight cho thay cot NOT NULL khac,
   them 1 dong (Tbl,Col,Val) vao day. */
CREATE TABLE #v(Tbl sysname COLLATE DATABASE_DEFAULT,Col sysname COLLATE DATABASE_DEFAULT,Val nvarchar(400) COLLATE DATABASE_DEFAULT NULL);
INSERT #v VALUES
 (N'FVN_LotDefaultGear',N'SiteCode',@Site),(N'FVN_LotDefaultGear',N'DefaultGear',@DefaultGear),
 (N'FVN_LotDefaultGear',N'CreatedBy',@Actor),
 (N'FVN_ProductionPartPolicy',N'SiteCode',@Site),(N'FVN_ProductionPartPolicy',N'PartNo',@Part),
 (N'FVN_ProductionPartPolicy',N'OutputLotType',N'FG'),(N'FVN_ProductionPartPolicy',N'IsActive',N'1'),
 (N'FVN_ProductionPartPolicy',N'CreatedBy',@Actor),
 (N'FVN_ProductionRouting',N'SiteCode',@Site),(N'FVN_ProductionRouting',N'PartNo',@Part),
 (N'FVN_ProductionRouting',N'IsActive',N'1'),(N'FVN_ProductionRouting',N'EffectiveFrom',CONVERT(char(8),@From,112)),
 (N'FVN_ProductionRouting',N'CreatedBy',@Actor),
 (N'FVN_ProductionRoutingStep',N'SequenceNo',N'10'),(N'FVN_ProductionRoutingStep',N'OperationNo',@OperationNo),
 (N'FVN_ProductionRoutingStep',N'TransferMode',@TransferMode),(N'FVN_ProductionRoutingStep',N'IsFinalOutput',N'1'),
 (N'FVN_ProductionRoutingStep',N'IsActive',N'1'),(N'FVN_ProductionRoutingStep',N'CreatedBy',@Actor);

DECLARE @Missing nvarchar(2000)=N'';
SELECT @Missing=@Missing+r.Tbl+N'.'+r.Col+N'; '
FROM (VALUES(N'FVN_LotDefaultGear',N'DefaultGear'),(N'FVN_ProductionPartPolicy',N'OutputLotType'),
 (N'FVN_ProductionRoutingStep',N'TransferMode'),(N'FVN_ProductionRoutingStep',N'IsFinalOutput')) r(Tbl,Col)
WHERE COL_LENGTH(N'MES.'+r.Tbl,r.Col) IS NULL;
/* Cot bat buoc chua co gia tri (RoutingId cua Step duoc dien sau) */
SELECT @Missing=@Missing+t.name+N'.'+c.name+N'; '
FROM sys.tables t JOIN sys.columns c ON c.object_id=t.object_id
WHERE t.schema_id=SCHEMA_ID(N'MES') AND t.name IN(SELECT Tbl FROM #v)
 AND c.is_nullable=0 AND c.is_identity=0 AND c.is_computed=0 AND c.default_object_id=0
 AND TYPE_NAME(c.system_type_id)<>N'timestamp'
 AND NOT EXISTS(SELECT 1 FROM #v v WHERE v.Tbl=t.name AND v.Col=c.name)
 AND NOT(t.name=N'FVN_ProductionRoutingStep' AND c.name=N'RoutingId');
IF @Missing<>N'' BEGIN DECLARE @m nvarchar(2048)=LEFT(N'Schema khac gia dinh, bo sung #v: '+@Missing,2000); THROW 64507,@m,1; END;

IF OBJECT_ID(N'MES.FVN_SeedLog_2210A',N'U') IS NULL
 CREATE TABLE MES.FVN_SeedLog_2210A(LogId int IDENTITY PRIMARY KEY,TableName sysname NOT NULL,
  RoutingId bigint NULL,CreatedAtUtc datetime2 NOT NULL DEFAULT SYSUTCDATETIME(),RolledBackAtUtc datetime2 NULL);

BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Todo TABLE(Ord int,Tbl sysname);
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_LotDefaultGear WITH(UPDLOCK,HOLDLOCK) WHERE SiteCode=@Site)
  INSERT @Todo VALUES(1,N'FVN_LotDefaultGear');
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionPartPolicy WITH(UPDLOCK,HOLDLOCK) WHERE SiteCode=@Site AND PartNo=@Part)
  INSERT @Todo VALUES(2,N'FVN_ProductionPartPolicy');
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionRouting WITH(UPDLOCK,HOLDLOCK) WHERE SiteCode=@Site AND PartNo=@Part)
  INSERT @Todo VALUES(3,N'FVN_ProductionRouting'),(4,N'FVN_ProductionRoutingStep');

 DECLARE @Ord int,@Tbl sysname,@Cols nvarchar(max),@Vals nvarchar(max),@Sql nvarchar(max),@Rid bigint;
 WHILE EXISTS(SELECT 1 FROM @Todo)
 BEGIN
  SELECT TOP(1) @Ord=Ord,@Tbl=Tbl FROM @Todo ORDER BY Ord;
  SELECT @Cols=N'',@Vals=N'';
  SELECT @Cols=@Cols+N','+QUOTENAME(Col),
         @Vals=@Vals+N','+ISNULL(N'N'''+REPLACE(Val,N'''',N'''''')+N'''',N'NULL')
  FROM #v WHERE Tbl=@Tbl AND COL_LENGTH(N'MES.'+Tbl,Col) IS NOT NULL;
  IF @Tbl=N'FVN_ProductionRoutingStep'
   SELECT @Cols=@Cols+N',[RoutingId]',@Vals=@Vals+N','+CONVERT(nvarchar(20),@Rid);
  SET @Sql=N'INSERT MES.'+QUOTENAME(@Tbl)+N'('+STUFF(@Cols,1,1,N'')+N') VALUES('+STUFF(@Vals,1,1,N'')+N');';
  EXEC sys.sp_executesql @Sql;
  IF @Tbl=N'FVN_ProductionRouting'
   SELECT @Rid=RoutingId FROM MES.FVN_ProductionRouting WHERE SiteCode=@Site AND PartNo=@Part;
  INSERT MES.FVN_SeedLog_2210A(TableName,RoutingId) VALUES(@Tbl,CASE WHEN @Ord>=3 THEN @Rid END);
  DELETE @Todo WHERE Ord=@Ord;
 END;

 /* Hau kiem: dung cac dieu kien ma SP se kiem */
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionPartPolicy WHERE SiteCode=@Site AND PartNo=@Part AND IsActive=1 AND OutputLotType='FG')
  THROW 64508,'Policy hien co khong phai FG/active.',1;
 IF (SELECT COUNT(*) FROM MES.FVN_ProductionRouting WHERE SiteCode=@Site AND PartNo=@Part AND IsActive=1
      AND EffectiveFrom<=@From AND (EffectiveTo IS NULL OR EffectiveTo>=@From))<>1
  THROW 64509,'Phai co dung 1 routing hieu luc.',1;
 SELECT @Rid=RoutingId FROM MES.FVN_ProductionRouting WHERE SiteCode=@Site AND PartNo=@Part AND IsActive=1
  AND EffectiveFrom<=@From AND (EffectiveTo IS NULL OR EffectiveTo>=@From);
 IF (SELECT COUNT(*) FROM MES.FVN_ProductionRoutingStep WHERE RoutingId=@Rid AND IsActive=1 AND IsFinalOutput=1)<>1
  OR EXISTS(SELECT 1 FROM MES.FVN_ProductionRoutingStep f JOIN MES.FVN_ProductionRoutingStep o
      ON o.RoutingId=f.RoutingId AND o.IsActive=1 AND o.SequenceNo>f.SequenceNo
      WHERE f.RoutingId=@Rid AND f.IsActive=1 AND f.IsFinalOutput=1)
  THROW 64510,'Routing phai co dung 1 buoc cuoi IsFinalOutput=1.',1;

 SELECT * FROM MES.FVN_LotDefaultGear WHERE SiteCode=@Site;
 SELECT * FROM MES.FVN_ProductionPartPolicy WHERE SiteCode=@Site AND PartNo=@Part;
 SELECT * FROM MES.FVN_ProductionRoutingStep WHERE RoutingId=@Rid;
 IF @Apply=1 BEGIN COMMIT; PRINT 'APPLIED'; END
 ELSE BEGIN ROLLBACK; PRINT 'DRY-RUN: da rollback'; END
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK;
 THROW;
END CATCH;
DROP TABLE #v;
