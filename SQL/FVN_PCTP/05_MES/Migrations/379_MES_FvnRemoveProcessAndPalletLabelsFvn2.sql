/* 379 - Xóa tem công đoạn từng đơn vị (FVN2) và pallet linh kiện (FVN2) khỏi SQL (quyết định chủ dự án: xóa hẳn, một bộ tem thống nhất;
   UNIFIED_LABEL_STANDARD §1, §14 bước 2). Chạy TRƯỚC 380 (purge).
   1. Sửa 3 module KHÁC còn phụ thuộc, bằng cách cắt đúng đoạn theo mốc chuỗi trên ĐỊNH NGHĨA THẬT (OBJECT_DEFINITION), không ghi đè bằng bản chữ:
        - MES.usp_FVN_ProductionWorkflow_Transition: bỏ 2 kiểm tra tem công đoạn (đóng lệnh khi còn tem RESERVED/PRINTED; READY khi chưa chuẩn bị tem).
        - MES.usp_FVN_ComponentLabel_Reserve: chỉ còn giữ chỗ tem LOT; nhánh PALLET thành không-thao-tác.
        - MES.usp_FVN_LabelPrint_Request: bỏ subject COMPONENT_PALLET.
      Mốc không khớp đúng một lần (định nghĩa thật đã bị vá khác dự kiến) => THROW nêu thủ tục và mốc, TOÀN BỘ ROLLBACK, không đổi gì.
      Sau khi sửa, định nghĩa không được còn nhắc tên bảng FVN2 (THROW 66816).
   2. Quét mọi module còn lại: nếu còn module nào nhắc tới đối tượng sắp xóa => THROW 66817 kèm danh sách (không xóa gì).
   3. Xóa: trigger LabelGate, 4 thủ tục ProductionLabel_*, 3 thủ tục ComponentPO_Pallet*, ComponentPallet_Lots, 4 bảng
      (FVN_ProductionLabelEvent, FVN_ProductionLabel, FVN_ComponentPalletLabelHistory, FVN_ComponentPallet). DỮ LIỆU CÁC BẢNG BỊ XÓA.
   Định nghĩa trước khi sửa/xóa lưu ở MES.FVN_Purge379Backup (ObjectKind 'procedit' = bản trước khi sửa). Rollback/379_ROLLBACK.sql.
   KHÔNG sửa C#: các lời gọi thủ tục đã xóa trong ProductionExecutionRepository, ComponentPalletLabel... phải gỡ cùng đợt.
   SQL Server 2016 RTM, không CREATE OR ALTER. Yêu cầu 378. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66810,N'Migration 379 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='378') THROW 66811,N'Cần migration 378 trước 379.',1;
GO
IF OBJECT_ID(N'MES.FVN_Purge379Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_Purge379Backup
    (
        BackupId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_Purge379Backup PRIMARY KEY,
        ObjectName nvarchar(300) NOT NULL,
        ObjectKind nvarchar(12) NOT NULL,
        DefinitionBefore nvarchar(max) NULL,
        SavedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_Purge379Backup_At DEFAULT SYSUTCDATETIME()
    );
GO
GO
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='379')
BEGIN
    PRINT N'Migration 379 đã áp dụng; bỏ qua.';
    RETURN;
END;
BEGIN TRY
    BEGIN TRANSACTION;

    /* ---------- 1. Sửa module phụ thuộc theo mốc chuỗi trên định nghĩa thật ---------- */
    DECLARE @Mod TABLE(Module nvarchar(300) NOT NULL PRIMARY KEY,Forbid nvarchar(100) NOT NULL);
    INSERT @Mod(Module,Forbid) VALUES
        (N'MES.usp_FVN_ProductionWorkflow_Transition',N'FVN_ProductionLabel'),
        (N'MES.usp_FVN_ComponentLabel_Reserve',N'FVN_ComponentPallet'),
        (N'MES.usp_FVN_LabelPrint_Request',N'FVN_ComponentPallet');
    /* Mốc là chuỗi MỘT DÒNG (không phụ thuộc CRLF/LF). Thay từ đầu mốc StartM tới hết mốc EndM bằng Repl. */
    DECLARE @Edit TABLE(Seq int NOT NULL PRIMARY KEY,Module nvarchar(300) NOT NULL,StartM nvarchar(400) NOT NULL,EndM nvarchar(400) NOT NULL,Repl nvarchar(max) NOT NULL);
    INSERT @Edit(Seq,Module,StartM,EndM,Repl) VALUES
        (1,N'MES.usp_FVN_ProductionWorkflow_Transition',
            N'IF @ToStatus=50 AND EXISTS(SELECT 1 FROM MES.FVN_ProductionLabel l',
            N'THROW 53619,''Void or apply every unused printed/reserved label before closing the order.'',1;',
            N'/* 379: tem công đoạn FVN2 đã bị xóa; không còn kiểm tra tem khi đóng lệnh. */'),
        (2,N'MES.usp_FVN_ProductionWorkflow_Transition',
            N'IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionLabel WHERE ProductionLotId=@EntityId',
            N'THROW 53623,''Prepare per-unit labels for this operation before READY.'',1;',
            N'/* 379: tem công đoạn FVN2 đã bị xóa; không còn bắt chuẩn bị tem trước READY. */'),
        (3,N'MES.usp_FVN_ComponentLabel_Reserve',
            N'@TargetKind NOT IN(''LOT'',''PALLET'')',
            N'@TargetKind NOT IN(''LOT'',''PALLET'')',
            N'@TargetKind NOT IN(''LOT'')'),
        (4,N'MES.usp_FVN_ComponentLabel_Reserve',
            N'SELECT ''PALLET'',i.TargetId,@PurchaseOrderId,@Token,@ClaimedBy,@Now,DATEADD(MINUTE,@TtlMinutes,@Now)',
            N'k.TargetKind=''PALLET'' AND k.TargetId=i.TargetId);',
            N'SELECT ''PALLET'',i.TargetId,@PurchaseOrderId,@Token,@ClaimedBy,@Now,DATEADD(MINUTE,@TtlMinutes,@Now) FROM @Ids i WHERE 1=0; /* 379: pallet FVN2 đã bị xóa */'),
        (5,N'MES.usp_FVN_LabelPrint_Request',
            N'''HU'',''COMPONENT_PALLET'',''PRODUCTION_ORDER_LABEL''',
            N'''HU'',''COMPONENT_PALLET'',''PRODUCTION_ORDER_LABEL''',
            N'''HU'',''PRODUCTION_ORDER_LABEL'''),
        (6,N'MES.usp_FVN_LabelPrint_Request',
            N'IF EXISTS(SELECT 1 FROM MES.FVN_ComponentPallet WHERE ComponentPalletId=@LabelSubjectId AND QrPayload=@QrPayload) SET @Valid=1;',
            N'IF EXISTS(SELECT 1 FROM MES.FVN_ComponentPallet WHERE ComponentPalletId=@LabelSubjectId AND QrPayload=@QrPayload) SET @Valid=1;',
            N'SET @Valid=0; /* 379: pallet FVN2 đã bị xóa */'),
        (7,N'MES.usp_FVN_LabelPrint_Request',
            N'AND EXISTS(SELECT 1 FROM MES.FVN_ComponentPalletLabelHistory',
            N'SET @LegacyPrinted=1;',
            N'AND 1=0 SET @LegacyPrinted=1;');

    DECLARE @m nvarchar(300),@f nvarchar(100),@def nvarchar(max),@id int,@seq int,@sm nvarchar(400),@em nvarchar(400),
            @rp nvarchar(max),@s int,@e int,@pp int,@cp int,@msg nvarchar(2000);
    DECLARE mc CURSOR LOCAL FAST_FORWARD FOR SELECT Module,Forbid FROM @Mod ORDER BY Module;
    OPEN mc; FETCH NEXT FROM mc INTO @m,@f;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @id=OBJECT_ID(@m,N'P');
        IF @id IS NULL
        BEGIN SET @msg=CONCAT(N'Không thấy thủ tục ',@m,N'.'); THROW 66812,@msg,1; END;
        SET @def=OBJECT_DEFINITION(@id);
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_Purge379Backup WHERE ObjectName=@m AND ObjectKind=N'procedit')
            INSERT MES.FVN_Purge379Backup(ObjectName,ObjectKind,DefinitionBefore) VALUES(@m,N'procedit',@def);

        SET @seq=(SELECT MIN(Seq) FROM @Edit WHERE Module=@m);
        WHILE @seq IS NOT NULL
        BEGIN
            SELECT @sm=StartM,@em=EndM,@rp=Repl FROM @Edit WHERE Seq=@seq;
            SET @s=CHARINDEX(@sm COLLATE Latin1_General_100_BIN2,@def COLLATE Latin1_General_100_BIN2);
            IF @s=0
            BEGIN
                SET @msg=CONCAT(N'379 DỪNG: không thấy mốc sửa #',@seq,N' trong ',@m,N' (định nghĩa thật khác dự kiến). Mốc: ',LEFT(@sm,160));
                THROW 66813,@msg,1;
            END;
            IF CHARINDEX(@sm COLLATE Latin1_General_100_BIN2,@def COLLATE Latin1_General_100_BIN2,@s+1)>0
            BEGIN
                SET @msg=CONCAT(N'379 DỪNG: mốc sửa #',@seq,N' xuất hiện nhiều lần trong ',@m,N'. Mốc: ',LEFT(@sm,160));
                THROW 66814,@msg,1;
            END;
            SET @e=CHARINDEX(@em COLLATE Latin1_General_100_BIN2,@def COLLATE Latin1_General_100_BIN2,@s);
            IF @e=0
            BEGIN
                SET @msg=CONCAT(N'379 DỪNG: không thấy mốc kết thúc của sửa #',@seq,N' trong ',@m,N'. Mốc: ',LEFT(@em,160));
                THROW 66815,@msg,1;
            END;
            SET @def=STUFF(@def,@s,@e+LEN(@em)-@s,@rp);
            SET @seq=(SELECT MIN(Seq) FROM @Edit WHERE Module=@m AND Seq>@seq);
        END;

        IF CHARINDEX(@f COLLATE Latin1_General_100_BIN2,@def COLLATE Latin1_General_100_BIN2)>0
        BEGIN
            SET @msg=CONCAT(N'379 DỪNG: ',@m,N' vẫn còn nhắc ',@f,N' sau khi sửa (còn chỗ dùng ngoài các mốc đã biết).');
            THROW 66816,@msg,1;
        END;
        SET @pp=PATINDEX(N'%[Pp][Rr][Oo][Cc]%',@def); SET @cp=PATINDEX(N'%[Cc][Rr][Ee][Aa][Tt][Ee]%',@def);
        IF @cp>0 AND @cp<@pp SET @def=STUFF(@def,@cp,6,N'ALTER');
        EXEC sys.sp_executesql @def;
        FETCH NEXT FROM mc INTO @m,@f;
    END;
    CLOSE mc; DEALLOCATE mc;

    /* ---------- 2. Đối tượng sẽ xóa và quét module còn phụ thuộc ---------- */
    DECLARE @Drop TABLE(Seq int NOT NULL PRIMARY KEY,Kind varchar(10) NOT NULL,Name nvarchar(300) NOT NULL,ObjId int NULL,Bare sysname NULL);
    INSERT @Drop(Seq,Kind,Name) VALUES
        (1,'trigger',N'MES.tr_FVN_ProductionOperationExecution_LabelGate'),
        (2,'proc',N'MES.usp_FVN_ProductionLabel_Prepare'),
        (3,'proc',N'MES.usp_FVN_ProductionLabel_Print'),
        (4,'proc',N'MES.usp_FVN_ProductionLabel_Apply'),
        (5,'proc',N'MES.usp_FVN_ProductionLabel_Void'),
        (6,'proc',N'MES.usp_FVN_ComponentPO_PalletBuild'),
        (7,'proc',N'MES.usp_FVN_ComponentPO_PalletData'),
        (8,'proc',N'MES.usp_FVN_ComponentPO_PalletLabelLog'),
        (9,'proc',N'MES.usp_FVN_ComponentPallet_Lots'),
        (10,'table',N'MES.FVN_ProductionLabelEvent'),
        (11,'table',N'MES.FVN_ProductionLabel'),
        (12,'table',N'MES.FVN_ComponentPalletLabelHistory'),
        (13,'table',N'MES.FVN_ComponentPallet');
    UPDATE d SET ObjId=OBJECT_ID(d.Name),Bare=PARSENAME(d.Name,1) FROM @Drop d;
    DELETE @Drop WHERE ObjId IS NULL;

    CREATE TABLE #Dep(ModuleName nvarchar(300) NOT NULL,ReferencesObject sysname NOT NULL);
    INSERT #Dep(ModuleName,ReferencesObject)
    SELECT DISTINCT SCHEMA_NAME(o.schema_id)+N'.'+o.name,d.Bare
    FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id CROSS JOIN @Drop d
    WHERE o.is_ms_shipped=0 AND o.object_id NOT IN(SELECT ObjId FROM @Drop)
      AND (m.definition LIKE N'%'+REPLACE(d.Bare,N'_',N'\_')+N'[^A-Za-z0-9_]%' ESCAPE N'\'
           OR RIGHT(m.definition,LEN(d.Bare))=d.Bare);
    IF EXISTS(SELECT 1 FROM #Dep)
    BEGIN
        SELECT ModuleName,ReferencesObject FROM #Dep ORDER BY ModuleName,ReferencesObject;
        THROW 66817,N'379 DỪNG: còn module SQL khác nhắc tới tem công đoạn/pallet linh kiện FVN2 (danh sách ở result set trên). Gỡ chúng trước.',1;
    END;

    /* ---------- 3. Sao lưu rồi xóa ---------- */
    INSERT MES.FVN_Purge379Backup(ObjectName,ObjectKind,DefinitionBefore)
    SELECT d.Name,d.Kind,OBJECT_DEFINITION(d.ObjId) FROM @Drop d
    WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_Purge379Backup b WHERE b.ObjectName=d.Name AND b.ObjectKind=d.Kind);

    DECLARE @sql nvarchar(max),@n nvarchar(300),@k varchar(10);
    DECLARE fk CURSOR LOCAL FAST_FORWARD FOR
        SELECT N'ALTER TABLE '+QUOTENAME(SCHEMA_NAME(pt.schema_id))+N'.'+QUOTENAME(pt.name)+N' DROP CONSTRAINT '+QUOTENAME(f.name)
        FROM sys.foreign_keys f JOIN sys.tables pt ON pt.object_id=f.parent_object_id
        WHERE f.referenced_object_id IN(SELECT ObjId FROM @Drop WHERE Kind='table')
          AND f.parent_object_id NOT IN(SELECT ObjId FROM @Drop WHERE Kind='table');
    OPEN fk; FETCH NEXT FROM fk INTO @sql;
    WHILE @@FETCH_STATUS=0 BEGIN EXEC sys.sp_executesql @sql; FETCH NEXT FROM fk INTO @sql; END;
    CLOSE fk; DEALLOCATE fk;

    DECLARE dc CURSOR LOCAL FAST_FORWARD FOR
        SELECT Name,Kind FROM @Drop ORDER BY CASE Kind WHEN 'trigger' THEN 1 WHEN 'proc' THEN 2 ELSE 3 END,Seq;
    OPEN dc; FETCH NEXT FROM dc INTO @n,@k;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @sql=CASE @k WHEN 'trigger' THEN N'DROP TRIGGER ' WHEN 'proc' THEN N'DROP PROCEDURE ' ELSE N'DROP TABLE ' END+@n;
        EXEC sys.sp_executesql @sql;
        FETCH NEXT FROM dc INTO @n,@k;
    END;
    CLOSE dc; DEALLOCATE dc;

    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('379',N'FVN remove FVN2 process labels and component pallets; strip 3 dependent modules');
    COMMIT TRANSACTION;
    SELECT Kind,Name FROM @Drop ORDER BY Seq;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
