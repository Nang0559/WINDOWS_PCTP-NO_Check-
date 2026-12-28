/* Rollback 380: tạo lại MODULE (trigger/view/proc/function) từ MES.FVN_Purge379Backup. BẢNG VÀ DỮ LIỆU ĐÃ XÓA KHÔNG KHÔI PHỤC được.
   Không dùng transaction chung: mỗi CREATE là một đơn vị độc lập, lỗi một module không làm mất module khác.
   Chỉ khôi phục module thuộc danh sách của 380; loại IssueTem/SyncTem (proc hỏng, 418). Chạy lại được khi còn FAILED / MISSING_DEP. */
SET NOCOUNT ON; SET XACT_ABORT OFF; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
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
SET XACT_ABORT OFF;
IF @@TRANCOUNT>0 THROW 66803,N'Không chạy rollback 380 bên trong transaction ngoài.',1;
IF DB_NAME()<>N'FVN_PCTP' THROW 66800,N'Rollback 380 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='380') THROW 66801,N'Migration 380 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_Purge379Backup',N'U') IS NULL THROW 66802,N'Thiếu MES.FVN_Purge379Backup.',1;

DECLARE @Allow TABLE(Name nvarchar(300) NOT NULL PRIMARY KEY);
INSERT @Allow(Name) VALUES
    (N'MES.tr_FVN_MaterialLot_NoMergedPrefix'),(N'MES.tr_FVN_MergedLot_NoRealLotClash'),
    (N'MES.vw_FVN_LotTemLedger'),(N'MES.vw_FVN_HandlingUnitLegacyEvidence'),
    (N'MES.usp_FVN_Tem_NextTemNo'),(N'MES.usp_FVN_ComponentLot_NextTemNo'),
    (N'MES.usp_FVN_HandlingUnit_AllocateQr'),(N'MES.usp_FVN_MergedLot_Issue'),
    (N'dbo.usp_FVN_QrPrefix_SetEmit'),(N'MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit'),
    (N'MES.usp_FVN_HandlingUnit_ReclassifyLegacy'),(N'MES.usp_FVN_HandlingUnit_SetLegacyTransformMode'),
    (N'MES.usp_FVN_LabelPrint_RegisterLegacyComponentCombine'),(N'MES.ufn_FVN_BuildTemQr'),
    (N'dbo.ufn_FVN_QrKind'),(N'MES.ufn_FVN_HandlingUnitLabelMerge'),
    (N'MES.tr_FVN_ComponentLotCombine_Retired'),(N'MES.tr_FVN_ComponentLotCombine_LegacyGuard'),
    (N'MES.tr_FVN_ComponentLotCombineLine_Immutable'),(N'MES.tr_FVN_FgLotCombine_LegacyGuard'),
    (N'MES.tr_FVN_HuSplitMerge_LegacyGuard'),(N'MES.tr_FVN_HuFeatureFlag_LegacyModeLocked'),
    (N'MES.tr_FVN_DeliveryAllocation_FgLotCombineIssue'),(N'MES.tr_FVN_DeliveryAllocation_FgManualCombineIssue'),
    (N'MES.trg_FVN_FgLotCombineLine_LotPlanHold'),(N'MES.tr_FVN_HandlingUnitMaterialEvent_CombineHold'),
    (N'MES.usp_FVN_ComponentHU_Split'),(N'MES.usp_FVN_ComponentHU_SplitMulti'),
    (N'MES.usp_FVN_ComponentHU_Merge'),(N'MES.usp_FVN_ComponentHU_LabelData'),
    (N'MES.usp_FVN_ComponentTem_Split'),(N'MES.usp_FVN_FgHU_SplitMulti'),
    (N'MES.usp_FVN_FgManualCombine'),(N'MES.usp_FVN_FgManualCombine_List'),
    (N'MES.usp_FVN_FgCombine_Pick'),(N'MES.usp_FVN_FgCombine_Targets'),
    (N'MES.usp_FVN_FgLotCombine_Void'),(N'MES.usp_FVN_FgLotCombine_CartonQrs'),
    (N'MES.usp_FVN_FgLotCombine_MarkPrinted'),(N'MES.usp_FVN_FgLotCombine_ReleaseSession'),
    (N'MES.usp_FVN_FgLotCombine_SetPrintQr'),(N'MES.usp_FVN_Delivery_FgCombinePlan'),
    (N'MES.usp_FVN_Delivery_RecordFgLotCombine'),(N'MES.usp_FVN_Delivery_FgCombinePicks'),
    (N'MES.usp_FVN_ComponentLotCombine_Create'),(N'MES.usp_FVN_ComponentLotCombine_Get'),
    (N'MES.usp_FVN_ComponentLotCombine_MarkIssued'),(N'MES.usp_FVN_ComponentLotCombine_Void'),
    (N'dbo.usp_FVN_Report_MergeLotLabel'),(N'dbo.usp_FVN_Report_SplitLotLabel'),
    (N'dbo.usp_FVN_Delivery_StageGhepLotPrint'),(N'MES.usp_FVN_HandlingUnit_Phase1Activate'),
    (N'MES.vw_FVN_HandlingUnitPhase1Readiness'),(N'MES.usp_FVN_ComponentLot_LockTemNo'),
    (N'MES.vw_FVN_ComponentTemStatus'),(N'dbo.usp_FVN_Delivery_PreflightLegacyDependencies');
DECLARE @Tables TABLE(Bare sysname NOT NULL,Name nvarchar(300) NOT NULL);
INSERT @Tables(Name,Bare) SELECT v.n,PARSENAME(v.n,1) FROM (VALUES
    (N'dbo.FVN_QrPrefixChangeLog'),(N'dbo.FVN_QrPrefix'),
    (N'MES.FVN_MergedLotSeq'),(N'MES.FVN_MergedLot'),
    (N'MES.FVN_FgLotCombineLine'),(N'MES.FVN_FgLotCombine'),
    (N'MES.FVN_ComponentLotCombineLine'),(N'MES.FVN_ComponentLotCombine'),
    (N'dbo.FVN_DeliveryGhepLotPrintTmp')) v(n);

DECLARE @Q TABLE(BackupId bigint PRIMARY KEY,Name nvarchar(300),Kind nvarchar(12),Def nvarchar(max),State varchar(24),Msg nvarchar(2048));
INSERT @Q(BackupId,Name,Kind,Def,State)
SELECT b.BackupId,b.ObjectName,b.ObjectKind,b.DefinitionBefore,CASE WHEN OBJECT_ID(b.ObjectName) IS NULL THEN 'PENDING' ELSE 'EXISTS' END
FROM MES.FVN_Purge379Backup b JOIN @Allow a ON a.Name=b.ObjectName
WHERE b.DefinitionBefore IS NOT NULL AND b.ObjectKind<>N'table' AND b.ObjectKind IN(N'trigger',N'view',N'proc',N'function')
  AND b.BackupId=(SELECT MIN(x.BackupId) FROM MES.FVN_Purge379Backup x
                  WHERE x.ObjectName=b.ObjectName AND x.ObjectKind IN(N'trigger',N'view',N'proc',N'function'));

/* Kiểm trước: bảng đã DROP và bảng cha của trigger. */
DECLARE @id bigint,@n nvarchar(300),@k nvarchar(12),@d nvarchar(max),@code nvarchar(max),@p int,@parent nvarchar(300),@miss nvarchar(300);
DECLARE c CURSOR LOCAL STATIC FOR SELECT BackupId,Name,Kind,Def FROM @Q WHERE State='PENDING';
OPEN c; FETCH NEXT FROM c INTO @id,@n,@k,@d;
WHILE @@FETCH_STATUS=0
BEGIN
    EXEC #StripSql @d,0,@code OUTPUT;
    SET @code=N' '+REPLACE(REPLACE(REPLACE(@code,NCHAR(9),N' '),NCHAR(13),N' '),NCHAR(10),N' ')+N' ';
    SET @miss=NULL;
    SELECT TOP(1) @miss=t.Name FROM @Tables t
    WHERE OBJECT_ID(t.Name,N'U') IS NULL AND @code LIKE N'%[^A-Za-z0-9_]'+REPLACE(t.Bare,N'_',N'[_]')+N'[^A-Za-z0-9_]%';
    IF @miss IS NOT NULL
        UPDATE @Q SET State='SKIP_TABLE_DROPPED',Msg=@miss WHERE BackupId=@id;
    ELSE IF @k=N'trigger'
    BEGIN
        SET @p=CHARINDEX(N' ON ',@code,CHARINDEX(N'TRIGGER',@code));
        SET @parent=LTRIM(SUBSTRING(@code,@p+4,300));
        SET @parent=LEFT(@parent,CHARINDEX(N' ',@parent+N' ')-1);
        /* PARSENAME hiểu [a.b]; thiếu schema thì lấy schema của trigger. Không tách được -> NULL -> SKIP. */
        IF PARSENAME(@parent,2) IS NULL SET @parent=QUOTENAME(PARSENAME(@n,2))+N'.'+QUOTENAME(PARSENAME(@parent,1));
        IF @p=0 OR @parent IS NULL OR OBJECT_ID(@parent) IS NULL
            UPDATE @Q SET State='SKIP_NO_PARENT',Msg=@parent WHERE BackupId=@id;
    END;
    FETCH NEXT FROM c INTO @id,@n,@k,@d;
END;
CLOSE c; DEALLOCATE c;

/* Lặp đến khi không tạo thêm được (view/function phụ thuộc nhau). */
DECLARE @progress bit=1;
WHILE @progress=1
BEGIN
    SET @progress=0;
    DECLARE r CURSOR LOCAL STATIC FOR
        SELECT BackupId,Def FROM @Q WHERE State IN('PENDING','FAILED')
        ORDER BY CASE Kind WHEN N'function' THEN 1 WHEN N'proc' THEN 2 WHEN N'view' THEN 3 ELSE 4 END,BackupId;
    OPEN r; FETCH NEXT FROM r INTO @id,@d;
    WHILE @@FETCH_STATUS=0
    BEGIN
        BEGIN TRY
            EXEC sys.sp_executesql @d;
            UPDATE @Q SET State='RESTORED',Msg=NULL WHERE BackupId=@id;
            SET @progress=1;
        END TRY
        BEGIN CATCH
            UPDATE @Q SET State='FAILED',Msg=ERROR_MESSAGE() WHERE BackupId=@id;
        END CATCH;
        FETCH NEXT FROM r INTO @id,@d;
    END;
    CLOSE r; DEALLOCATE r;
END;

/* Deferred name resolution: CREATE thành công chưa chắc chạy được. Kiểm phụ thuộc, lặp để bắt cả phụ thuộc bắc cầu.
   Module do lần chạy này tạo mà thiếu phụ thuộc thì DROP lại; module đã có từ trước chỉ báo cáo. Không phát hiện được SQL động. */
DECLARE @changed bit=1,@dep nvarchar(2000),@state varchar(24),@sql nvarchar(max);
WHILE @changed=1
BEGIN
    SET @changed=0;
    DECLARE v CURSOR LOCAL STATIC FOR SELECT BackupId,Name,Kind,State FROM @Q WHERE State IN('RESTORED','EXISTS');
    OPEN v; FETCH NEXT FROM v INTO @id,@n,@k,@state;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @dep=STUFF((SELECT DISTINCT N', '+ISNULL(x.referenced_schema_name+N'.',N'')+x.referenced_entity_name
            FROM sys.sql_expression_dependencies x
            WHERE x.referencing_id=OBJECT_ID(@n) AND x.referencing_class=1 AND x.referenced_class=1
              AND x.referenced_server_name IS NULL AND x.referenced_database_name IS NULL
              AND (x.referenced_schema_name IN(N'MES',N'dbo',N'IFS')
                   OR (x.referenced_schema_name IS NULL AND (x.referenced_entity_name IN(SELECT PARSENAME(Name,1) FROM @Allow)
                                                          OR x.referenced_entity_name IN(SELECT Bare FROM @Tables))))
              AND COALESCE(OBJECT_ID(QUOTENAME(ISNULL(x.referenced_schema_name,OBJECT_SCHEMA_NAME(x.referencing_id)))+N'.'+QUOTENAME(x.referenced_entity_name)),
                           CASE WHEN x.referenced_schema_name IS NULL THEN OBJECT_ID(N'dbo.'+QUOTENAME(x.referenced_entity_name)) END) IS NULL
            FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(2000)'),1,2,N'');
        IF @dep IS NOT NULL
        BEGIN
            IF @state='EXISTS'
                UPDATE @Q SET State='EXISTS_MISSING_DEP',Msg=N'Thiếu: '+@dep WHERE BackupId=@id;
            ELSE
            BEGIN
                SET @sql=CASE @k WHEN N'trigger' THEN N'DROP TRIGGER ' WHEN N'view' THEN N'DROP VIEW '
                                 WHEN N'proc' THEN N'DROP PROCEDURE ' ELSE N'DROP FUNCTION ' END
                         +QUOTENAME(PARSENAME(@n,2))+N'.'+QUOTENAME(PARSENAME(@n,1));
                BEGIN TRY
                    EXEC sys.sp_executesql @sql;
                    UPDATE @Q SET State='SKIP_MISSING_DEP',Msg=N'Thiếu: '+@dep WHERE BackupId=@id;
                    SET @changed=1;
                END TRY
                BEGIN CATCH
                    UPDATE @Q SET State='FAILED',Msg=N'Thiếu: '+@dep+N'; không DROP được: '+ERROR_MESSAGE() WHERE BackupId=@id;
                END CATCH;
            END;
        END;
        FETCH NEXT FROM v INTO @id,@n,@k,@state;
    END;
    CLOSE v; DEALLOCATE v;
END;

IF NOT EXISTS(SELECT 1 FROM @Q WHERE State IN('FAILED','SKIP_MISSING_DEP','EXISTS_MISSING_DEP'))
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='380';
ELSE
    PRINT N'Rollback MỘT PHẦN (FAILED / MISSING_DEP): giữ dòng 380 trong sổ migration.';
SELECT Name,Kind,State,Msg FROM @Q ORDER BY State,Name;
GO
