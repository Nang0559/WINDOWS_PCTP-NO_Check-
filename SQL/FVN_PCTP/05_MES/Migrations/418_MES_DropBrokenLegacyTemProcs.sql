/* 418 (A1) - Xóa 2 proc tem cũ bị 380 DEFER. Kiểm tham chiếu bằng sys.sql_expression_dependencies + mã đã bỏ comment/chuỗi.
   Chuỗi chỉ được tính ở module có chạy SQL động. Sao lưu vào MES.FVN_Backup418 (KHÔNG đưa vào luồng rollback 380). Chạy lại được. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID(N'tempdb..#StripSql') IS NOT NULL DROP PROCEDURE #StripSql;
GO
/* Bỏ comment (kể cả lồng nhau); @KeepStrings=0 thì bỏ luôn chuỗi '...'. [..] và ".." giữ nguyên. */
CREATE PROCEDURE #StripSql @In nvarchar(max),@KeepStrings bit,@Out nvarchar(max) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @i int=1,@j int,@n int=DATALENGTH(@In)/2,@depth int,@c nchar(1),@d nchar(2),@end nchar(1);
    SET @Out=N'';
    WHILE @i<=@n
    BEGIN
        SELECT @c=SUBSTRING(@In,@i,1),@d=SUBSTRING(@In,@i,2);
        IF @d=N'--'
        BEGIN
            WHILE @i<=@n AND SUBSTRING(@In,@i,1)<>NCHAR(10) SET @i+=1;
            SET @Out+=N' ';
        END
        ELSE IF @d=N'/*'
        BEGIN
            SELECT @depth=1,@i=@i+2;
            WHILE @i<=@n AND @depth>0
            BEGIN
                SET @d=SUBSTRING(@In,@i,2);
                IF @d=N'/*' SELECT @depth+=1,@i+=2;
                ELSE IF @d=N'*/' SELECT @depth-=1,@i+=2;
                ELSE SET @i+=1;
            END;
            SET @Out+=N' ';
        END
        ELSE IF @c IN(N'''',N'[',N'"')
        BEGIN
            SELECT @end=CASE @c WHEN N'[' THEN N']' ELSE @c END,@j=@i+1;
            WHILE @j<=@n
            BEGIN
                IF SUBSTRING(@In,@j,1)<>@end SET @j+=1;
                ELSE IF SUBSTRING(@In,@j+1,1)=@end SET @j+=2;
                ELSE BREAK;
            END;
            SET @Out+=CASE WHEN @c=N'''' AND @KeepStrings=0 THEN N' ' ELSE SUBSTRING(@In,@i,@j-@i+1) END;
            SET @i=@j+1;
        END
        ELSE SELECT @Out=@Out+@c,@i=@i+1;
    END;
END;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67120,N'Migration 418 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='380') THROW 67121,N'Cần migration 380.',1;
IF OBJECT_ID(N'MES.FVN_Backup418',N'U') IS NULL
    CREATE TABLE MES.FVN_Backup418(ObjectName nvarchar(300) NOT NULL PRIMARY KEY,DefinitionBefore nvarchar(max) NULL,
        SavedAtUtc datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME());

DECLARE @D TABLE(Name nvarchar(300) NOT NULL,Bare sysname NOT NULL,ObjId int NULL);
INSERT @D(Name,Bare) VALUES(N'MES.usp_FVN_ComponentLot_IssueTem',N'usp_FVN_ComponentLot_IssueTem'),
                           (N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'usp_FVN_ComponentLot_SyncTemHandlingUnit');
UPDATE @D SET ObjId=OBJECT_ID(Name,N'P');
DECLARE @B TABLE(ModuleName nvarchar(300),Reason varchar(20),Bare sysname);

IF EXISTS(SELECT 1 FROM @D WHERE ObjId IS NOT NULL)
BEGIN
    INSERT @B
    SELECT CONCAT(OBJECT_SCHEMA_NAME(x.referencing_id),N'.',OBJECT_NAME(x.referencing_id)),'DEPENDENCY',d.Bare
    FROM sys.sql_expression_dependencies x JOIN @D d ON x.referenced_entity_name=d.Bare
    WHERE x.referencing_class=1 AND ISNULL(x.referenced_schema_name,N'MES')=N'MES'
      AND x.referencing_id NOT IN(SELECT ObjId FROM @D WHERE ObjId IS NOT NULL);

    INSERT @B SELECT CONCAT(SCHEMA_NAME(s.schema_id),N'.',s.name),'SYNONYM',d.Bare
    FROM sys.synonyms s JOIN @D d ON PARSENAME(s.base_object_name,1)=d.Bare;

    DECLARE @m int,@bare sysname,@def nvarchar(max),@noComment nvarchar(max),@code nvarchar(max),@flat nvarchar(max),@like nvarchar(400);
    DECLARE c CURSOR LOCAL STATIC FOR
        SELECT m.object_id,d.Bare,m.definition FROM sys.sql_modules m JOIN @D d ON CHARINDEX(d.Bare,m.definition)>0
        WHERE m.object_id NOT IN(SELECT ObjId FROM @D WHERE ObjId IS NOT NULL);
    OPEN c; FETCH NEXT FROM c INTO @m,@bare,@def;
    WHILE @@FETCH_STATUS=0
    BEGIN
        EXEC #StripSql @def,1,@noComment OUTPUT;
        EXEC #StripSql @def,0,@code OUTPUT;
        SET @like=N'%[^A-Za-z0-9_]'+REPLACE(@bare,N'_',N'[_]')+N'[^A-Za-z0-9_]%';
        SET @flat=REPLACE(REPLACE(REPLACE(REPLACE(UPPER(@code),N' ',N''),NCHAR(9),N''),NCHAR(13),N''),NCHAR(10),N'');
        IF N' '+@code+N' ' LIKE @like
            INSERT @B VALUES(CONCAT(OBJECT_SCHEMA_NAME(@m),N'.',OBJECT_NAME(@m)),'STATIC_CODE',@bare);
        ELSE IF (@flat LIKE N'%EXEC(%' OR @flat LIKE N'%EXECUTE(%' OR @flat LIKE N'%EXEC@%' OR @flat LIKE N'%EXECUTE@%' OR @flat LIKE N'%SP[_]EXECUTESQL%')
                AND N' '+@noComment+N' ' LIKE @like
            INSERT @B VALUES(CONCAT(OBJECT_SCHEMA_NAME(@m),N'.',OBJECT_NAME(@m)),'DYNAMIC_SQL',@bare);
        FETCH NEXT FROM c INTO @m,@bare,@def;
    END;
    CLOSE c; DEALLOCATE c;
END;
IF EXISTS(SELECT 1 FROM @B)
BEGIN
    SELECT DISTINCT ModuleName,Reason,Bare AS ReferencesProc FROM @B;
    THROW 67122,N'Còn module tham chiếu thật tới proc tem cũ (xem result set); không xóa.',1;
END;

BEGIN TRY
    BEGIN TRANSACTION;
    INSERT MES.FVN_Backup418(ObjectName,DefinitionBefore)
    SELECT d.Name,OBJECT_DEFINITION(d.ObjId) FROM @D d
    WHERE d.ObjId IS NOT NULL AND NOT EXISTS(SELECT 1 FROM MES.FVN_Backup418 b WHERE b.ObjectName=d.Name);

    IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_IssueTem',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLot_IssueTem;
    IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit;

    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='418')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('418',N'Drop broken legacy tem procedures');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
