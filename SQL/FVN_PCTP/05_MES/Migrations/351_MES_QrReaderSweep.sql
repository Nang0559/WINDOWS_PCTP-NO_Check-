/* 351 - Đưa các READER SQL đang hard-code 'FVN-HU:' sang chấp nhận cả FVNFG| (tiền tố thành phẩm mới), để bật FVNFG| không làm hỏng reader.
   Chỉ thay hai dạng so khớp tiền tố trong định nghĩa đang chạy (mỗi module, mọi lần xuất hiện), không đụng logic khác:
     h.QrPayload LIKE N'FVN-HU:%'      -> (h.QrPayload LIKE N'FVN-HU:%' OR h.QrPayload LIKE N'FVNFG|%')
     LEFT(@QrPayload,7)=N'FVN-HU:'     -> (LEFT(@QrPayload,7)=N'FVN-HU:' OR LEFT(@QrPayload,6)=N'FVNFG|')
   Module có dạng khác (alias bảng khác, SUBSTRING...) KHÔNG bị đoán: được liệt kê ở cuối để vá tay (Diagnostics/351_QR_READER_SWEEP_READONLY.sql).
   Đã vá được đánh dấu /* 351 */; chạy lại an toàn. SQL Server 2016. Rollback: Rollback/351_ROLLBACK.sql (khôi phục từ bảng sao lưu). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65100,N'Migration 351 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='350') THROW 65101,N'Cần migration 350 trước 351.',1;
GO
IF OBJECT_ID(N'MES.FVN_QrReaderSweepBackup',N'U') IS NULL
    CREATE TABLE MES.FVN_QrReaderSweepBackup
    (
        ModuleName sysname NOT NULL, ObjectType char(2) NOT NULL, DefinitionBefore nvarchar(max) NOT NULL,
        BackedUpAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_QrReaderSweepBackup_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT PK_FVN_QrReaderSweepBackup PRIMARY KEY(ModuleName)
    );
GO
DECLARE @mods TABLE(ObjectId int PRIMARY KEY, ModuleName sysname, ObjType char(2));
INSERT @mods
SELECT o.object_id,s.name+N'.'+o.name,RTRIM(o.type)
FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id JOIN sys.schemas s ON s.schema_id=o.schema_id
WHERE o.type IN('P','V','FN','IF','TF','TR') AND m.definition LIKE N'%FVN-HU:%' AND m.definition NOT LIKE N'%/* 351 */%'
  AND o.name NOT IN(N'usp_FVN_HandlingUnitOperation_CreateOutput',N'usp_FVN_ComponentLot_SyncTemHandlingUnit',N'usp_FVN_HandlingUnit_AllocateQr');
DECLARE @id int,@name sysname,@t char(2),@def nvarchar(max),@new nvarchar(max),@pos int,@patched int=0,@skipped int=0,@failed int=0;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT ObjectId,ModuleName,ObjType FROM @mods ORDER BY ModuleName;
OPEN c; FETCH NEXT FROM c INTO @id,@name,@t;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @def=OBJECT_DEFINITION(@id);
    SET @new=REPLACE(@def,N'h.QrPayload LIKE N''FVN-HU:%''',N'(h.QrPayload LIKE N''FVN-HU:%'' OR h.QrPayload LIKE N''FVNFG|%'')');
    SET @new=REPLACE(@new,N'LEFT(@QrPayload,7)=N''FVN-HU:''',N'(LEFT(@QrPayload,7)=N''FVN-HU:'' OR LEFT(@QrPayload,6)=N''FVNFG|'')');
    IF @new=@def BEGIN SET @skipped+=1; FETCH NEXT FROM c INTO @id,@name,@t; CONTINUE; END;
    SET @pos=CHARINDEX(N'ALTER',UPPER(LEFT(@new,400)));
    IF @pos=0
    BEGIN
        SET @pos=CHARINDEX(N'CREATE',UPPER(LEFT(@new,400)));
        IF @pos=0 BEGIN SET @skipped+=1; FETCH NEXT FROM c INTO @id,@name,@t; CONTINUE; END;
        SET @new=STUFF(@new,@pos,6,N'ALTER');
    END;
    SET @new=@new+NCHAR(13)+NCHAR(10)+N'/* 351 */';
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_QrReaderSweepBackup WHERE ModuleName=@name)
        INSERT MES.FVN_QrReaderSweepBackup(ModuleName,ObjectType,DefinitionBefore) VALUES(@name,@t,@def);
    BEGIN TRY
        EXEC sys.sp_executesql @new;
        SET @patched+=1;
    END TRY
    BEGIN CATCH
        SET @failed+=1;
        PRINT CONCAT(N'351: KHÔNG vá được ',@name,N': ',ERROR_MESSAGE());
    END CATCH;
    FETCH NEXT FROM c INTO @id,@name,@t;
END;
CLOSE c; DEALLOCATE c;
SELECT @patched AS ModulesPatched,@skipped AS ModulesWithoutKnownPattern,@failed AS ModulesFailed;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='351')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('351',N'Sweep SQL readers to accept FVNFG|');
GO
/* Còn lại cần xem tay (không được bật FVNFG| khi danh sách này còn module reader): */
SELECT s.name+N'.'+o.name AS RemainingModule,o.type_desc
FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id JOIN sys.schemas s ON s.schema_id=o.schema_id
WHERE m.definition LIKE N'%FVN-HU:%' AND m.definition NOT LIKE N'%/* 351 */%'
  AND o.name NOT IN(N'usp_FVN_HandlingUnitOperation_CreateOutput',N'usp_FVN_ComponentLot_SyncTemHandlingUnit',N'usp_FVN_HandlingUnit_AllocateQr')
ORDER BY 1;
GO
