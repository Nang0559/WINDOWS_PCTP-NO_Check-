/* 379 - Xóa tem công đoạn từng đơn vị (FVN2) và pallet linh kiện (FVN2) khỏi SQL (quyết định chủ dự án: xóa hẳn, một bộ tem thống nhất;
   UNIFIED_LABEL_STANDARD §1, §14 bước 2). Chạy TRƯỚC 380 (purge).
   1. Sửa 3 module KHÁC còn phụ thuộc, bằng cách cắt đúng đoạn theo mốc chuỗi trên ĐỊNH NGHĨA THẬT (OBJECT_DEFINITION), không ghi đè bằng bản chữ:
        - MES.usp_FVN_ProductionWorkflow_Transition: bỏ 2 kiểm tra tem công đoạn (đóng lệnh khi còn tem RESERVED/PRINTED; READY khi chưa chuẩn bị tem).
        - MES.usp_FVN_ComponentLabel_Reserve: chỉ còn giữ chỗ tem LOT; nhánh PALLET thành không-thao-tác.
        - MES.usp_FVN_LabelPrint_Request: bỏ subject COMPONENT_PALLET.
      v2: KIỂM TRA TRƯỚC, GOM MỌI VẤN ĐỀ. Mốc không khớp đúng một lần, module còn nhắc FVN2 sau khi cắt, module khác còn phụ thuộc đối tượng sắp xóa
      => MỘT result set liệt kê hết (Kind/Module/Detail kèm đoạn định nghĩa thật) rồi THROW 66819; CHƯA GHI GÌ. (v1 dừng ở lỗi đầu tiên: 66812-66817.)
   2. Quét mọi module còn lại: gộp vào bước kiểm tra trước (DEPENDENT_MODULE).
   v3: MES.tr_FVN_HULabelPrint_QrSnapshot (296) nhắc FVN_ComponentPallet (và FVN_ProductionOrderLabel / *LotCombine, sẽ bị xóa ở 380/382) nên 379 v2 dừng ở DEPENDENT_MODULE.
      v3 VIẾT LẠI trigger này (định nghĩa 296 không bị migration nào vá sau đó): chỉ còn kiểm QR snapshot cho chủ thể HU và FG_OUTPUT_PALLET;
      INSERT chủ thể in khác (COMPONENT_PALLET, PRODUCTION_ORDER_LABEL, COMPONENT_LOT_COMBINE, FG_LOT_COMBINE) bị chặn THROW 59611. Bản cũ lưu ở MES.FVN_Purge379Backup (ObjectKind 'trigedit').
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
    /* Kiểm tra điều kiện NGAY TRONG khối TRY: THROW ở batch riêng không chặn được các batch sau khi chạy cả file. */
    IF DB_NAME()<>N'FVN_PCTP' THROW 66810,N'Migration 379 chỉ chạy trong FVN_PCTP.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='378') THROW 66811,N'Cần migration 378 trước 379.',1;
    BEGIN TRANSACTION;

    /* ---------- 1. KIỂM TRA TRƯỚC, KHÔNG GHI GÌ: gom MỌI vấn đề (mốc lệch, còn nhắc FVN2, module phụ thuộc) vào một result set ---------- */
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

    DECLARE @Work TABLE(Module nvarchar(300) NOT NULL PRIMARY KEY,Forbid nvarchar(100) NOT NULL,Def nvarchar(max) NULL);
    DECLARE @Problem TABLE(Seq int IDENTITY(1,1) NOT NULL PRIMARY KEY,Kind varchar(24) NOT NULL,Module nvarchar(300) NULL,Detail nvarchar(2000) NULL);
    DECLARE @m nvarchar(300),@def nvarchar(max),@seq int,@sm nvarchar(400),@em nvarchar(400),@rp nvarchar(max),
            @s int,@e int,@h int,@pp int,@cp int,@msg nvarchar(2000),@f nvarchar(100);

    INSERT @Work(Module,Forbid,Def) SELECT x.Module,x.Forbid,OBJECT_DEFINITION(OBJECT_ID(x.Module,N'P')) FROM @Mod x;
    INSERT @Problem(Kind,Module,Detail)
    SELECT 'MODULE_MISSING',Module,N'Không thấy thủ tục hoặc không đọc được định nghĩa.' FROM @Work WHERE Def IS NULL;

    DECLARE ec CURSOR LOCAL FAST_FORWARD FOR
        SELECT e.Seq,e.Module,e.StartM,e.EndM,e.Repl FROM @Edit e JOIN @Work w ON w.Module=e.Module WHERE w.Def IS NOT NULL ORDER BY e.Module,e.Seq;
    OPEN ec; FETCH NEXT FROM ec INTO @seq,@m,@sm,@em,@rp;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SELECT @def=Def FROM @Work WHERE Module=@m;
        SET @s=CHARINDEX(@sm COLLATE Latin1_General_100_BIN2,@def COLLATE Latin1_General_100_BIN2);
        IF @s=0
        BEGIN
            SET @h=CHARINDEX(LEFT(@sm,30) COLLATE Latin1_General_100_BIN2,@def COLLATE Latin1_General_100_BIN2);
            INSERT @Problem(Kind,Module,Detail) VALUES('EDIT_START_NOT_FOUND',@m,
                CONCAT(N'Mốc #',@seq,N' không thấy. Mốc: ',LEFT(@sm,200),
                       CASE WHEN @h>0 THEN N' | Định nghĩa thật tại đó: '+SUBSTRING(@def,@h,300) ELSE N' | Không thấy cả 30 ký tự đầu của mốc.' END));
        END
        ELSE IF CHARINDEX(@sm COLLATE Latin1_General_100_BIN2,@def COLLATE Latin1_General_100_BIN2,@s+1)>0
            INSERT @Problem(Kind,Module,Detail) VALUES('EDIT_START_MULTIPLE',@m,CONCAT(N'Mốc #',@seq,N' xuất hiện nhiều lần. Mốc: ',LEFT(@sm,200)));
        ELSE
        BEGIN
            SET @e=CHARINDEX(@em COLLATE Latin1_General_100_BIN2,@def COLLATE Latin1_General_100_BIN2,@s);
            IF @e=0
                INSERT @Problem(Kind,Module,Detail) VALUES('EDIT_END_NOT_FOUND',@m,
                    CONCAT(N'Mốc #',@seq,N' tìm thấy đầu nhưng không thấy mốc kết thúc: ',LEFT(@em,200),N' | Từ mốc đầu: ',SUBSTRING(@def,@s,400)));
            ELSE
                UPDATE @Work SET Def=STUFF(@def,@s,@e+LEN(@em)-@s,@rp) WHERE Module=@m;
        END;
        FETCH NEXT FROM ec INTO @seq,@m,@sm,@em,@rp;
    END;
    CLOSE ec; DEALLOCATE ec;

    /* Sau khi cắt, module không được còn nhắc đối tượng sẽ xóa. */
    INSERT @Problem(Kind,Module,Detail)
    SELECT 'STILL_REFERENCES_DROPPED',w.Module,
           CONCAT(N'Còn nhắc ',w.Forbid,N' tại: ',SUBSTRING(w.Def,CASE WHEN p.Pos>80 THEN p.Pos-80 ELSE 1 END,300))
    FROM @Work w CROSS APPLY(SELECT CHARINDEX(w.Forbid COLLATE Latin1_General_100_BIN2,w.Def COLLATE Latin1_General_100_BIN2) AS Pos) p
    WHERE w.Def IS NOT NULL AND p.Pos>0;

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

    /* Module KHÁC (không phải 3 module đang được sửa, không nằm trong danh sách xóa) còn nhắc tới đối tượng sắp xóa. */
    INSERT @Problem(Kind,Module,Detail)
    SELECT DISTINCT 'DEPENDENT_MODULE',SCHEMA_NAME(o.schema_id)+N'.'+o.name,CONCAT(N'Còn nhắc ',d.Bare)
    FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id CROSS JOIN @Drop d
    WHERE o.is_ms_shipped=0 AND o.object_id NOT IN(SELECT ObjId FROM @Drop)
      AND SCHEMA_NAME(o.schema_id)+N'.'+o.name NOT IN(SELECT Module FROM @Mod)
      AND SCHEMA_NAME(o.schema_id)+N'.'+o.name<>N'MES.tr_FVN_HULabelPrint_QrSnapshot'   /* được VIẾT LẠI ở bước 2 */
      AND (m.definition LIKE N'%'+REPLACE(d.Bare,N'_',N'\_')+N'[^A-Za-z0-9_]%' ESCAPE N'\'
           OR RIGHT(m.definition,LEN(d.Bare))=d.Bare);

    IF EXISTS(SELECT 1 FROM @Problem)
    BEGIN
        SELECT Seq,Kind,Module,Detail FROM @Problem ORDER BY Seq;
        SET @msg=CONCAT(N'379 DỪNG: ',(SELECT COUNT(*) FROM @Problem),N' vấn đề (chi tiết ở result set trên). CHƯA GHI GÌ vào DB.');
        THROW 66819,@msg,1;
    END;

    /* ---------- 2. Đã sạch: ghi định nghĩa mới của 3 module (sao lưu bản trước) ---------- */
    INSERT MES.FVN_Purge379Backup(ObjectName,ObjectKind,DefinitionBefore)
    SELECT x.Module,N'procedit',OBJECT_DEFINITION(OBJECT_ID(x.Module,N'P')) FROM @Work x
    WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_Purge379Backup b WHERE b.ObjectName=x.Module AND b.ObjectKind=N'procedit');

    DECLARE wc CURSOR LOCAL FAST_FORWARD FOR SELECT Module,Def FROM @Work ORDER BY Module;
    OPEN wc; FETCH NEXT FROM wc INTO @m,@def;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @pp=PATINDEX(N'%[Pp][Rr][Oo][Cc]%',@def); SET @cp=PATINDEX(N'%[Cc][Rr][Ee][Aa][Tt][Ee]%',@def);
        IF @cp>0 AND @cp<@pp SET @def=STUFF(@def,@cp,6,N'ALTER');
        EXEC sys.sp_executesql @def;
        FETCH NEXT FROM wc INTO @m,@def;
    END;
    CLOSE wc; DEALLOCATE wc;

    /* ---------- 2b. Viết lại trigger QR snapshot của tem in (chỉ HU + FG_OUTPUT_PALLET) ---------- */
    IF OBJECT_ID(N'MES.tr_FVN_HULabelPrint_QrSnapshot',N'TR') IS NOT NULL
    BEGIN
        INSERT MES.FVN_Purge379Backup(ObjectName,ObjectKind,DefinitionBefore)
        SELECT N'MES.tr_FVN_HULabelPrint_QrSnapshot',N'trigedit',OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_HULabelPrint_QrSnapshot',N'TR'))
        WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_Purge379Backup b WHERE b.ObjectName=N'MES.tr_FVN_HULabelPrint_QrSnapshot' AND b.ObjectKind=N'trigedit');

        DROP TRIGGER MES.tr_FVN_HULabelPrint_QrSnapshot;
        DECLARE @trg nvarchar(max)=N'CREATE TRIGGER MES.tr_FVN_HULabelPrint_QrSnapshot
ON MES.FVN_HandlingUnitLabelPrint
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    /* 379: một bộ tem FVN v3. Chỉ HU và phiếu pallet thành phẩm; chủ thể in cũ không còn được tạo mới (dòng lịch sử cũ vẫn UPDATE được). */
    IF EXISTS(SELECT 1 FROM inserted i
              WHERE i.LabelSubjectType NOT IN(''HU'',''FG_OUTPUT_PALLET'')
                AND NOT EXISTS(SELECT 1 FROM deleted d WHERE d.LabelPrintId=i.LabelPrintId))
        THROW 59611,N''Chủ thể in tem này đã bị loại bỏ. Chỉ in tem HU (QR FVN v3) hoặc FG_OUTPUT_PALLET.'',1;

    IF EXISTS
    (
        SELECT 1 FROM inserted i
        WHERE
          (i.LabelSubjectType=''HU'' AND NOT EXISTS
             (SELECT 1 FROM MES.FVN_HandlingUnit h
              WHERE h.HandlingUnitId=i.LabelSubjectId AND h.HandlingUnitId=i.HandlingUnitId
                AND h.QrPayload=i.QrPayloadSnapshot))
          OR (i.LabelSubjectType=''FG_OUTPUT_PALLET'' AND NOT EXISTS
             (SELECT 1 FROM MES.FVN_ProductionOutputPallet p
              WHERE p.PalletId=i.LabelSubjectId AND p.QrPayload=i.QrPayloadSnapshot))
    )
        THROW 59610,N''QR snapshot không khớp định danh nguồn. Không được tạo QR mới khi in lại.'',1;

    IF EXISTS
    (
        SELECT 1 FROM inserted i
        JOIN MES.FVN_HandlingUnitLabelPrint p ON p.LabelPrintId=i.ReplacesLabelPrintId
        WHERE p.LabelSubjectType<>i.LabelSubjectType
           OR p.LabelSubjectId<>i.LabelSubjectId
           OR p.QrPayloadSnapshot<>i.QrPayloadSnapshot
    )
        THROW 59671,N''Tem thay thế phải thuộc cùng định danh và giữ nguyên QR.'',1;
END';
        EXEC sys.sp_executesql @trg;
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
    VALUES('379',N'FVN remove FVN2 process labels and component pallets; strip 3 dependent modules; rewrite HU label print QR trigger');
    COMMIT TRANSACTION;
    SELECT Kind,Name FROM @Drop ORDER BY Seq;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
