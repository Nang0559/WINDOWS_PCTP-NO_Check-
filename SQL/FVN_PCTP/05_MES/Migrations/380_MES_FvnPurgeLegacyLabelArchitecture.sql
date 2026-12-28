/* 380 - Purge an toàn theo lớp kiến trúc tem/split/merge cũ khỏi SQL (UNIFIED_LABEL_STANDARD §7, §11.3, §14 bước 2, 6, 7).
   Nguyên tắc chủ dự án: KHÔNG ngại dữ liệu; QR cũ không còn là định danh hợp lệ; split/merge chỉ qua HandlingUnitOperation dùng chung.
   Nhóm 1 - hạ tầng QR/tem cũ: bộ đếm tem (Tem_NextTemNo, ComponentLot_NextTemNo), dựng/đọc QR theo tiền tố (BuildTemQr, QrKind, FVN_QrPrefix),
            cấp QR trong SQL (HandlingUnit_AllocateQr), mã lô ghép FVNG (MergedLot*), đồng bộ/backfill tem cũ, chế độ transform cũ.
   Nhóm 2 - workflow riêng: ComponentHU_Split/SplitMulti/Merge, FgHU_SplitMulti, FgManualCombine, FgLotCombine*, ComponentLotCombine*,
            báo cáo/ghép lot in tem cũ (Report_MergeLotLabel/SplitLotLabel, StageGhepLotPrint) và các bảng của chúng (DỮ LIỆU BỊ XÓA).
   Nhóm 3 - công cụ chuyển kiến trúc cũ: Phase1Activate/Phase1Readiness, LockTemNo, vw_ComponentTemStatus, Preflight legacy.
   GIỮ LẠI MES.vw_FVN_FgLotRegister: đây là view LOT thành phẩm chuẩn, vẫn được báo cáo/tồn kho/giao hàng sử dụng.
   Tem công đoạn và pallet linh kiện FVN2 đã xóa ở migration 379.
   KHÔNG xóa (cần rà riêng, xem docs/LABEL_STANDARD_SQL_AUDIT.md): Delivery_MergeLot / Delivery_TakeLotAndMerge (luồng FIFO giao hàng),
   Delivery_RecordHuMerge, ProductionOutput_PackageBuild, các reader ScanAndAllocate / ScanMultiLotHandlingUnit.
   PURGE THEO LỚP AN TOÀN: đối tượng còn được module ngoài danh sách xóa tham chiếu sẽ được DEFER, không ép xóa; module hiện hữu tiếp tục dùng được.
   Sau khi thay module phụ thuộc bằng HU/LabelId/HandlingUnitOperation ở migration kế tiếp, mới purge phần được defer. Không dùng IgnoreDependents=1.
   Định nghĩa mọi module bị xóa được lưu vào MES.FVN_Purge379Backup (Rollback/380_ROLLBACK.sql tạo lại module; BẢNG và DỮ LIỆU KHÔNG khôi phục).
   Yêu cầu 379 (379 viết lại 3 module phụ thuộc và xóa tem công đoạn/pallet linh kiện FVN2). SQL Server 2016 RTM, không CREATE OR ALTER, chạy lại được. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66780,N'Migration 380 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='379') THROW 66781,N'Cần migration 379 trước 380.',1;
IF OBJECT_ID(N'MES.vw_FVN_FgLotRegister',N'V') IS NULL THROW 66782,N'View LOT thành phẩm chuẩn MES.vw_FVN_FgLotRegister phải tồn tại trước purge.',1;
GO
IF OBJECT_ID(N'MES.FVN_PurgeControl',N'U') IS NULL
    CREATE TABLE MES.FVN_PurgeControl
    (
        ControlId tinyint NOT NULL CONSTRAINT PK_FVN_PurgeControl PRIMARY KEY CONSTRAINT CK_FVN_PurgeControl_One CHECK(ControlId=1),
        IgnoreDependents bit NOT NULL CONSTRAINT DF_FVN_PurgeControl_Ign DEFAULT(0),
        ChangedAtUtc datetime2(0) NOT NULL CONSTRAINT DF_FVN_PurgeControl_At DEFAULT SYSUTCDATETIME(),
        ChangedBy nvarchar(128) NULL
    );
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
IF NOT EXISTS(SELECT 1 FROM MES.FVN_PurgeControl) INSERT MES.FVN_PurgeControl(ControlId,IgnoreDependents,ChangedBy) VALUES(1,0,N'migration 380');
GO
IF COL_LENGTH(N'MES.FVN_PurgeControl',N'AllowDropComponentTemStatus') IS NULL
    ALTER TABLE MES.FVN_PurgeControl ADD AllowDropComponentTemStatus bit NOT NULL
        CONSTRAINT DF_FVN_PurgeControl_TemView DEFAULT(0);
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Drop TABLE(Seq int NOT NULL PRIMARY KEY,Kind varchar(10) NOT NULL,Name nvarchar(300) NOT NULL,ObjId int NULL,Bare sysname NULL);
    INSERT @Drop(Seq,Kind,Name)
    SELECT v.Seq,v.Kind,v.Name FROM (VALUES
        (1,'trigger',N'MES.tr_FVN_MaterialLot_NoMergedPrefix'),
        (2,'trigger',N'MES.tr_FVN_MergedLot_NoRealLotClash'),
        (3,'view',N'MES.vw_FVN_LotTemLedger'),
        (4,'view',N'MES.vw_FVN_HandlingUnitLegacyEvidence'),
        (5,'proc',N'MES.usp_FVN_Tem_NextTemNo'),
        (6,'proc',N'MES.usp_FVN_ComponentLot_NextTemNo'),
        (7,'proc',N'MES.usp_FVN_HandlingUnit_AllocateQr'),
        (8,'proc',N'MES.usp_FVN_MergedLot_Issue'),
        (9,'proc',N'dbo.usp_FVN_QrPrefix_SetEmit'),
        (10,'proc',N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit'),
        (11,'proc',N'MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit'),
        (12,'proc',N'MES.usp_FVN_HandlingUnit_ReclassifyLegacy'),
        (13,'proc',N'MES.usp_FVN_HandlingUnit_SetLegacyTransformMode'),
        (14,'proc',N'MES.usp_FVN_LabelPrint_RegisterLegacyComponentCombine'),
        (15,'proc',N'MES.usp_FVN_ComponentLot_IssueTem'),
        (16,'function',N'MES.ufn_FVN_BuildTemQr'),
        (17,'function',N'dbo.ufn_FVN_QrKind'),
        (18,'function',N'MES.ufn_FVN_HandlingUnitLabelMerge'),
        (19,'table',N'dbo.FVN_QrPrefixChangeLog'),
        (20,'table',N'dbo.FVN_QrPrefix'),
        (21,'table',N'MES.FVN_MergedLotSeq'),
        (22,'table',N'MES.FVN_MergedLot'),
        (23,'trigger',N'MES.tr_FVN_ComponentLotCombine_Retired'),
        (24,'trigger',N'MES.tr_FVN_ComponentLotCombine_LegacyGuard'),
        (25,'trigger',N'MES.tr_FVN_ComponentLotCombineLine_Immutable'),
        (26,'trigger',N'MES.tr_FVN_FgLotCombine_LegacyGuard'),
        (27,'trigger',N'MES.tr_FVN_HuSplitMerge_LegacyGuard'),
        (28,'trigger',N'MES.tr_FVN_HuFeatureFlag_LegacyModeLocked'),
        (29,'trigger',N'MES.tr_FVN_DeliveryAllocation_FgLotCombineIssue'),
        (30,'trigger',N'MES.tr_FVN_DeliveryAllocation_FgManualCombineIssue'),
        (31,'trigger',N'MES.trg_FVN_FgLotCombineLine_LotPlanHold'),
        (32,'trigger',N'MES.tr_FVN_HandlingUnitMaterialEvent_CombineHold'),
        (34,'proc',N'MES.usp_FVN_ComponentHU_Split'),
        (35,'proc',N'MES.usp_FVN_ComponentHU_SplitMulti'),
        (36,'proc',N'MES.usp_FVN_ComponentHU_Merge'),
        (37,'proc',N'MES.usp_FVN_ComponentHU_LabelData'),
        (38,'proc',N'MES.usp_FVN_ComponentTem_Split'),
        (39,'proc',N'MES.usp_FVN_FgHU_SplitMulti'),
        (40,'proc',N'MES.usp_FVN_FgManualCombine'),
        (41,'proc',N'MES.usp_FVN_FgManualCombine_List'),
        (42,'proc',N'MES.usp_FVN_FgCombine_Pick'),
        (43,'proc',N'MES.usp_FVN_FgCombine_Targets'),
        (44,'proc',N'MES.usp_FVN_FgLotCombine_Void'),
        (45,'proc',N'MES.usp_FVN_FgLotCombine_CartonQrs'),
        (46,'proc',N'MES.usp_FVN_FgLotCombine_MarkPrinted'),
        (47,'proc',N'MES.usp_FVN_FgLotCombine_ReleaseSession'),
        (48,'proc',N'MES.usp_FVN_FgLotCombine_SetPrintQr'),
        (49,'proc',N'MES.usp_FVN_Delivery_FgCombinePlan'),
        (50,'proc',N'MES.usp_FVN_Delivery_RecordFgLotCombine'),
        (51,'proc',N'MES.usp_FVN_Delivery_FgCombinePicks'),
        (52,'proc',N'MES.usp_FVN_ComponentLotCombine_Create'),
        (53,'proc',N'MES.usp_FVN_ComponentLotCombine_Get'),
        (54,'proc',N'MES.usp_FVN_ComponentLotCombine_MarkIssued'),
        (55,'proc',N'MES.usp_FVN_ComponentLotCombine_Void'),
        (56,'proc',N'dbo.usp_FVN_Report_MergeLotLabel'),
        (57,'proc',N'dbo.usp_FVN_Report_SplitLotLabel'),
        (58,'proc',N'dbo.usp_FVN_Delivery_StageGhepLotPrint'),
        (59,'table',N'MES.FVN_FgLotCombineLine'),
        (60,'table',N'MES.FVN_FgLotCombine'),
        (61,'table',N'MES.FVN_ComponentLotCombineLine'),
        (62,'table',N'MES.FVN_ComponentLotCombine'),
        (63,'table',N'dbo.FVN_DeliveryGhepLotPrintTmp'),
        (64,'proc',N'MES.usp_FVN_HandlingUnit_Phase1Activate'),
        (65,'view',N'MES.vw_FVN_HandlingUnitPhase1Readiness'),
        (66,'proc',N'MES.usp_FVN_ComponentLot_LockTemNo'),
        (67,'view',N'MES.vw_FVN_ComponentTemStatus'),
        (68,'proc',N'dbo.usp_FVN_Delivery_PreflightLegacyDependencies')
    ) v(Seq,Kind,Name);
    UPDATE d SET ObjId=OBJECT_ID(d.Name),Bare=PARSENAME(d.Name,1) FROM @Drop d;
    DELETE @Drop WHERE ObjId IS NULL;                                  /* đối tượng không có trong DB này: bỏ qua */

    /* ---------- 1. Fail-closed: module KHÁC còn nhắc tới đối tượng sắp xóa ---------- */
    DECLARE @Ign bit=(SELECT IgnoreDependents FROM MES.FVN_PurgeControl WHERE ControlId=1);
    CREATE TABLE #Dep(ModuleName nvarchar(300) NOT NULL,ReferencesObject sysname NOT NULL);
    INSERT #Dep(ModuleName,ReferencesObject)
    SELECT DISTINCT SCHEMA_NAME(o.schema_id)+N'.'+o.name,d.Bare
    FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id
    CROSS JOIN @Drop d
    WHERE o.is_ms_shipped=0
      AND o.object_id NOT IN(SELECT ObjId FROM @Drop)
      AND o.name NOT LIKE N'usp[_]FVN[_]QrCutover[_]%' AND o.name NOT IN(N'ufn_FVN_QrV3Check',N'tr_FVN_HandlingUnit_QrV3Only')
      AND CHARINDEX(d.Bare,m.definition)>0;
    /* ---------- 1b. Purge an toàn theo từng lớp ----------
       Không ép xóa đối tượng còn được module đang hoạt động tham chiếu.
       Các đối tượng đó được DEFER, giữ nguyên để module hiện hữu tiếp tục chạy;
       migration 382+ sẽ thay module phụ thuộc bằng HU/LabelId/HandlingUnitOperation
       rồi mới purge phần còn lại. IgnoreDependents không được dùng làm đường tắt. */
    DECLARE @Deferred TABLE(Seq int NOT NULL,Kind varchar(10) NOT NULL,Name nvarchar(300) NOT NULL);
    INSERT @Deferred(Seq,Kind,Name)
    SELECT d.Seq,d.Kind,d.Name
    FROM @Drop d
    WHERE EXISTS(SELECT 1 FROM #Dep x WHERE x.ReferencesObject=d.Bare);

    /* App C# (ngoài SQL) có thể còn đọc view này: chỉ xóa khi đã xác nhận cờ AllowDropComponentTemStatus=1.
       Giữ view thì các đối tượng view cần cũng được DEFER ở bước bắc cầu. */
    IF EXISTS(SELECT 1 FROM MES.FVN_PurgeControl WHERE ControlId=1 AND AllowDropComponentTemStatus=0)
        INSERT @Deferred(Seq,Kind,Name)
        SELECT d.Seq,d.Kind,d.Name FROM @Drop d
        WHERE d.Name=N'MES.vw_FVN_ComponentTemStatus' AND NOT EXISTS(SELECT 1 FROM @Deferred y WHERE y.Seq=d.Seq);

    /* Bắc cầu: mọi thứ mà đối tượng đã DEFER còn cần (module, trigger trên bảng, khóa ngoại) cũng phải DEFER. */
    DECLARE @Added int=1;
    WHILE @Added>0
    BEGIN
        INSERT #Dep(ModuleName,ReferencesObject)
        SELECT DISTINCT x.Name,d.Bare
        FROM @Deferred x JOIN @Drop s ON s.Seq=x.Seq
        JOIN sys.sql_modules m ON m.object_id=s.ObjId
        CROSS JOIN @Drop d
        WHERE NOT EXISTS(SELECT 1 FROM @Deferred y WHERE y.Seq=d.Seq) AND CHARINDEX(d.Bare,m.definition)>0
        UNION
        SELECT x.Name,d.Bare
        FROM @Deferred x JOIN @Drop s ON s.Seq=x.Seq
        CROSS JOIN @Drop d
        WHERE NOT EXISTS(SELECT 1 FROM @Deferred y WHERE y.Seq=d.Seq)
          AND (EXISTS(SELECT 1 FROM sys.triggers t WHERE t.object_id=d.ObjId AND t.parent_id=s.ObjId)
               OR EXISTS(SELECT 1 FROM sys.foreign_keys f WHERE f.parent_object_id=s.ObjId AND f.referenced_object_id=d.ObjId));

        INSERT @Deferred(Seq,Kind,Name)
        SELECT d.Seq,d.Kind,d.Name FROM @Drop d
        WHERE NOT EXISTS(SELECT 1 FROM @Deferred y WHERE y.Seq=d.Seq)
          AND EXISTS(SELECT 1 FROM #Dep x WHERE x.ReferencesObject=d.Bare);
        SET @Added=@@ROWCOUNT;
    END;

    DELETE d
    FROM @Drop d
    WHERE EXISTS(SELECT 1 FROM @Deferred x WHERE x.Name=d.Name AND x.Kind=d.Kind);

    /* ---------- 2. Sao lưu định nghĩa module sẽ xóa ---------- */
    INSERT MES.FVN_Purge379Backup(ObjectName,ObjectKind,DefinitionBefore)
    SELECT d.Name,d.Kind,OBJECT_DEFINITION(d.ObjId) FROM @Drop d
    WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_Purge379Backup b WHERE b.ObjectName=d.Name AND b.ObjectKind=d.Kind);

    /* ---------- 3. Gỡ khóa ngoại trỏ vào bảng sắp xóa, rồi xóa theo thứ tự trigger,view,proc,function,table ---------- */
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
        SELECT Name,Kind FROM @Drop
        ORDER BY CASE Kind WHEN 'trigger' THEN 1 WHEN 'view' THEN 2 WHEN 'proc' THEN 3 WHEN 'function' THEN 4 ELSE 5 END,Seq;
    OPEN dc; FETCH NEXT FROM dc INTO @n,@k;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @sql=CASE @k WHEN 'trigger' THEN N'DROP TRIGGER ' WHEN 'view' THEN N'DROP VIEW ' WHEN 'proc' THEN N'DROP PROCEDURE '
                         WHEN 'function' THEN N'DROP FUNCTION ' ELSE N'DROP TABLE ' END+@n;
        EXEC sys.sp_executesql @sql;
        FETCH NEXT FROM dc INTO @n,@k;
    END;
    CLOSE dc; DEALLOCATE dc;

    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='380')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('380',N'FVN safe staged purge: remove unreferenced legacy objects; defer referenced objects until dependent modules are migrated');
    COMMIT TRANSACTION;
    SELECT Kind,Name FROM @Drop ORDER BY Seq;
    SELECT COUNT(*) AS ObjectsDropped,(SELECT COUNT(*) FROM @Deferred) AS ObjectsDeferred FROM @Drop;
    SELECT x.Name,x.Kind,d.ModuleName
    FROM @Deferred x JOIN #Dep d ON d.ReferencesObject=PARSENAME(x.Name,1)
    ORDER BY x.Seq,d.ModuleName;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
