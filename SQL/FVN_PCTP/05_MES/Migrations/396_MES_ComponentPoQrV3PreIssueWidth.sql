/*
  Migration 396: accept the established FVN v3 QR width in Component PO pre-issue HU lifecycle.
  Forward-only, idempotent; does not modify component labels or receipt transactions.
  SQL Server 2016.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67700,N'Migration 396 is restricted to FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 67701,N'MES.FVN_SchemaMigration is missing.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='338')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='381')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='395')
    THROW 67702,N'Migrations 338, 381 and 395 must be present before migration 396.',1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_EnsurePreIssueHU',N'P') IS NULL
    THROW 67703,N'MES.usp_FVN_ComponentLot_EnsurePreIssueHU is missing.',1;
IF COL_LENGTH(N'MES.FVN_ComponentLot',N'QrPayload')<1700
 OR COL_LENGTH(N'MES.FVN_HandlingUnit',N'QrPayload')<1700
    THROW 67704,N'ComponentLot and HandlingUnit QrPayload must support nvarchar(850); check migration 375/381.',1;
GO

/*
  Migration 338 retained an obsolete nvarchar(500)/120-character gate from the pre-v3 HU flow.
  Component PO issue writes FVN v3 payloads (up to FvnLabelCodec.MaxQrLength = 850); the
  ComponentLot insert trigger calls this helper in that same issue transaction. Use a hashed
  application-lock resource so long QR payloads do not truncate/collide in sp_getapplock's
  255-character resource limit.
*/
DECLARE @Definition nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_EnsurePreIssueHU',N'P')),
        @LockOld nvarchar(200)=N'SET @Resource=N''M325-ComponentHU:''+@Qr;',
        @LockNew nvarchar(300)=N'SET @Resource=N''M325-ComponentHU:''+CONVERT(nvarchar(64),HASHBYTES(''SHA2_256'',CONVERT(varbinary(max),@Qr)),2);',
        @ThrowStart int,@ThrowEnd int,
        @HadOldWidth bit=0,@HadOldLimit bit=0,@HadOldLock bit=0;
IF @Definition IS NULL THROW 67705,N'Cannot read EnsurePreIssueHU definition.',1;

IF CHARINDEX(N'@Qr nvarchar(500)',@Definition)>0
BEGIN
    SET @Definition=REPLACE(@Definition,N'@Qr nvarchar(500)',N'@Qr nvarchar(850)');
    SET @HadOldWidth=1;
END;
IF CHARINDEX(N'LEN(@Qr)>120',@Definition)>0
BEGIN
    SET @Definition=REPLACE(@Definition,N'LEN(@Qr)>120',N'LEN(@Qr)>850');
    SET @ThrowStart=CHARINDEX(N'THROW 62514,',@Definition);
    SET @ThrowEnd=CHARINDEX(N',1;',@Definition,@ThrowStart);
    IF @ThrowStart=0 OR @ThrowEnd=0
        THROW 67707,N'Cannot safely update the legacy 62514 message.',1;
    SET @Definition=STUFF(@Definition,@ThrowStart,@ThrowEnd+3-@ThrowStart,
        N'THROW 62514,N''QR ComponentLot is empty or exceeds the 850-character HU QR limit.'',1;');
    SET @HadOldLimit=1;
END;
IF CHARINDEX(@LockOld,@Definition)>0
BEGIN
    SET @Definition=REPLACE(@Definition,@LockOld,@LockNew);
    SET @HadOldLock=1;
END;

IF CHARINDEX(N'@Qr nvarchar(850)',@Definition)=0
 OR CHARINDEX(N'LEN(@Qr)>850',@Definition)=0
 OR CHARINDEX(N'QR ComponentLot is empty or exceeds the 850-character HU QR limit.',@Definition)=0
 OR CHARINDEX(@LockNew,@Definition)=0
    THROW 67706,N'EnsurePreIssueHU definition differs from the known 338 shape or is only partly upgraded; review it manually.',1;

IF @HadOldWidth=1 OR @HadOldLimit=1 OR @HadOldLock=1
BEGIN
    IF CHARINDEX(N'CREATE PROCEDURE',@Definition)>0
        SET @Definition=STUFF(@Definition,CHARINDEX(N'CREATE PROCEDURE',@Definition),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
    EXEC sys.sp_executesql @Definition;
END;
GO

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLot_EnsurePreIssueHU TO MES_Operator;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='396')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('396',N'Accept FVN v3 Component PO QR in pre-issue HU helper');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='396';
GO
