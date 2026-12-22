/*
  Migration 398: compact one-LOT Component PO QR payloads while accepting legacy JSON FVN v3.
  Compact form: FVN3C|LabelId|Site|PartNo|LotNo|Qty|Uom (restricted ASCII tokens).
  SQL Server 2016; no data rewrite and no UQ_FVN_HandlingUnit_Qr/index change.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67900,N'Migration 398 is restricted to FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 67901,N'MES.FVN_SchemaMigration is missing.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='376')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='381')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='395')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='397')
    THROW 67902,N'Migrations 376, 381, 395 and 397 must be present before migration 398.',1;
IF OBJECT_ID(N'MES.ufn_FVN_QrV3Check',N'FN') IS NULL
 OR OBJECT_ID(N'MES.ufn_FVN_QrV3Json',N'FN') IS NULL
    THROW 67903,N'FVN v3 SQL QR functions are missing.',1;
IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'PackageSpecCode') IS NULL
 OR COL_LENGTH(N'MES.FVN_HandlingUnit',N'PackageSpecVersion') IS NULL
    THROW 67904,N'HandlingUnit packaging-spec snapshot columns from migration 384 are required.',1;
GO

ALTER FUNCTION MES.ufn_FVN_QrV3Check(@Qr nvarchar(850),@LabelId varchar(36))
RETURNS bit
AS
BEGIN
    IF @Qr IS NULL OR LEN(@Qr)<5 OR LEN(@Qr)>850 RETURN 0;
    IF LEFT(@Qr,6) COLLATE Latin1_General_BIN2=N'FVN3C|' COLLATE Latin1_General_BIN2
    BEGIN
        DECLARE @D1 int=CHARINDEX(N'|',@Qr,7),@D2 int,@D3 int,@D4 int,@D5 int,
                @CLabel nvarchar(36),@Site nvarchar(16),@Part nvarchar(60),@Lot nvarchar(120),
                @QtyText nvarchar(20),@Uom nvarchar(16),@Qty decimal(19,4),@Dot int;
        IF @D1<=7 RETURN 0;
        SET @D2=CHARINDEX(N'|',@Qr,@D1+1); SET @D3=CHARINDEX(N'|',@Qr,@D2+1);
        SET @D4=CHARINDEX(N'|',@Qr,@D3+1); SET @D5=CHARINDEX(N'|',@Qr,@D4+1);
        IF @D2<=@D1+1 OR @D3<=@D2+1 OR @D4<=@D3+1 OR @D5<=@D4+1 OR @D5>=LEN(@Qr) RETURN 0;
        SET @CLabel=SUBSTRING(@Qr,7,@D1-7); SET @Site=SUBSTRING(@Qr,@D1+1,@D2-@D1-1);
        SET @Part=SUBSTRING(@Qr,@D2+1,@D3-@D2-1); SET @Lot=SUBSTRING(@Qr,@D3+1,@D4-@D3-1);
        SET @QtyText=SUBSTRING(@Qr,@D4+1,@D5-@D4-1); SET @Uom=SUBSTRING(@Qr,@D5+1,850);
        IF CHARINDEX(N'|',@Uom)>0 OR LEN(@CLabel) NOT IN(26,36) OR LEN(@Site)>16 OR LEN(@Part)>60 OR LEN(@Lot)>120 OR LEN(@Uom)>16 RETURN 0;
        IF PATINDEX(N'%[^A-Za-z0-9._-]%',@CLabel COLLATE Latin1_General_100_BIN2)>0
         OR PATINDEX(N'%[^A-Za-z0-9._-]%',@Site COLLATE Latin1_General_100_BIN2)>0
         OR PATINDEX(N'%[^A-Za-z0-9._-]%',@Part COLLATE Latin1_General_100_BIN2)>0
         OR PATINDEX(N'%[^A-Za-z0-9._-]%',@Lot COLLATE Latin1_General_100_BIN2)>0
         OR PATINDEX(N'%[^0-9.]%',@QtyText COLLATE Latin1_General_100_BIN2)>0
         OR PATINDEX(N'%[^A-Za-z0-9._-]%',@Uom COLLATE Latin1_General_100_BIN2)>0 RETURN 0;
        SET @Dot=CHARINDEX(N'.',@QtyText);
        IF @Dot=1 OR RIGHT(@QtyText,1)=N'.' OR LEN(@QtyText)-LEN(REPLACE(@QtyText,N'.',N''))>1 RETURN 0;
        IF @Dot>0 AND LEN(@QtyText)-@Dot>4 RETURN 0;
        IF (@Dot=0 AND LEN(@QtyText)>1 AND LEFT(@QtyText,1)=N'0')
         OR (@Dot>2 AND LEFT(@QtyText,1)=N'0')
         OR (@Dot>0 AND RIGHT(@QtyText,1)=N'0') RETURN 0;
        SET @Qty=TRY_CONVERT(decimal(19,4),@QtyText);
        IF @Qty IS NULL OR @Qty<=0 OR @Qty>9999999999 RETURN 0;
        IF @LabelId IS NOT NULL AND @CLabel COLLATE Latin1_General_100_BIN2<>CONVERT(nvarchar(36),@LabelId) COLLATE Latin1_General_100_BIN2 RETURN 0;
        RETURN 1;
    END;

    IF LEFT(@Qr,4) COLLATE Latin1_General_BIN2<>N'FVN|' RETURN 0;
    DECLARE @BodyN nvarchar(850)=SUBSTRING(@Qr,5,850);
    IF PATINDEX(N'%[^A-Za-z0-9_-]%',@BodyN COLLATE Latin1_General_BIN2)>0 RETURN 0;
    IF LEN(@BodyN)%4=1 RETURN 0;
    DECLARE @B64 varchar(900)=REPLACE(REPLACE(CONVERT(varchar(850),@BodyN),'-','+'),'_','/');
    SET @B64=@B64+REPLICATE('=',(4-LEN(@B64)%4)%4);
    DECLARE @Bin varbinary(max)=CAST(N'' AS xml).value('xs:base64Binary(sql:variable("@B64"))','varbinary(max)');
    DECLARE @Json varchar(max)=CONVERT(varchar(max),@Bin),
            @Head varchar(80)='{"schema":"FVN","version":3,"labelId":"';
    IF LEFT(@Json,LEN(@Head)) COLLATE Latin1_General_BIN2<>@Head COLLATE Latin1_General_BIN2 RETURN 0;
    IF CHARINDEX('"contents":[{',@Json)=0 RETURN 0;
    IF @LabelId IS NOT NULL AND SUBSTRING(@Json,LEN(@Head)+1,LEN(@LabelId)+1) COLLATE Latin1_General_BIN2<>(@LabelId+'"') COLLATE Latin1_General_BIN2 RETURN 0;
    RETURN 1;
END;
GO

ALTER FUNCTION MES.ufn_FVN_QrV3Json(@Qr nvarchar(850))
RETURNS varchar(max)
AS
BEGIN
    IF @Qr IS NULL OR MES.ufn_FVN_QrV3Check(@Qr,NULL)=0 RETURN NULL;
    IF LEFT(@Qr,6) COLLATE Latin1_General_BIN2=N'FVN3C|' COLLATE Latin1_General_BIN2
    BEGIN
        DECLARE @D1 int=CHARINDEX(N'|',@Qr,7),@D2 int,@D3 int,@D4 int,@D5 int,
                @CLabel varchar(36),@Site varchar(16),@Part varchar(60),@Lot varchar(120),
                @QtyText varchar(20),@Uom varchar(16),@Json varchar(max);
        SET @D2=CHARINDEX(N'|',@Qr,@D1+1); SET @D3=CHARINDEX(N'|',@Qr,@D2+1);
        SET @D4=CHARINDEX(N'|',@Qr,@D3+1); SET @D5=CHARINDEX(N'|',@Qr,@D4+1);
        SET @CLabel=CONVERT(varchar(36),SUBSTRING(@Qr,7,@D1-7)); SET @Site=CONVERT(varchar(16),SUBSTRING(@Qr,@D1+1,@D2-@D1-1));
        SET @Part=CONVERT(varchar(60),SUBSTRING(@Qr,@D2+1,@D3-@D2-1)); SET @Lot=CONVERT(varchar(120),SUBSTRING(@Qr,@D3+1,@D4-@D3-1));
        SET @QtyText=CONVERT(varchar(20),SUBSTRING(@Qr,@D4+1,@D5-@D4-1)); SET @Uom=CONVERT(varchar(16),SUBSTRING(@Qr,@D5+1,850));
        SET @Json='{"schema":"FVN","version":3,"labelId":"'+@CLabel+'","labelCategory":"COMPONENT","labelType":"CARTON","partNo":"'+@Part+'","site":"'+@Site+'","contents":[{"lotNo":"'+@Lot+'","quantity":'+@QtyText+',"uom":"'+@Uom+'"}]}' ;
        RETURN @Json;
    END;
    DECLARE @B64 varchar(900)=REPLACE(REPLACE(CONVERT(varchar(850),SUBSTRING(@Qr,5,850)),'-','+'),'_','/');
    SET @B64=@B64+REPLICATE('=',(4-LEN(@B64)%4)%4);
    DECLARE @Bin varbinary(max)=CAST(N'' AS xml).value('xs:base64Binary(sql:variable("@B64"))','varbinary(max)');
    DECLARE @LegacyJson varchar(max)=CONVERT(varchar(max),@Bin);
    IF ISJSON(@LegacyJson)<>1 RETURN NULL;
    RETURN @LegacyJson;
END;
GO

/* Keep the selected packaging-spec snapshot in SQL even though compact QR omits repeated metadata. */
DECLARE @IssueDefinition nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentPO_IssueLabels',N'P')),
        @IssueAnchor nvarchar(120)=N'UPDATE MES.FVN_ComponentLot SET HandlingUnitId=@HuId WHERE ComponentLotId=@CLotId;',
        @IssueWrite nvarchar(700);
IF @IssueDefinition IS NULL THROW 67905,N'Cannot read IssueLabels definition.',1;
IF CHARINDEX(N'UPDATE h398 SET PackageSpecCode=p.PackageSpecCode,PackageSpecVersion=p.PackageSpecVersion',@IssueDefinition)=0
BEGIN
    IF CHARINDEX(@IssueAnchor,@IssueDefinition)=0
        THROW 67906,N'IssueLabels HU link anchor differs from the expected migration 397 procedure.',1;
    SET @IssueWrite=@IssueAnchor+
        N'UPDATE h398 SET PackageSpecCode=p.PackageSpecCode,PackageSpecVersion=p.PackageSpecVersion '+
        N'FROM MES.FVN_HandlingUnit h398 JOIN #Plan p ON p.PurchaseOrderLineId=@L AND p.Seq=@S '+
        N'WHERE h398.HandlingUnitId=@HuId;';
    SET @IssueDefinition=REPLACE(@IssueDefinition,@IssueAnchor,@IssueWrite);
    IF CHARINDEX(N'CREATE PROCEDURE',@IssueDefinition)>0
        SET @IssueDefinition=STUFF(@IssueDefinition,CHARINDEX(N'CREATE PROCEDURE',@IssueDefinition),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
    EXEC sys.sp_executesql @IssueDefinition;
END;
GO

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::MES.ufn_FVN_QrV3Check TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.ufn_FVN_QrV3Json TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPO_IssueLabels TO MES_Operator;
END;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='398')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('398',N'Compact single-lot Component PO FVN v3 QR');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='398';
GO
