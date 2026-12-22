/*
  Migration 397: adopt the HU created by the ComponentLot pre-issue trigger during label issuance.
  Forward-only and idempotent. SQL Server 2016.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67800,N'Migration 397 is restricted to FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 67801,N'MES.FVN_SchemaMigration is missing.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='395')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='396')
    THROW 67802,N'Migrations 395 and 396 must be present before migration 397.',1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_IssueLabels',N'P') IS NULL
    THROW 67803,N'MES.usp_FVN_ComponentPO_IssueLabels is missing.',1;
GO

/*
  IssueLabels inserts ComponentLot first. Its AFTER INSERT trigger calls EnsurePreIssueHU,
  which creates the HU, HU content and AWAITING_RECEIPT lifecycle using the same QR. The old
  IssueLabels body then inserted a second HU with that QR and violated UQ_FVN_HandlingUnit_Qr.
  Keep the trigger contract and let IssueLabels attach the allocated LabelId to that HU.
*/
DECLARE @Definition nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentPO_IssueLabels',N'P')),
        @HuAnchor nvarchar(250)=N'INSERT MES.FVN_HandlingUnit(HandlingUnitUid,SiteCode,ContainerCode,QrPayload,LabelId,HandlingUnitType,HandlingUnitStatus,CreatedBy)',
        @HuEnd nvarchar(100)=N'SET @HuId=CONVERT(bigint,SCOPE_IDENTITY());',
        @ContentAnchor nvarchar(250)=N'INSERT MES.FVN_HandlingUnitContent(HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)',
        @ContentEnd nvarchar(100)=N'VALUES(@HuId,@MatId,@Part,@Lot,NULL,@Qty,@Actor);',
        @HuStart int,@HuFinish int,@ContentStart int,@ContentFinish int,
        @OldHu nvarchar(max),@NewHu nvarchar(max),@OldContent nvarchar(max),@NewContent nvarchar(max),
        @DidHu bit=0,@DidContent bit=0,@DidEvent bit=0;
IF @Definition IS NULL THROW 67804,N'Cannot read IssueLabels procedure definition.',1;

IF CHARINDEX(N'SET @HuId=NULL; SELECT @HuId=HandlingUnitId FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE QrPayload=@Qr;',@Definition)=0
BEGIN
    SET @HuStart=CHARINDEX(@HuAnchor,@Definition);
    SET @HuFinish=CHARINDEX(@HuEnd,@Definition,@HuStart);
    IF @HuStart=0 OR @HuFinish=0
        THROW 67805,N'IssueLabels HU insert block differs from the known 381/383 definition.',1;
    SET @HuFinish=@HuFinish+LEN(@HuEnd);
    SET @OldHu=SUBSTRING(@Definition,@HuStart,@HuFinish-@HuStart);
    SET @NewHu=N'SET @HuId=NULL; SELECT @HuId=HandlingUnitId FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE QrPayload=@Qr;'+
       N'IF @HuId IS NULL BEGIN '+@HuAnchor+N' VALUES(NEWID(),@Site,@Code,@Qr,@Id,''BOX'',''OPEN'',@Actor);'+
       N'SET @HuId=CONVERT(bigint,SCOPE_IDENTITY()); END ELSE BEGIN '+
       N'IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE HandlingUnitId=@HuId AND (SiteCode<>@Site OR (LabelId IS NOT NULL AND LabelId<>@Id))) '+
       N'THROW 67807,N''QR is already linked to a different Site or LabelId.'',1; '+
       N'UPDATE MES.FVN_HandlingUnit SET LabelId=@Id WHERE HandlingUnitId=@HuId AND LabelId IS NULL; '+
       N'IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE HandlingUnitId=@HuId AND LabelId=@Id) '+
       N'THROW 67808,N''Could not attach LabelId to the HU created from ComponentLot.'',1; END;';
    SET @Definition=STUFF(@Definition,@HuStart,@HuFinish-@HuStart,@NewHu);
    SET @DidHu=1;
END;

IF CHARINDEX(N'IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@HuId)',@Definition)=0
BEGIN
    SET @ContentStart=CHARINDEX(@ContentAnchor,@Definition);
    SET @ContentFinish=CHARINDEX(@ContentEnd,@Definition,@ContentStart);
    IF @ContentStart=0 OR @ContentFinish=0
        THROW 67806,N'IssueLabels HU content block differs from the known 381/383 definition.',1;
    SET @ContentFinish=@ContentFinish+LEN(@ContentEnd);
    SET @OldContent=SUBSTRING(@Definition,@ContentStart,@ContentFinish-@ContentStart);
    SET @NewContent=N'IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@HuId) '+
       @ContentAnchor+N' VALUES(@HuId,@MatId,@Part,@Lot,NULL,@Qty,@Actor); ELSE IF '+
       N'(SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HuId)<>1 OR NOT EXISTS '+
       N'(SELECT 1 FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HuId AND MaterialLotId=@MatId AND PartNo=@Part AND InternalLotNo=@Lot AND PackedQty=@Qty) '+
       N'THROW 67809,N''Existing HU content does not match the Component PO plan.'',1;';
    SET @Definition=STUFF(@Definition,@ContentStart,@ContentFinish-@ContentStart,@NewContent);
    SET @DidContent=1;
END;

IF CHARINDEX(N'IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleEvent WHERE IdempotencyKey=N''M325-COMP-HU-''',@Definition)=0
BEGIN
    DECLARE @EventAnchor nvarchar(100)=N'INSERT MES.FVN_HandlingUnitLifecycleEvent';
    IF CHARINDEX(@EventAnchor,@Definition)=0
        THROW 67810,N'IssueLabels HU lifecycle event block is missing.',1;
    SET @Definition=REPLACE(@Definition,@EventAnchor,
        N'IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleEvent WHERE IdempotencyKey=N''M325-COMP-HU-''+CONVERT(nvarchar(30),@CLotId)) INSERT MES.FVN_HandlingUnitLifecycleEvent');
    SET @DidEvent=1;
END;

IF CHARINDEX(N'SET @HuId=NULL; SELECT @HuId=HandlingUnitId FROM MES.FVN_HandlingUnit WITH(UPDLOCK,HOLDLOCK) WHERE QrPayload=@Qr;',@Definition)=0
 OR CHARINDEX(N'IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@HuId)',@Definition)=0
 OR CHARINDEX(N'IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleEvent WHERE IdempotencyKey=N''M325-COMP-HU-''',@Definition)=0
    THROW 67811,N'IssueLabels idempotency repair did not produce all required guards.',1;
IF @DidHu=1 OR @DidContent=1 OR @DidEvent=1
BEGIN
    IF CHARINDEX(N'CREATE PROCEDURE',@Definition)>0
        SET @Definition=STUFF(@Definition,CHARINDEX(N'CREATE PROCEDURE',@Definition),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
    EXEC sys.sp_executesql @Definition;
END;
GO

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPO_IssueLabels TO MES_Operator;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='397')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('397',N'Adopt pre-issue HU during Component PO label issuance');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='397';
GO
