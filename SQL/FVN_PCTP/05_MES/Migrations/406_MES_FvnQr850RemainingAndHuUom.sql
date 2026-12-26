/* 406 - Hoàn tất QR 850 ở các chỗ migration 375/377 bỏ sót, và ghi Uom khi tách/ghép HU.
   - Cột: FVN_LotPlanResult.ResultQr, FVN_FgLotCombine.PrintQrPayload, FVN_ComponentTagReissue.Old/NewQrPayload.
   - Thủ tục không có tham số @...Qr hẹp (377 không quét): tem FG HU và ghép thùng FG khi giao.
   - CreateOutput / AddOutputLot: ghi Content.Uom (từ thùng nguồn, thiếu thì UnitMeas của IFS).
   - Gate: tham số @HandlingUnitQrPayload phải đã là 850 trước khi deploy bản C# nâng guard.
   Chạy TRƯỚC khi deploy ứng dụng. Chạy trên DB test trước. Rollback: Rollback/406_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON; SET ANSI_WARNINGS ON; SET ARITHABORT ON; SET CONCAT_NULL_YIELDS_NULL ON; SET NUMERIC_ROUNDABORT OFF;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68160,N'Migration 406 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(DISTINCT MigrationVersion) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('377','382','405'))<>3
    THROW 68161,N'Cần migration 377, 382 và 405 trước 406.',1;
GO
IF OBJECT_ID(N'MES.FVN_QrProcWiden406Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_QrProcWiden406Backup
    (BackupId int IDENTITY(1,1) PRIMARY KEY,ObjectName nvarchar(300) NOT NULL,DefinitionBefore nvarchar(max) NOT NULL,
     ChangedAtUtc datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME());
GO
BEGIN TRY
    BEGIN TRANSACTION;

    /* ---------- 1. Cột ---------- */
    IF COL_LENGTH(N'MES.FVN_LotPlanResult',N'ResultQr') BETWEEN 1 AND 1698
        ALTER TABLE MES.FVN_LotPlanResult ALTER COLUMN ResultQr nvarchar(850) NOT NULL;
    /* PrintQrPayloadHash is a persisted computed column indexed for uniqueness.
       SQL Server blocks ALTER COLUMN while that dependency exists. Widen the QR
       while rebuilding the hash expression at its full nvarchar(850) byte width. */
    IF COL_LENGTH(N'MES.FVN_FgLotCombine',N'PrintQrPayload') IS NOT NULL
    BEGIN
        DECLARE @PrintQrMaxBytes int=COL_LENGTH(N'MES.FVN_FgLotCombine',N'PrintQrPayload');
        DECLARE @PrintHashDefinition nvarchar(max)=
            (SELECT definition FROM sys.computed_columns
             WHERE object_id=OBJECT_ID(N'MES.FVN_FgLotCombine') AND name=N'PrintQrPayloadHash');
        DECLARE @RebuildPrintHash bit=CASE
            WHEN @PrintQrMaxBytes<1700 OR @PrintHashDefinition IS NULL
              OR @PrintHashDefinition NOT LIKE N'%1700%' THEN 1 ELSE 0 END;

        IF @RebuildPrintHash=1
        BEGIN
            IF EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_FgLotCombine')
                      AND name=N'UX_FVN_FgLotCombine_PrintQrPayloadHash')
                DROP INDEX UX_FVN_FgLotCombine_PrintQrPayloadHash ON MES.FVN_FgLotCombine;
            IF COL_LENGTH(N'MES.FVN_FgLotCombine',N'PrintQrPayloadHash') IS NOT NULL
                ALTER TABLE MES.FVN_FgLotCombine DROP COLUMN PrintQrPayloadHash;
            IF @PrintQrMaxBytes<1700
                ALTER TABLE MES.FVN_FgLotCombine ALTER COLUMN PrintQrPayload nvarchar(850) NULL;
            ALTER TABLE MES.FVN_FgLotCombine ADD PrintQrPayloadHash AS
                CONVERT(binary(32),HASHBYTES('SHA2_256',CONVERT(varbinary(1700),PrintQrPayload))) PERSISTED;
        END;
        IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_FgLotCombine')
                      AND name=N'UX_FVN_FgLotCombine_PrintQrPayloadHash')
            CREATE UNIQUE INDEX UX_FVN_FgLotCombine_PrintQrPayloadHash
                ON MES.FVN_FgLotCombine(PrintQrPayloadHash)
                WHERE PrintQrPayload IS NOT NULL;
    END;
    DECLARE @c sysname,@sql nvarchar(400);
    DECLARE cc CURSOR LOCAL FAST_FORWARD FOR
        SELECT name FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_ComponentTagReissue')
          AND name IN(N'OldQrPayload',N'NewQrPayload') AND max_length BETWEEN 1 AND 1698;
    OPEN cc; FETCH NEXT FROM cc INTO @c;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SELECT @sql=N'ALTER TABLE MES.FVN_ComponentTagReissue ALTER COLUMN '+QUOTENAME(name)+N' nvarchar(850) '
                    +CASE WHEN is_nullable=1 THEN N'NULL;' ELSE N'NOT NULL;' END
        FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_ComponentTagReissue') AND name=@c;
        EXEC sys.sp_executesql @sql;
        FETCH NEXT FROM cc INTO @c;
    END;
    CLOSE cc; DEALLOCATE cc;

    /* ---------- 2. Vá thủ tục (thay đúng chuỗi; không khớp => dừng, không đoán) ---------- */
    DECLARE @Fix TABLE(Seq int IDENTITY(1,1) PRIMARY KEY,ProcName sysname NOT NULL,OldText nvarchar(300) NOT NULL,NewText nvarchar(900) NOT NULL);
    /* Migration 380 intentionally removed the legacy FG-combine procedures below.
       Do not put them in @Fix: their absence is expected and the current delivery
       path uses the shared FVN_HandlingUnitOperation / LotPlan procedures. */
    INSERT @Fix(ProcName,OldText,NewText) VALUES
     (N'MES.usp_FVN_FgHU_LabelData',N'QRCODE nvarchar(256)',N'QRCODE nvarchar(850)'),
     (N'MES.usp_FVN_FgHU_LabelData',N'QrPayload nvarchar(120)',N'QrPayload nvarchar(850)'),
     (N'MES.usp_FVN_FgHU_LabelData',N'''nvarchar(120)''',N'''nvarchar(850)'''),
     (N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'PackedQty,AddedBy)',N'PackedQty,AddedBy,Uom)'),
     (N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'@BusinessCode,@Quantity,@ActorCode);',
      N'@BusinessCode,@Quantity,@ActorCode,COALESCE((SELECT MAX(sc.Uom) FROM MES.FVN_HandlingUnitOperationLine sl JOIN MES.FVN_HandlingUnitContent sc ON sc.HandlingUnitId=sl.HandlingUnitId AND sc.MaterialLotId=sl.MaterialLotId WHERE sl.OperationId=@OperationId AND sl.LineRole=''SOURCE'' AND sl.MaterialLotId=@MaterialLotId),(SELECT TOP(1) NULLIF(LTRIM(RTRIM(ip.UnitMeas)),N'''') FROM IFS.FVN_InventoryPart ip WHERE ip.SiteCode=@Site AND ip.PartNo=@Part)));'),
     (N'MES.usp_FVN_HandlingUnitOperation_AddOutputLot',N'PackedQty,AddedBy)',N'PackedQty,AddedBy,Uom)'),
     (N'MES.usp_FVN_HandlingUnitOperation_AddOutputLot',N'@Business,@Quantity,@ActorCode);',
      N'@Business,@Quantity,@ActorCode,COALESCE((SELECT MAX(sc.Uom) FROM MES.FVN_HandlingUnitOperationLine sl JOIN MES.FVN_HandlingUnitContent sc ON sc.HandlingUnitId=sl.HandlingUnitId AND sc.MaterialLotId=sl.MaterialLotId WHERE sl.OperationId=@OperationId AND sl.LineRole=''SOURCE'' AND sl.MaterialLotId=@MaterialLotId),(SELECT TOP(1) NULLIF(LTRIM(RTRIM(ip.UnitMeas)),N'''') FROM IFS.FVN_InventoryPart ip WHERE ip.SiteCode=@Site AND ip.PartNo=@HuPart)));');

    DECLARE @P sysname,@Def nvarchar(max),@New nvarchar(max),@Old nvarchar(300),@Rep nvarchar(900),@i int,@n int,@Pos int,@Q int,@Msg nvarchar(600);
    DECLARE pc CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT ProcName FROM @Fix;
    OPEN pc; FETCH NEXT FROM pc INTO @P;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Def=OBJECT_DEFINITION(OBJECT_ID(@P,N'P'));
        IF @Def IS NULL BEGIN SET @Msg=CONCAT(N'406: thiếu hoặc không đọc được ',@P); THROW 68162,@Msg,1; END;
        SET @New=@Def;
        SELECT @i=MIN(Seq),@n=MAX(Seq) FROM @Fix WHERE ProcName=@P;
        WHILE @i<=@n
        BEGIN
            SELECT @Old=OldText,@Rep=NewText FROM @Fix WHERE Seq=@i; SET @i+=1;
            IF CHARINDEX(@Old,@New)>0 SET @New=REPLACE(@New,@Old,@Rep);
            ELSE IF CHARINDEX(@Rep,@New)=0
            BEGIN SET @Msg=CONCAT(N'406: ',@P,N' không khớp đoạn cần vá: ',@Old); THROW 68163,@Msg,1; END;
        END;
        IF @New<>@Def
        BEGIN
            /* CREATE PROC -> ALTER PROC (chấp nhận nhiều khoảng trắng) */
            SET @Pos=CHARINDEX(N'CREATE',@New);
            WHILE @Pos>0
            BEGIN
                SET @Q=@Pos+6;
                WHILE SUBSTRING(@New,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
                IF SUBSTRING(@New,@Q,4)=N'PROC' BREAK;
                SET @Pos=CHARINDEX(N'CREATE',@New,@Pos+6);
            END;
            IF @Pos>0 SET @New=STUFF(@New,@Pos,6,N'ALTER');
            INSERT MES.FVN_QrProcWiden406Backup(ObjectName,DefinitionBefore) VALUES(@P,@Def);
            EXEC sys.sp_executesql @New;
        END;
        FETCH NEXT FROM pc INTO @P;
    END;
    CLOSE pc; DEALLOCATE pc;

    /* ---------- 3. Gate cho LegacySqlHuQrParameterGuard = 850 ---------- */
    DECLARE @Left nvarchar(2000)=NULL;
    SELECT @Left=ISNULL(@Left+N'; ',N'')+v.p
    FROM (VALUES(N'MES.usp_FVN_ComponentIssue_ResolveHandlingUnit'),(N'MES.usp_FVN_HandlingUnit_GetMaterialBalance'),
                (N'MES.usp_FVN_ComponentIssue_PostHandlingUnit'),(N'MES.usp_FVN_WhVoucher_ResolveReturnCarton'),
                (N'MES.usp_FVN_WhVoucher_PostCarton'),(N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit'),
                (N'MES.usp_FVN_ComponentNgReturn_ReceiveWip'),(N'MES.usp_FVN_ComponentReplacement_IssueHandlingUnit')) v(p)
    WHERE NOT EXISTS(SELECT 1 FROM sys.parameters pa WHERE pa.object_id=OBJECT_ID(v.p,N'P')
                     AND pa.name=N'@HandlingUnitQrPayload' AND pa.max_length>=1700);
    IF @Left IS NOT NULL
    BEGIN SET @Left=N'406: thủ tục chưa nhận QR 850: '+@Left; THROW 68164,@Left,1; END;

    /* Số 406 từng bị ProductionFlow dùng chung (nay là 409): chuyển dấu ledger sang 409 và trả 406 về đúng tên. */
    IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='406' AND MigrationName=N'Production Control Tower department and line filters')
    BEGIN
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='409')
            INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('409',N'Production Control Tower department and line filters');
        UPDATE MES.FVN_SchemaMigration SET MigrationName=N'FVN QR 850 remaining objects and HU content Uom' WHERE MigrationVersion='406';
    END;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='406')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('406',N'FVN QR 850 remaining objects and HU content Uom');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
