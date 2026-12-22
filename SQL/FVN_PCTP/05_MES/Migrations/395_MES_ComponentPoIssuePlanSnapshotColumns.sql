/*
  Migration 395: align ComponentPO_IssueLabels caller #Plan with migration 392 snapshot columns.
  Forward-only and idempotent. Does not add persistent columns or rewrite PO/HU data.
  SQL Server 2016.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67650,N'Migration 395 is restricted to FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 67651,N'MES.FVN_SchemaMigration is missing.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='392')
    THROW 67652,N'Migration 392 must be present before migration 395.',1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_IssueLabels',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ComponentPoLine_LabelPlanCore',N'P') IS NULL
    THROW 67653,N'Component PO issue/plan procedures are missing.',1;
IF COL_LENGTH(N'MES.FVN_PackagingSpec',N'SpecCode') IS NULL
 OR COL_LENGTH(N'MES.FVN_PackagingSpec',N'SpecVersion') IS NULL
    THROW 67654,N'FVN_PackagingSpec spec identity columns are missing; repair the 392 prerequisite first.',1;
GO

/*
  392 extended LabelPlanCore inserts PackageSpecCode/PackageSpecVersion into the caller's #Plan.
  The 381/383 IssueLabels caller still declared the original five-column temp table, so execution
  failed with Msg 207. Keep these values as the spec snapshot supplied by FVN_PackagingSpec.
*/
DECLARE @Definition nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentPO_IssueLabels',N'P')),
        @Old nvarchar(max)=N'CREATE TABLE #Plan(PurchaseOrderLineId bigint NOT NULL,Seq int NOT NULL,TemOrdinal int NOT NULL,LotNo nvarchar(120) NOT NULL,Qty decimal(18,3) NOT NULL);',
        @New nvarchar(max)=N'CREATE TABLE #Plan(PurchaseOrderLineId bigint NOT NULL,Seq int NOT NULL,TemOrdinal int NOT NULL,LotNo nvarchar(120) NOT NULL,Qty decimal(18,3) NOT NULL,PackageSpecCode nvarchar(40) NOT NULL,PackageSpecVersion nvarchar(40) NOT NULL);';
IF @Definition IS NULL THROW 67655,N'Cannot read MES.usp_FVN_ComponentPO_IssueLabels definition.',1;
IF CHARINDEX(@New,@Definition)=0
BEGIN
    IF CHARINDEX(N'PackageSpecCode',@Definition)>0 OR CHARINDEX(N'PackageSpecVersion',@Definition)>0 OR CHARINDEX(@Old,@Definition)=0
        THROW 67656,N'IssueLabels #Plan definition differs from the known 381/383 shape; manual definition review is required.',1;
    SET @Definition=REPLACE(@Definition,@Old,@New);
    IF CHARINDEX(N'PackageSpecCode',@Definition)=0 OR CHARINDEX(N'PackageSpecVersion',@Definition)=0
        THROW 67657,N'Could not add packaging spec snapshot columns to IssueLabels #Plan.',1;
    IF CHARINDEX(N'CREATE PROCEDURE',@Definition)>0
        SET @Definition=STUFF(@Definition,CHARINDEX(N'CREATE PROCEDURE',@Definition),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
    EXEC sys.sp_executesql @Definition;
END;
GO

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPO_IssueLabels TO MES_Operator;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='395')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('395',N'Align Component PO issue caller temp plan with packaging spec snapshot from 392');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='395';
GO

