/*
  Migration 399: pair each Component PO plan LabelId and QR from the submitted TVP in one SQL lookup.
  Fixes stale/cross-row @Id/@Qr state in multi-line cursor issuance. Forward-only, idempotent.
  SQL Server 2016.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68000,N'Migration 399 is restricted to FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 68001,N'MES.FVN_SchemaMigration is missing.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='395')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='397')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='398')
    THROW 68002,N'Migrations 395, 397 and 398 must be present before migration 399.',1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_IssueLabels',N'P') IS NULL
    THROW 68003,N'MES.usp_FVN_ComponentPO_IssueLabels is missing.',1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_LabelList',N'P') IS NULL
    THROW 68010,N'MES.usp_FVN_ComponentPO_LabelList is missing.',1;
IF OBJECT_ID(N'MES.ufn_FVN_QrV3Check',N'FN') IS NULL
    THROW 68012,N'MES.ufn_FVN_QrV3Check is missing; verify migrations 376/398.',1;
DECLARE @CompactProbe nvarchar(120)=N'FVN3C|00000000-0000-0000-0000-000000000001|HN|P-1|L-1|1|PCS';
IF MES.ufn_FVN_QrV3Check(@CompactProbe,'00000000-0000-0000-0000-000000000001')<>1
 OR MES.ufn_FVN_QrV3Check(@CompactProbe,'00000000-0000-0000-0000-000000000002')<>0
    THROW 68011,N'Live FVN v3 SQL validator does not accept compact QR with the matching LabelId; verify migration 398 deployment.',1;
GO

/*
  Earlier IssueLabels looked up @Id from FVN_LabelIdentity, then separately looked up @Qr from
  the TVP. In a multi-line cursor a missing TVP match could leave @Qr from the previous iteration,
  making the v3 check compare one line's QR to another line's LabelId. Reset and pair both values
  by the plan's idempotency key, Site, category and type in a single lookup.
*/
DECLARE @Definition nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentPO_IssueLabels',N'P')),
        @OldId nvarchar(400)=N'SELECT @Id=LabelId FROM MES.FVN_LabelIdentity WHERE IdempotencyKey=@Key AND SiteCode=@Site AND LabelCategory=''COMPONENT'' AND LabelType=''CARTON'';',
        @OldQr nvarchar(120)=N'SELECT @Qr=QrPayload FROM @Labels WHERE LabelId=@Id;',
        @NewId nvarchar(900)=N'SET @Id=NULL; SET @Qr=NULL; SELECT @Id=q.LabelId,@Qr=q.QrPayload FROM @Labels q JOIN MES.FVN_LabelIdentity i ON i.LabelId=q.LabelId WHERE i.IdempotencyKey=@Key AND i.SiteCode=@Site AND i.LabelCategory=''COMPONENT'' AND i.LabelType=''CARTON'';';
IF @Definition IS NULL THROW 68004,N'Cannot read IssueLabels definition.',1;
IF CHARINDEX(@NewId,@Definition)=0
BEGIN
    IF CHARINDEX(@OldId,@Definition)=0 OR CHARINDEX(@OldQr,@Definition)=0
        THROW 68005,N'IssueLabels LabelId/QR lookup differs from the known migration 395/397/398 shape.',1;
    SET @Definition=REPLACE(@Definition,@OldId,@NewId);
    SET @Definition=REPLACE(@Definition,@OldQr,N'');
    IF CHARINDEX(@NewId,@Definition)=0 OR CHARINDEX(@OldQr,@Definition)>0
        THROW 68006,N'Could not pair IssueLabels LabelId and QR from the TVP.',1;
    IF CHARINDEX(N'CREATE PROCEDURE',@Definition)>0
        SET @Definition=STUFF(@Definition,CHARINDEX(N'CREATE PROCEDURE',@Definition),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
    EXEC sys.sp_executesql @Definition;
END;
GO

/* Return both persisted identity columns so the print preparation can reject a split mapping. */
DECLARE @ListDefinition nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentPO_LabelList',N'P')),
        @ListOld nvarchar(40)=N'c.LabelId,',
        @ListNew nvarchar(100)=N'c.LabelId,h.LabelId AS HandlingUnitLabelId,';
IF @ListDefinition IS NULL THROW 68007,N'Cannot read ComponentPO_LabelList definition.',1;
IF CHARINDEX(N'HandlingUnitLabelId',@ListDefinition)=0
BEGIN
    IF CHARINDEX(@ListOld,@ListDefinition)=0
        THROW 68008,N'ComponentPO_LabelList LabelId select anchor differs from the known 387 definition.',1;
    SET @ListDefinition=REPLACE(@ListDefinition,@ListOld,@ListNew);
    IF CHARINDEX(N'h.LabelId AS HandlingUnitLabelId',@ListDefinition)=0
        THROW 68009,N'Could not expose persisted HU LabelId to the print flow.',1;
    IF CHARINDEX(N'CREATE PROCEDURE',@ListDefinition)>0
        SET @ListDefinition=STUFF(@ListDefinition,CHARINDEX(N'CREATE PROCEDURE',@ListDefinition),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
    EXEC sys.sp_executesql @ListDefinition;
END;
GO

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPO_IssueLabels TO MES_Operator;
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPO_LabelList TO MES_Operator;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='399')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('399',N'Pair Component PO issue QR and LabelId per plan row');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='399';
GO
