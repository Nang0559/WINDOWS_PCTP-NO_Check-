/*
  Migration 406: add optional department and production-line filters to the read-only
  production Control Tower dashboard. Uses the existing active LOT-code map from 047/067.
  NULL or empty values preserve the prior whole-authorized-scope behavior.
  Forward-only and idempotent; no inventory, workflow, or source rows are changed.
  SQL Server 2016.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 68600,N'Migration 406 is restricted to FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 68601,N'MES migration registry is missing.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='047')
    THROW 68602,N'Migration 047 must be ledgered before migration 406.',1;
IF OBJECT_ID(N'MES.usp_FVN_ProductionFlow_Dashboard',N'P') IS NULL
    THROW 68603,N'MES.usp_FVN_ProductionFlow_Dashboard is missing.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @Def nvarchar(max), @ParamAnchor nvarchar(100), @WhereAnchor nvarchar(100), @At int;
    SET @Def=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionFlow_Dashboard',N'P'));
    IF @Def IS NULL THROW 68604,N'Cannot read production dashboard definition.',1;

    IF CHARINDEX(N'@DepartmentCode nvarchar(4)',@Def)=0
    BEGIN
        SET @ParamAnchor=N'@DepartmentScopeXml xml';
        SET @At=CHARINDEX(@ParamAnchor,@Def);
        IF @At=0 THROW 68605,N'Dashboard parameter anchor changed; inspect the procedure before applying 406.',1;
        SET @Def=STUFF(@Def,@At+LEN(@ParamAnchor),0,
            N','+CHAR(13)+CHAR(10)+N'  @DepartmentCode nvarchar(4)=NULL,'+CHAR(13)+CHAR(10)+N'  @ProductionLineCode nvarchar(30)=NULL');
    END;

    IF CHARINDEX(N'NULLIF(LTRIM(RTRIM(@DepartmentCode))',@Def)=0
    BEGIN
        SET @WhereAnchor=N'WHERE p.SiteCode=@SiteCode';
        SET @At=CHARINDEX(@WhereAnchor,@Def);
        IF @At=0 THROW 68606,N'Dashboard Site predicate anchor changed; inspect the procedure before applying 406.',1;
        SET @Def=STUFF(@Def,@At+LEN(@WhereAnchor),0,
            CHAR(13)+CHAR(10)+N'    AND (@DepartmentCode IS NULL OR LEN(LTRIM(RTRIM(@DepartmentCode)))=0 OR map.DepartmentCode=@DepartmentCode)'+
            CHAR(13)+CHAR(10)+N'    AND (@ProductionLineCode IS NULL OR LEN(LTRIM(RTRIM(@ProductionLineCode)))=0 OR l.ProductionLineCode=@ProductionLineCode)');
    END;

    IF CHARINDEX(N'CREATE PROCEDURE',@Def)>0
        SET @Def=STUFF(@Def,CHARINDEX(N'CREATE PROCEDURE',@Def),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
    ELSE IF CHARINDEX(N'CREATE PROC',@Def)>0
        SET @Def=STUFF(@Def,CHARINDEX(N'CREATE PROC',@Def),LEN(N'CREATE PROC'),N'ALTER PROC');
    ELSE IF CHARINDEX(N'ALTER PROCEDURE',@Def)=0 AND CHARINDEX(N'ALTER PROC',@Def)=0
        THROW 68607,N'Dashboard definition header is not recognized; inspect before applying 406.',1;

    EXEC sys.sp_executesql @Def;

    SET @Def=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionFlow_Dashboard',N'P'));
    IF @Def IS NULL OR CHARINDEX(N'@DepartmentCode nvarchar(4)',@Def)=0
       OR CHARINDEX(N'@ProductionLineCode nvarchar(30)',@Def)=0
       OR CHARINDEX(N'map.DepartmentCode=@DepartmentCode',@Def)=0
       OR CHARINDEX(N'l.ProductionLineCode=@ProductionLineCode',@Def)=0
        THROW 68608,N'Production dashboard filter postcondition failed.',1;

    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='406')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('406',N'Production Control Tower department and line filters');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
