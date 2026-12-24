/*
  Migration 405: accept the component reference QR  FVN3R|LabelId  in the SQL QR validator.
  The reference carries no content: ufn_FVN_QrV3Json returns NULL for it, so content validators
  (PO label issue / receipt) keep rejecting it. No data rewrite, no index/procedure change.
  Deploy BEFORE the application build that emits FVN3R. NOT EXECUTED: run on an isolated test DB first.
  Rollback: Rollback/405_ROLLBACK.sql
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68150,N'Migration 405 is restricted to FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='400')
    THROW 68151,N'Migration 400 must be ledgered before migration 405.',1;

BEGIN TRANSACTION;

DECLARE @Def nvarchar(max),@Anchor nvarchar(400),@Add nvarchar(max),@P int;

SET @Def=OBJECT_DEFINITION(OBJECT_ID(N'MES.ufn_FVN_QrV3Check',N'FN'));
IF @Def IS NULL THROW 68152,N'MES.ufn_FVN_QrV3Check is missing.',1;
IF CHARINDEX(N'FVN3R|',@Def)=0
BEGIN
    SET @Anchor=N'IF @Qr IS NULL OR LEN(@Qr)<5 OR LEN(@Qr)>850 RETURN 0;';
    SET @P=CHARINDEX(@Anchor,@Def);
    IF @P=0 THROW 68153,N'ufn_FVN_QrV3Check does not match the expected anchor.',1;
    SET @Add=N'
    IF LEFT(@Qr,6) COLLATE Latin1_General_BIN2=N''FVN3R|'' COLLATE Latin1_General_BIN2
    BEGIN
        DECLARE @RId nvarchar(850)=SUBSTRING(@Qr,7,850);
        IF DATALENGTH(@RId) NOT IN(52,72) RETURN 0;
        IF PATINDEX(N''%[^A-Za-z0-9]%'',REPLACE(@RId,N''-'',N'''') COLLATE Latin1_General_100_BIN2)>0 RETURN 0;
        IF @LabelId IS NOT NULL AND @RId COLLATE Latin1_General_100_BIN2<>CONVERT(nvarchar(36),@LabelId) COLLATE Latin1_General_100_BIN2 RETURN 0;
        RETURN 1;
    END;';
    SET @Def=STUFF(@Def,@P+LEN(@Anchor),0,@Add);
    SET @Def=STUFF(@Def,CHARINDEX(N'CREATE',@Def),6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END;

SET @Def=OBJECT_DEFINITION(OBJECT_ID(N'MES.ufn_FVN_QrV3Json',N'FN'));
IF @Def IS NULL THROW 68154,N'MES.ufn_FVN_QrV3Json is missing.',1;
IF CHARINDEX(N'FVN3R|',@Def)=0
BEGIN
    SET @Anchor=N'IF @Qr IS NULL OR MES.ufn_FVN_QrV3Check(@Qr,NULL)=0 RETURN NULL;';
    SET @P=CHARINDEX(@Anchor,@Def);
    IF @P=0 THROW 68155,N'ufn_FVN_QrV3Json does not match the expected anchor.',1;
    SET @Add=N'
    IF LEFT(@Qr,6) COLLATE Latin1_General_BIN2=N''FVN3R|'' COLLATE Latin1_General_BIN2 RETURN NULL;';
    SET @Def=STUFF(@Def,@P+LEN(@Anchor),0,@Add);
    SET @Def=STUFF(@Def,CHARINDEX(N'CREATE',@Def),6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END;

IF MES.ufn_FVN_QrV3Check(N'FVN3R|3f2504e0-4f89-11d3-9a0c-0305e82c3301','3f2504e0-4f89-11d3-9a0c-0305e82c3301')<>1
 OR MES.ufn_FVN_QrV3Check(N'FVN3R|3f2504e0-4f89-11d3-9a0c-0305e82c3301','00000000-0000-0000-0000-000000000001')<>0
 OR MES.ufn_FVN_QrV3Json(N'FVN3R|3f2504e0-4f89-11d3-9a0c-0305e82c3301') IS NOT NULL
    THROW 68156,N'Reference QR self-test failed.',1;

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='405')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('405',N'Accept FVN3R component reference QR');
COMMIT TRANSACTION;
GO
