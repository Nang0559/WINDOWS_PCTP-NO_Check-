/* Rollback 408: khoi phuc dinh nghia da sao luu. Chi dung khi ung dung da lui ve ban khong phat FVN3CF|/FVN3CW|. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 68190,N'Chi chay trong FVN_PCTP.',1;
BEGIN TRANSACTION;
DECLARE @Name nvarchar(300),@Def nvarchar(max),@P int,@Q int;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT b.ObjectName,b.DefinitionBefore FROM MES.FVN_Qr408Backup b
    WHERE b.BackupId=(SELECT MIN(x.BackupId) FROM MES.FVN_Qr408Backup x WHERE x.ObjectName=b.ObjectName);
OPEN c; FETCH NEXT FROM c INTO @Name,@Def;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @P=CHARINDEX(N'CREATE',UPPER(@Def));
    WHILE @P>0
    BEGIN
        SET @Q=@P+6;
        WHILE SUBSTRING(@Def,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
        IF UPPER(SUBSTRING(@Def,@Q,4)) IN(N'PROC',N'FUNC',N'TRIG') BREAK;
        SET @P=CHARINDEX(N'CREATE',UPPER(@Def),@P+6);
    END;
    IF @P>0 SET @Def=STUFF(@Def,@P,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
    FETCH NEXT FROM c INTO @Name,@Def;
END;
CLOSE c; DEALLOCATE c;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='408';
COMMIT TRANSACTION;
