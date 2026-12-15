/*
 Migration 296: generalize the shared label-print journal beyond HU-only QR labels.
 Supports existing immutable identities without rewriting QR:
   HU, component pallet (FVN2), production-order carton/pallet, FG output pallet,
   component LOT-combine (FVNG), and FG LOT-combine (FVNF).
 Legacy print events are copied into the shared journal with LEGACY-UNKNOWN template version;
 original source history tables are retained unchanged.
 SQL Server 2016 compatible. Depends on 251, 293, 294, 295, 063, 065, 233, 290 and 291.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 59600,N'Migration 296 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='251')
    THROW 59611,N'Cần migration 251.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='293')
    THROW 59601,N'Cần migration 293.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='294')
    THROW 59602,N'Cần migration 294.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='295')
    THROW 59603,N'Cần migration 295.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='063')
    THROW 59604,N'Cần migration 063.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='065')
    THROW 59605,N'Cần migration 065.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='233')
    THROW 59606,N'Cần migration 233.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='290')
    THROW 59607,N'Cần migration 290.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='291')
    THROW 59612,N'Cần migration 291 để đọc trạng thái in chứng từ ghép FG cũ.',1;
DECLARE @Missing296Prerequisite TABLE
(
    ObjectName sysname NOT NULL,
    ObjectType char(2) NOT NULL
);
INSERT @Missing296Prerequisite(ObjectName,ObjectType)
SELECT v.ObjectName,v.ObjectType
FROM (VALUES
    (N'MES.FVN_SchemaMigration','U'),
    (N'MES.FVN_HandlingUnit','U'),
    (N'MES.FVN_HandlingUnitLabelPrint','U'),
    (N'MES.FVN_ComponentLot','U'),
    (N'MES.FVN_ComponentLotLabelHistory','U'),
    (N'MES.FVN_ComponentPallet','U'),
    (N'MES.FVN_ComponentPalletLabelHistory','U'),
    (N'MES.FVN_ComponentLabelClaim','U'),
    (N'MES.FVN_ProductionOrderLabel','U'),
    (N'MES.FVN_ProductionOrderLabelHistory','U'),
    (N'MES.FVN_ProductionOutputPallet','U'),
    (N'MES.FVN_ProductionOutputPalletVoucher','U'),
    (N'MES.FVN_ProductionOutputCarton','U'),
    (N'MES.FVN_ComponentLotCombine','U'),
    (N'MES.FVN_FgLotCombine','U'),
    (N'MES.usp_FVN_ComponentLabel_Reserve','P'),
    (N'MES.usp_FVN_HandlingUnit_EnsureLabelIdentity','P'),
    (N'MES.usp_FVN_ComponentPO_PalletBuild','P'),
    (N'MES.usp_FVN_ProductionOrder_LabelData','P')
) v(ObjectName,ObjectType)
WHERE OBJECT_ID(v.ObjectName,v.ObjectType) IS NULL;

IF EXISTS(SELECT 1 FROM @Missing296Prerequisite)
BEGIN
    SELECT ObjectName,ObjectType FROM @Missing296Prerequisite ORDER BY ObjectType,ObjectName;
    THROW 59608,N'Thiếu đối tượng tiền điều kiện migration 296; xem danh sách ObjectName/ObjectType phía trên. Không tiếp tục triển khai.',1;
END;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='296')
    THROW 59609,N'Migration 296 đã được ghi nhận; không chạy lại.',1;
GO
IF EXISTS
(
    SELECT 1 FROM MES.FVN_ComponentLotLabelHistory h
    JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=h.ComponentLotId
    LEFT JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload
    WHERE hu.HandlingUnitId IS NULL
      AND (ISNULL(c.ReceivedQty,0)>0 OR c.Status IN('PARTIALLY_RECEIVED','RECEIVED','CANCELLED') OR c.QrPayload IS NULL OR LEN(c.QrPayload)>120)
)
    THROW 59613,N'Còn lịch sử tem LOT linh kiện đã nhận/hủy hoặc QR không hợp lệ nhưng chưa có HU; cần đối soát trước khi import.',1;
IF EXISTS
(
    SELECT 1 FROM MES.FVN_FgLotCombine
    WHERE PrintCount>0 AND PrintedAtUtc IS NULL
)
    THROW 59616,N'Có chứng từ ghép FG báo đã in nhưng thiếu thời điểm in cũ; cần đối soát trước khi nhập lịch sử.',1;
IF EXISTS
(
    SELECT 1 FROM MES.FVN_ProductionOutputPallet p
    JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
    WHERE v.PackageStatus='PRINTED' AND (p.QrPayload IS NULL OR LEN(p.QrPayload)>500)
)
    THROW 59614,N'Có pallet FG đã in nhưng QR thiếu hoặc vượt 500 ký tự.',1;
IF EXISTS
(
    SELECT 1 FROM MES.FVN_FgLotCombine
    WHERE ISNULL(PrintCount,0)>0 AND PrintedAtUtc IS NULL
)
    THROW 59616,N'Còn chứng từ ghép FG có PrintCount nhưng thiếu PrintedAtUtc; cần đối soát trước khi import.',1;
GO
IF EXISTS
(
    SELECT 1 FROM MES.FVN_ProductionOutputCarton ct
    JOIN MES.FVN_ProductionOutputPallet p ON p.PalletId=ct.PalletId
    JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
    LEFT JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=ct.HandlingUnitId
    WHERE v.PackageStatus='PRINTED' AND (hu.HandlingUnitId IS NULL OR LEN(hu.QrPayload)>120)
)
    THROW 59615,N'Có thùng FG đã in nhưng chưa có HU hợp lệ hoặc QR vượt 120 ký tự.',1;
GO

/* Extend the existing HU print journal; keep its table and LabelPrintId stable for callers. */
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'LabelSubjectType') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD LabelSubjectType varchar(32) NOT NULL
        CONSTRAINT DF_FVN_HULabelPrint_SubjectType DEFAULT('HU') WITH VALUES;
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'LabelSubjectId') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD LabelSubjectId bigint NULL;
GO
UPDATE MES.FVN_HandlingUnitLabelPrint
   SET LabelSubjectId=HandlingUnitId
 WHERE LabelSubjectId IS NULL;
GO
IF EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_HULabelPrint_HU'
          AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint'))
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint DROP CONSTRAINT FK_FVN_HULabelPrint_HU;
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'HandlingUnitId') IS NOT NULL
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ALTER COLUMN HandlingUnitId bigint NULL;
GO
ALTER TABLE MES.FVN_HandlingUnitLabelPrint ALTER COLUMN LabelSubjectId bigint NOT NULL;
GO
ALTER TABLE MES.FVN_HandlingUnitLabelPrint ALTER COLUMN QrPayloadSnapshot nvarchar(500) NOT NULL;
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'ReprintNote') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD ReprintNote nvarchar(300) NULL;
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'LegacySourceType') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD LegacySourceType varchar(40) NULL;
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'LegacySourceId') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD LegacySourceId bigint NULL;
GO
IF EXISTS(SELECT 1 FROM sys.check_constraints
          WHERE name=N'CK_FVN_HULabelPrint_Reason'
            AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint'))
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint DROP CONSTRAINT CK_FVN_HULabelPrint_Reason;
GO
ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD CONSTRAINT CK_FVN_HULabelPrint_Reason CHECK
(
    (PrintPurpose='ORIGINAL' AND ReprintReason IS NULL AND PreviousLabelDisposition IS NULL)
 OR (PrintPurpose='REPRINT' AND ReprintReason IN('DAMAGED','FADED','UNREADABLE','LOST','PRINT_ERROR','OTHER')
     AND (PreviousLabelDisposition IN('REMOVED','DESTROYED','LOST','NOT_PRESENT')
          OR (PreviousLabelDisposition='LEGACY_UNKNOWN' AND LegacySourceType IS NOT NULL)))
);
GO
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_HULabelPrint_Subject')
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD CONSTRAINT CK_FVN_HULabelPrint_Subject CHECK
    (
        LabelSubjectType IN('HU','COMPONENT_PALLET','PRODUCTION_ORDER_LABEL','FG_OUTPUT_PALLET','COMPONENT_LOT_COMBINE','FG_LOT_COMBINE')
        AND LabelSubjectId>0
        AND ((LabelSubjectType='HU' AND HandlingUnitId=LabelSubjectId)
             OR (LabelSubjectType<>'HU' AND HandlingUnitId IS NULL))
    );
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'IX_FVN_HULabelPrint_Subject_Time'
              AND object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint'))
    CREATE INDEX IX_FVN_HULabelPrint_Subject_Time
        ON MES.FVN_HandlingUnitLabelPrint(LabelSubjectType,LabelSubjectId,RequestedAtUtc DESC,LabelPrintId DESC)
        INCLUDE(PrintPurpose,PrintStatus,ReprintReason,PreviousLabelDisposition,LabelTemplateCode,LabelTemplateVersion);
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_HULabelPrint_LegacySource'
              AND object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint'))
    CREATE UNIQUE INDEX UX_FVN_HULabelPrint_LegacySource
        ON MES.FVN_HandlingUnitLabelPrint(LegacySourceType,LegacySourceId)
        WHERE LegacySourceType IS NOT NULL AND LegacySourceId IS NOT NULL
          AND LegacySourceType<>'LEGACY_REPRINT_FROM';
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'QrPayloadHash') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD QrPayloadHash AS
        CONVERT(binary(32),HASHBYTES('SHA2_256',CONVERT(varbinary(1000),QrPayloadSnapshot))) PERSISTED;
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'IX_FVN_HULabelPrint_Qr_Time'
              AND object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint'))
    CREATE INDEX IX_FVN_HULabelPrint_Qr_Time
        ON MES.FVN_HandlingUnitLabelPrint(QrPayloadHash,RequestedAtUtc DESC,LabelPrintId DESC)
        INCLUDE(QrPayloadSnapshot,LabelSubjectType,LabelSubjectId,PrintPurpose,PrintStatus,
                ReprintReason,PreviousLabelDisposition,LabelTemplateCode,LabelTemplateVersion);
GO

/* FG combine keeps its original FVNF document QR. PrintQrPayload records the exact existing QRCODE column on the legacy GHEPLOT label; never rewrite it. */
IF COL_LENGTH(N'MES.FVN_FgLotCombine',N'PrintQrPayload') IS NULL
    ALTER TABLE MES.FVN_FgLotCombine ADD PrintQrPayload nvarchar(500) NULL;
GO
IF COL_LENGTH(N'MES.FVN_FgLotCombine',N'PrintQrPayloadHash') IS NULL
    ALTER TABLE MES.FVN_FgLotCombine ADD PrintQrPayloadHash AS
        CONVERT(binary(32),HASHBYTES('SHA2_256',CONVERT(varbinary(1000),PrintQrPayload))) PERSISTED;
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_FgLotCombine_PrintQrPayloadHash'
              AND object_id=OBJECT_ID(N'MES.FVN_FgLotCombine'))
    CREATE UNIQUE INDEX UX_FVN_FgLotCombine_PrintQrPayloadHash
        ON MES.FVN_FgLotCombine(PrintQrPayloadHash)
        WHERE PrintQrPayload IS NOT NULL;
GO
IF OBJECT_ID(N'MES.usp_FVN_FgLotCombine_SetPrintQr',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgLotCombine_SetPrintQr AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgLotCombine_SetPrintQr
    @FgLotCombineId bigint,
    @QrPayload nvarchar(500),
    @LabelTemplateCode nvarchar(80)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    SET @LabelTemplateCode=NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'');
    IF @FgLotCombineId IS NULL OR @FgLotCombineId<=0 OR @QrPayload IS NULL OR @LabelTemplateCode IS NULL
        THROW 59650,N'Thiếu mã chứng từ ghép FG, QR tem hiện tại hoặc mã mẫu tem.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Existing nvarchar(500),@PrintedAt datetime2(3),@PrintedBy nvarchar(128),@PrintCount int;
        SELECT @Existing=PrintQrPayload,@PrintedAt=PrintedAtUtc,@PrintedBy=PrintedBy,@PrintCount=PrintCount
        FROM MES.FVN_FgLotCombine WITH(UPDLOCK,HOLDLOCK)
        WHERE FgLotCombineId=@FgLotCombineId AND Status<>'VOID';
        IF @@ROWCOUNT=0 THROW 59651,N'Không tìm thấy chứng từ ghép FG đang còn hiệu lực.',1;
        IF @Existing IS NOT NULL AND @Existing<>@QrPayload
            THROW 59652,N'QR tem ghép FG đã được đăng ký và không được thay đổi.',1;
        IF EXISTS
        (
            SELECT 1 FROM MES.FVN_FgLotCombine
            WHERE PrintQrPayloadHash=CONVERT(binary(32),HASHBYTES('SHA2_256',CONVERT(varbinary(1000),@QrPayload)))
              AND PrintQrPayload=@QrPayload AND FgLotCombineId<>@FgLotCombineId
        )
            THROW 59656,N'QR tem ghép FG đã thuộc chứng từ khác.',1;
        IF @Existing IS NULL
            UPDATE MES.FVN_FgLotCombine SET PrintQrPayload=@QrPayload WHERE FgLotCombineId=@FgLotCombineId;

        /* First touch after migration: preserve the old printed flag as a clearly marked shared-history event. */
        IF ISNULL(@PrintCount,0)>0 AND @PrintedAt IS NOT NULL
           AND NOT EXISTS
           (
               SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
               WHERE LegacySourceType='FG_LOT_COMBINE_LEGACY' AND LegacySourceId=@FgLotCombineId
           )
        BEGIN
            INSERT MES.FVN_HandlingUnitLabelPrint
            (
                HandlingUnitId,LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,
                PreviousLabelDisposition,ReplacesLabelPrintId,QrPayloadSnapshot,LabelTemplateCode,
                LabelTemplateVersion,CopyCount,PrintStatus,RequestedBy,RequestedAtUtc,PrintedAtUtc,
                IdempotencyKey,LegacySourceType,LegacySourceId
            )
            VALUES
            (
                NULL,'FG_LOT_COMBINE',@FgLotCombineId,'ORIGINAL',NULL,NULL,NULL,NULL,@QrPayload,
                @LabelTemplateCode,N'LEGACY-UNKNOWN',1,'PRINTED',
                ISNULL(NULLIF(@PrintedBy,N''),N'LEGACY-UNKNOWN'),@PrintedAt,@PrintedAt,
                N'M296-FG-COMBINE-LEGACY-'+CONVERT(nvarchar(30),@FgLotCombineId),
                'FG_LOT_COMBINE_LEGACY',@FgLotCombineId
            );
        END;
        COMMIT TRANSACTION;
        SELECT FgLotCombineId,PrintQrPayload,PrintCount,PrintedAtUtc,PrintedBy
        FROM MES.FVN_FgLotCombine WHERE FgLotCombineId=@FgLotCombineId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_LabelPrint_RegisterLegacyComponentCombine',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_LabelPrint_RegisterLegacyComponentCombine AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_LabelPrint_RegisterLegacyComponentCombine
    @ComponentLotCombineId bigint,
    @QrPayload nvarchar(500),
    @LabelTemplateCode nvarchar(80),
    @ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    SET @LabelTemplateCode=NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @ComponentLotCombineId IS NULL OR @ComponentLotCombineId<=0 OR @QrPayload IS NULL
       OR @LabelTemplateCode IS NULL OR @ActorCode IS NULL
        THROW 59653,N'Thiếu định danh tem ghép, QR, mẫu tem hoặc người xác nhận.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Lock int,@CreatedAt datetime2(3),@Resource nvarchar(255);
        SET @Resource=N'FVN_LABEL_PRINT:COMPONENT_LOT_COMBINE:'+CONVERT(nvarchar(30),@ComponentLotCombineId);
        EXEC @Lock=sys.sp_getapplock
            @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
        IF @Lock<0 THROW 59654,N'Không khóa được định danh tem ghép để nhập lịch sử cũ.',1;
        SELECT @CreatedAt=CreatedAtUtc
        FROM MES.FVN_ComponentLotCombine WITH(UPDLOCK,HOLDLOCK)
        WHERE ComponentLotCombineId=@ComponentLotCombineId AND QrPayload=@QrPayload AND Status<>'VOID';
        IF @@ROWCOUNT=0 THROW 59655,N'QR không khớp tem ghép linh kiện đang còn hiệu lực.',1;
        IF NOT EXISTS
        (
            SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
            WHERE LabelSubjectType='COMPONENT_LOT_COMBINE' AND LabelSubjectId=@ComponentLotCombineId
        )
        BEGIN
            INSERT MES.FVN_HandlingUnitLabelPrint
            (
                HandlingUnitId,LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,
                PreviousLabelDisposition,QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,
                CopyCount,PrintStatus,RequestedBy,RequestedAtUtc,PrintedAtUtc,IdempotencyKey,
                LegacySourceType,LegacySourceId
            )
            VALUES
            (
                NULL,'COMPONENT_LOT_COMBINE',@ComponentLotCombineId,'ORIGINAL',NULL,
                N'Operator attested that an earlier physical label existed; exact print timestamp unavailable.',
                NULL,@QrPayload,@LabelTemplateCode,N'LEGACY-UNKNOWN',1,'PRINTED',
                @ActorCode,@CreatedAt,@CreatedAt,
                N'M296-OPERATOR-COMP-COMBINE-'+CONVERT(nvarchar(30),@ComponentLotCombineId),
                'OPERATOR_ATTESTED_COMPONENT_COMBINE',@ComponentLotCombineId
            );
        END;
        COMMIT TRANSACTION;
        SELECT * FROM MES.FVN_HandlingUnitLabelPrint
        WHERE LabelSubjectType='COMPONENT_LOT_COMBINE' AND LabelSubjectId=@ComponentLotCombineId
        ORDER BY RequestedAtUtc DESC,LabelPrintId DESC;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

/* Replace the HU-only trigger with subject-aware QR and replacement validation. */
IF OBJECT_ID(N'MES.tr_FVN_HULabelPrint_QrSnapshot',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_HULabelPrint_QrSnapshot;
GO
EXEC(N'CREATE TRIGGER MES.tr_FVN_HULabelPrint_QrSnapshot
ON MES.FVN_HandlingUnitLabelPrint
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        WHERE
          (i.LabelSubjectType=''HU'' AND NOT EXISTS
             (SELECT 1 FROM MES.FVN_HandlingUnit h
              WHERE h.HandlingUnitId=i.LabelSubjectId AND h.HandlingUnitId=i.HandlingUnitId
                AND h.QrPayload=i.QrPayloadSnapshot))
          OR (i.LabelSubjectType=''COMPONENT_PALLET'' AND NOT EXISTS
             (SELECT 1 FROM MES.FVN_ComponentPallet p
              WHERE p.ComponentPalletId=i.LabelSubjectId AND p.QrPayload=i.QrPayloadSnapshot))
          OR (i.LabelSubjectType=''PRODUCTION_ORDER_LABEL'' AND NOT EXISTS
             (SELECT 1 FROM MES.FVN_ProductionOrderLabel p
              WHERE p.ProductionOrderLabelId=i.LabelSubjectId AND p.QrPayload=i.QrPayloadSnapshot))
          OR (i.LabelSubjectType=''FG_OUTPUT_PALLET'' AND NOT EXISTS
             (SELECT 1 FROM MES.FVN_ProductionOutputPallet p
              WHERE p.PalletId=i.LabelSubjectId AND p.QrPayload=i.QrPayloadSnapshot))
          OR (i.LabelSubjectType=''COMPONENT_LOT_COMBINE'' AND NOT EXISTS
             (SELECT 1 FROM MES.FVN_ComponentLotCombine p
              WHERE p.ComponentLotCombineId=i.LabelSubjectId AND p.Status<>''VOID'' AND p.QrPayload=i.QrPayloadSnapshot))
          OR (i.LabelSubjectType=''FG_LOT_COMBINE'' AND NOT EXISTS
             (SELECT 1 FROM MES.FVN_FgLotCombine p
              WHERE p.FgLotCombineId=i.LabelSubjectId AND p.Status<>''VOID'' AND p.PrintQrPayload=i.QrPayloadSnapshot))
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
END');
GO

/* Safe identity-only backfill: unreceived, non-cancelled component labels may get a HU shell.
   This creates no HU content, no MaterialLot link and no inventory transaction. Received lots are never fabricated. */
DECLARE @MissingQr nvarchar(120);
DECLARE @EnsureResult TABLE(HandlingUnitId bigint,SiteCode nvarchar(30),QrPayload nvarchar(120));
DECLARE component_shell CURSOR LOCAL FAST_FORWARD FOR
    SELECT DISTINCT c.QrPayload
    FROM MES.FVN_ComponentLotLabelHistory h
    JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=h.ComponentLotId
    LEFT JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload
    WHERE hu.HandlingUnitId IS NULL
      AND ISNULL(c.ReceivedQty,0)=0 AND c.Status<>'CANCELLED'
      AND LEN(c.QrPayload)<=120;
OPEN component_shell;
FETCH NEXT FROM component_shell INTO @MissingQr;
WHILE @@FETCH_STATUS=0
BEGIN
    DELETE FROM @EnsureResult;
    INSERT @EnsureResult(HandlingUnitId,SiteCode,QrPayload)
        EXEC MES.usp_FVN_HandlingUnit_EnsureLabelIdentity
            @QrPayload=@MissingQr,@ActorCode=N'MIGRATION-296';
    FETCH NEXT FROM component_shell INTO @MissingQr;
END;
CLOSE component_shell;
DEALLOCATE component_shell;
GO

/* Copy old successful/failed/cancelled print intent into the shared history without deleting source history.
   Existing old print logs only distinguish INITIAL_PRINT / REPRINT; they cannot prove physical printer completion.
   For migration only, a legacy log is represented as PRINTED at its historical timestamp and clearly marked LEGACY-UNKNOWN. */
INSERT MES.FVN_HandlingUnitLabelPrint
(
    HandlingUnitId,LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,
    PreviousLabelDisposition,QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,
    CopyCount,PrintStatus,RequestedBy,RequestedAtUtc,PrintedAtUtc,IdempotencyKey,
    LegacySourceType,LegacySourceId
)
SELECT hu.HandlingUnitId,'HU',hu.HandlingUnitId,
       CASE WHEN h.ActionCode='REPRINT' THEN 'REPRINT' ELSE 'ORIGINAL' END,
       CASE WHEN h.ActionCode='REPRINT' THEN 'OTHER' ELSE NULL END,
       h.Reason,
       CASE WHEN h.ActionCode='REPRINT' THEN 'LEGACY_UNKNOWN' ELSE NULL END,
       c.QrPayload,N'COMPONENT_CARTON',N'LEGACY-UNKNOWN',
       CASE WHEN ISNULL(h.CopyCount,0)>0 THEN h.CopyCount ELSE 1 END,
       'PRINTED',h.RequestedBy,h.RequestedAtUtc,h.RequestedAtUtc,
       N'M296-COMP-LOT-'+CONVERT(nvarchar(30),h.LabelHistoryId),
       'COMPONENT_LOT_HISTORY',h.LabelHistoryId
FROM MES.FVN_ComponentLotLabelHistory h
JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=h.ComponentLotId
JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload
WHERE NOT EXISTS
(
    SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint p
    WHERE p.LegacySourceType='COMPONENT_LOT_HISTORY' AND p.LegacySourceId=h.LabelHistoryId
);
GO

INSERT MES.FVN_HandlingUnitLabelPrint
(
    HandlingUnitId,LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,
    PreviousLabelDisposition,QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,
    CopyCount,PrintStatus,RequestedBy,RequestedAtUtc,PrintedAtUtc,IdempotencyKey,
    LegacySourceType,LegacySourceId
)
SELECT NULL,'COMPONENT_PALLET',p.ComponentPalletId,
       CASE WHEN h.ActionCode='REPRINT' THEN 'REPRINT' ELSE 'ORIGINAL' END,
       CASE WHEN h.ActionCode='REPRINT' THEN 'OTHER' ELSE NULL END,
       h.Reason,
       CASE WHEN h.ActionCode='REPRINT' THEN 'LEGACY_UNKNOWN' ELSE NULL END,
       p.QrPayload,N'COMPONENT_PALLET',N'LEGACY-UNKNOWN',1,'PRINTED',
       h.RequestedBy,h.RequestedAtUtc,h.RequestedAtUtc,
       N'M296-COMP-PALLET-'+CONVERT(nvarchar(30),h.PalletLabelHistoryId),
       'COMPONENT_PALLET_HISTORY',h.PalletLabelHistoryId
FROM MES.FVN_ComponentPalletLabelHistory h
JOIN MES.FVN_ComponentPallet p ON p.ComponentPalletId=h.ComponentPalletId
WHERE NOT EXISTS
(
    SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint x
    WHERE x.LegacySourceType='COMPONENT_PALLET_HISTORY' AND x.LegacySourceId=h.PalletLabelHistoryId
);
GO

INSERT MES.FVN_HandlingUnitLabelPrint
(
    HandlingUnitId,LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,
    PreviousLabelDisposition,QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,
    CopyCount,PrintStatus,RequestedBy,RequestedAtUtc,PrintedAtUtc,IdempotencyKey,
    LegacySourceType,LegacySourceId
)
SELECT NULL,'PRODUCTION_ORDER_LABEL',l.ProductionOrderLabelId,
       CASE WHEN h.ActionCode='REPRINT' THEN 'REPRINT' ELSE 'ORIGINAL' END,
       CASE WHEN h.ActionCode='REPRINT' THEN 'OTHER' ELSE NULL END,
       h.Reason,
       CASE WHEN h.ActionCode='REPRINT' THEN 'LEGACY_UNKNOWN' ELSE NULL END,
       l.QrPayload,
       CASE WHEN l.LabelKind='CARTON' THEN N'PRODUCTION_CARTON' ELSE N'PRODUCTION_PALLET' END,
       N'LEGACY-UNKNOWN',1,'PRINTED',h.RequestedBy,h.RequestedAtUtc,h.RequestedAtUtc,
       N'M296-PROD-ORDER-'+CONVERT(nvarchar(30),h.LabelHistoryId),
       'PRODUCTION_ORDER_LABEL_HISTORY',h.LabelHistoryId
FROM MES.FVN_ProductionOrderLabelHistory h
JOIN MES.FVN_ProductionOrderLabel l ON l.ProductionOrderLabelId=h.ProductionOrderLabelId
WHERE NOT EXISTS
(
    SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint x
    WHERE x.LegacySourceType='PRODUCTION_ORDER_LABEL_HISTORY' AND x.LegacySourceId=h.LabelHistoryId
);
GO

/* ISSUED component LOT-combine records were consumed through their printed FVNG QR.
   Preserve that evidence as a legacy print event; CreatedAtUtc is approximate, not a proven print timestamp. */
INSERT MES.FVN_HandlingUnitLabelPrint
(
    HandlingUnitId,LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,
    PreviousLabelDisposition,QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,
    CopyCount,PrintStatus,RequestedBy,RequestedAtUtc,PrintedAtUtc,IdempotencyKey,
    LegacySourceType,LegacySourceId
)
SELECT NULL,'COMPONENT_LOT_COMBINE',c.ComponentLotCombineId,'ORIGINAL',NULL,
       N'Imported from ISSUED status; exact physical print time unavailable.',
       NULL,c.QrPayload,N'COMPONENT_CARTON',N'LEGACY-UNKNOWN',1,'PRINTED',
       c.CreatedBy,c.CreatedAtUtc,c.CreatedAtUtc,
       N'M296-COMP-COMBINE-ISSUED-'+CONVERT(nvarchar(30),c.ComponentLotCombineId),
       'COMPONENT_LOT_COMBINE_ISSUED',c.ComponentLotCombineId
FROM MES.FVN_ComponentLotCombine c
WHERE c.Status='ISSUED'
  AND NOT EXISTS
  (
      SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint x
      WHERE x.LabelSubjectType='COMPONENT_LOT_COMBINE' AND x.LabelSubjectId=c.ComponentLotCombineId
        AND x.PrintStatus='PRINTED'
  );
GO

/* PackageStatus=PRINTED is the legacy evidence for output pallet vouchers and carton labels.
   The old package workflow did not keep per-label printer history; CreatedAtUtc is only an approximate legacy timestamp.
   LegacySourceType explicitly marks this limitation. */
INSERT MES.FVN_HandlingUnitLabelPrint
(
    HandlingUnitId,LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,
    PreviousLabelDisposition,ReplacesLabelPrintId,QrPayloadSnapshot,LabelTemplateCode,
    LabelTemplateVersion,CopyCount,PrintStatus,RequestedBy,RequestedAtUtc,PrintedAtUtc,
    IdempotencyKey,LegacySourceType,LegacySourceId
)
SELECT NULL,'FG_OUTPUT_PALLET',p.PalletId,'ORIGINAL',NULL,NULL,NULL,NULL,p.QrPayload,
       N'FG_OUTPUT_PALLET',N'LEGACY-UNKNOWN',1,'PRINTED',v.CreatedBy,v.CreatedAtUtc,v.CreatedAtUtc,
       N'M296-FG-OUTPUT-PALLET-'+CONVERT(nvarchar(30),p.PalletId),
       'FG_OUTPUT_PALLET_STATUS',p.PalletId
FROM MES.FVN_ProductionOutputPallet p
JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
WHERE v.PackageStatus='PRINTED'
  AND NOT EXISTS
  (
      SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint x
      WHERE x.LabelSubjectType='FG_OUTPUT_PALLET' AND x.LabelSubjectId=p.PalletId
        AND x.PrintStatus='PRINTED'
  );
GO

INSERT MES.FVN_HandlingUnitLabelPrint
(
    HandlingUnitId,LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,
    PreviousLabelDisposition,ReplacesLabelPrintId,QrPayloadSnapshot,LabelTemplateCode,
    LabelTemplateVersion,CopyCount,PrintStatus,RequestedBy,RequestedAtUtc,PrintedAtUtc,
    IdempotencyKey,LegacySourceType,LegacySourceId
)
SELECT hu.HandlingUnitId,'HU',hu.HandlingUnitId,'ORIGINAL',NULL,NULL,NULL,NULL,hu.QrPayload,
       N'FG_OUTPUT_CARTON',N'LEGACY-UNKNOWN',1,'PRINTED',v.CreatedBy,v.CreatedAtUtc,v.CreatedAtUtc,
       N'M296-FG-OUTPUT-CARTON-'+CONVERT(nvarchar(30),ct.CartonId),
       'FG_OUTPUT_CARTON_STATUS',ct.CartonId
FROM MES.FVN_ProductionOutputCarton ct
JOIN MES.FVN_ProductionOutputPallet p ON p.PalletId=ct.PalletId
JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=ct.HandlingUnitId
WHERE v.PackageStatus='PRINTED'
  AND NOT EXISTS
  (
      SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint x
      WHERE x.LabelSubjectType='HU' AND x.LabelSubjectId=hu.HandlingUnitId
        AND x.PrintStatus='PRINTED'
  );
GO

/* Generic request API. It validates the live source row and serializes by (subject type, subject id). */
IF OBJECT_ID(N'MES.usp_FVN_LabelPrint_Request',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_LabelPrint_Request AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_LabelPrint_Request
    @LabelSubjectType varchar(32),
    @LabelSubjectId bigint,
    @QrPayload nvarchar(500),
    @PrintPurpose varchar(8),
    @ReprintReason varchar(20)=NULL,
    @ReprintNote nvarchar(300)=NULL,
    @PreviousLabelDisposition varchar(16)=NULL,
    @ReplacesLabelPrintId bigint=NULL,
    @LabelTemplateCode nvarchar(80),
    @LabelTemplateVersion nvarchar(40),
    @CopyCount int=1,
    @RequestedBy nvarchar(128),
    @IdempotencyKey nvarchar(180)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @LabelSubjectType=UPPER(LTRIM(RTRIM(ISNULL(@LabelSubjectType,''))));
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    SET @PrintPurpose=UPPER(LTRIM(RTRIM(ISNULL(@PrintPurpose,''))));
    SET @ReprintReason=UPPER(NULLIF(LTRIM(RTRIM(ISNULL(@ReprintReason,''))),''));
    SET @PreviousLabelDisposition=UPPER(NULLIF(LTRIM(RTRIM(ISNULL(@PreviousLabelDisposition,''))),''));
    SET @LabelTemplateCode=NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'');
    SET @LabelTemplateVersion=NULLIF(LTRIM(RTRIM(@LabelTemplateVersion)),N'');
    SET @RequestedBy=NULLIF(LTRIM(RTRIM(@RequestedBy)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    SET @ReprintNote=NULLIF(LTRIM(RTRIM(@ReprintNote)),N'');

    IF @LabelSubjectType NOT IN('HU','COMPONENT_PALLET','PRODUCTION_ORDER_LABEL','FG_OUTPUT_PALLET','COMPONENT_LOT_COMBINE','FG_LOT_COMBINE')
       OR @LabelSubjectId IS NULL OR @LabelSubjectId<=0 OR @QrPayload IS NULL
       OR @LabelTemplateCode IS NULL OR @LabelTemplateVersion IS NULL OR @RequestedBy IS NULL
       OR @IdempotencyKey IS NULL OR @CopyCount IS NULL OR @CopyCount<=0
        THROW 59620,N'Thiếu hoặc sai định danh tem, mẫu tem, người yêu cầu, khóa chống lặp hoặc số bản.',1;
    IF @PrintPurpose NOT IN('ORIGINAL','REPRINT')
        THROW 59621,N'PrintPurpose chỉ nhận ORIGINAL hoặc REPRINT.',1;
    IF @PrintPurpose='ORIGINAL' AND
       (@ReprintReason IS NOT NULL OR @ReprintNote IS NOT NULL OR @PreviousLabelDisposition IS NOT NULL OR @ReplacesLabelPrintId IS NOT NULL)
        THROW 59622,N'Tem ORIGINAL không được khai báo thông tin thay thế tem cũ.',1;
    IF @PrintPurpose='REPRINT' AND
       (@ReprintReason IS NULL OR @ReprintReason NOT IN('DAMAGED','FADED','UNREADABLE','LOST','PRINT_ERROR','OTHER')
        OR @PreviousLabelDisposition IS NULL
        OR @PreviousLabelDisposition NOT IN('REMOVED','DESTROYED','LOST','NOT_PRESENT','LEGACY_UNKNOWN'))
        THROW 59623,N'Tem REPRINT bắt buộc có lý do và cách xử lý tem cũ.',1;
    IF @PreviousLabelDisposition='LEGACY_UNKNOWN' AND
       (@ReplacesLabelPrintId IS NULL OR NOT EXISTS
        (
            SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
            WHERE LabelPrintId=@ReplacesLabelPrintId
              AND LabelSubjectType=@LabelSubjectType
              AND LabelSubjectId=@LabelSubjectId
              AND QrPayloadSnapshot=@QrPayload
              AND PrintStatus='PRINTED'
              AND LegacySourceType IS NOT NULL
        ))
        THROW 59657,N'LEGACY_UNKNOWN chỉ được dùng khi thay thế một bản in legacy đã xác định trong lịch sử.',1;

    DECLARE @HandlingUnitId bigint=NULL,@Valid bit=0,@Resource nvarchar(255);
    IF @LabelSubjectType='HU'
    BEGIN
        SELECT @HandlingUnitId=HandlingUnitId,@Valid=1
        FROM MES.FVN_HandlingUnit
        WHERE HandlingUnitId=@LabelSubjectId AND QrPayload=@QrPayload;
    END
    ELSE IF @LabelSubjectType='COMPONENT_PALLET'
    BEGIN
        IF EXISTS(SELECT 1 FROM MES.FVN_ComponentPallet WHERE ComponentPalletId=@LabelSubjectId AND QrPayload=@QrPayload) SET @Valid=1;
    END
    ELSE IF @LabelSubjectType='PRODUCTION_ORDER_LABEL'
    BEGIN
        IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOrderLabel WHERE ProductionOrderLabelId=@LabelSubjectId AND QrPayload=@QrPayload) SET @Valid=1;
    END
    ELSE IF @LabelSubjectType='FG_OUTPUT_PALLET'
    BEGIN
        IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputPallet WHERE PalletId=@LabelSubjectId AND QrPayload=@QrPayload) SET @Valid=1;
    END
    ELSE IF @LabelSubjectType='COMPONENT_LOT_COMBINE'
    BEGIN
        IF EXISTS(SELECT 1 FROM MES.FVN_ComponentLotCombine WHERE ComponentLotCombineId=@LabelSubjectId AND Status<>'VOID' AND QrPayload=@QrPayload) SET @Valid=1;
    END
    ELSE IF @LabelSubjectType='FG_LOT_COMBINE'
    BEGIN
        IF EXISTS(SELECT 1 FROM MES.FVN_FgLotCombine WHERE FgLotCombineId=@LabelSubjectId AND Status<>'VOID' AND PrintQrPayload=@QrPayload) SET @Valid=1;
    END;
    IF @Valid=0 THROW 59624,N'QR không khớp định danh tem đang tồn tại. Không tạo danh tính mới khi in.',1;

    IF @ReplacesLabelPrintId IS NOT NULL AND NOT EXISTS
    (
        SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
        WHERE LabelPrintId=@ReplacesLabelPrintId AND LabelSubjectType=@LabelSubjectType
          AND LabelSubjectId=@LabelSubjectId AND QrPayloadSnapshot=@QrPayload AND PrintStatus='PRINTED'
    )
        THROW 59625,N'Tem được thay thế không phải tem đã in thành công của cùng định danh/QR.',1;
    IF @PrintPurpose='REPRINT' AND EXISTS
    (
        SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
        WHERE LabelSubjectType=@LabelSubjectType AND LabelSubjectId=@LabelSubjectId
          AND QrPayloadSnapshot=@QrPayload AND PrintStatus='PRINTED'
    ) AND @ReplacesLabelPrintId IS NULL
        THROW 59658,N'Phải chọn bản in thành công cần thay thế; không được in lại thiếu liên kết lịch sử.',1;

    DECLARE @LegacyPrinted bit=0;
    IF @LabelSubjectType='HU'
        AND EXISTS
        (
            SELECT 1 FROM MES.FVN_ComponentLot c
            JOIN MES.FVN_ComponentLotLabelHistory h ON h.ComponentLotId=c.ComponentLotId
            WHERE c.QrPayload=@QrPayload AND h.ActionCode='INITIAL_PRINT'
        ) SET @LegacyPrinted=1;
    IF @LabelSubjectType='COMPONENT_PALLET'
        AND EXISTS(SELECT 1 FROM MES.FVN_ComponentPalletLabelHistory
                   WHERE ComponentPalletId=@LabelSubjectId AND ActionCode='INITIAL_PRINT')
            SET @LegacyPrinted=1;
    IF @LabelSubjectType='PRODUCTION_ORDER_LABEL'
        AND EXISTS(SELECT 1 FROM MES.FVN_ProductionOrderLabelHistory
                   WHERE ProductionOrderLabelId=@LabelSubjectId AND ActionCode='INITIAL_PRINT')
            SET @LegacyPrinted=1;

    SET @Resource=N'FVN_LABEL_PRINT:'+@LabelSubjectType+N':'+CONVERT(nvarchar(30),@LabelSubjectId);
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Lock int;
        EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',
             @LockOwner='Transaction',@LockTimeout=15000;
        IF @Lock<0 THROW 59626,N'Không khóa được định danh tem để in.',1;

        DECLARE @ExistingId bigint;
        SELECT @ExistingId=LabelPrintId
        FROM MES.FVN_HandlingUnitLabelPrint WITH(UPDLOCK,HOLDLOCK)
        WHERE IdempotencyKey=@IdempotencyKey;
        IF @ExistingId IS NOT NULL
        BEGIN
            IF NOT EXISTS
            (
                SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
                WHERE LabelPrintId=@ExistingId AND LabelSubjectType=@LabelSubjectType
                  AND LabelSubjectId=@LabelSubjectId AND QrPayloadSnapshot=@QrPayload
                  AND PrintPurpose=@PrintPurpose AND ISNULL(ReprintReason,'')=ISNULL(@ReprintReason,'')
                  AND ISNULL(ReprintNote,'')=ISNULL(@ReprintNote,'')
                  AND ISNULL(PreviousLabelDisposition,'')=ISNULL(@PreviousLabelDisposition,'')
                  AND ISNULL(ReplacesLabelPrintId,0)=ISNULL(@ReplacesLabelPrintId,0)
                  AND LabelTemplateCode=@LabelTemplateCode AND LabelTemplateVersion=@LabelTemplateVersion
                  AND CopyCount=@CopyCount AND RequestedBy=@RequestedBy
            )
                THROW 59627,N'IdempotencyKey đã được dùng cho yêu cầu in khác.',1;
            COMMIT TRANSACTION;
            SELECT * FROM MES.FVN_HandlingUnitLabelPrint WHERE LabelPrintId=@ExistingId;
            RETURN;
        END;

        IF EXISTS
        (
            SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint WITH(UPDLOCK,HOLDLOCK)
            WHERE LabelSubjectType=@LabelSubjectType AND LabelSubjectId=@LabelSubjectId AND PrintStatus='REQUESTED'
        )
            THROW 59628,N'Định danh tem đang có yêu cầu in chưa kết thúc; cần đối soát trước khi in tiếp.',1;
        IF @PrintPurpose='ORIGINAL' AND
           (@LegacyPrinted=1 OR EXISTS
            (
                SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
                WHERE LabelSubjectType=@LabelSubjectType AND LabelSubjectId=@LabelSubjectId AND PrintStatus IN('PRINTED','FAILED')
            ))
            THROW 59629,N'Tem đã có bản in thành công. Hãy dùng quy trình REPRINT.',1;
        IF @PrintPurpose='REPRINT' AND @LegacyPrinted=0 AND NOT EXISTS
        (
            SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
            WHERE LabelSubjectType=@LabelSubjectType AND LabelSubjectId=@LabelSubjectId
        )
            THROW 59630,N'Chưa có lần in gốc trong lịch sử dùng chung hoặc lịch sử cũ; không thể in lại.',1;

        INSERT MES.FVN_HandlingUnitLabelPrint
        (
            HandlingUnitId,LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,
            PreviousLabelDisposition,ReplacesLabelPrintId,QrPayloadSnapshot,LabelTemplateCode,
            LabelTemplateVersion,CopyCount,PrintStatus,RequestedBy,IdempotencyKey,LegacySourceType,LegacySourceId
        )
        VALUES
        (
            @HandlingUnitId,@LabelSubjectType,@LabelSubjectId,@PrintPurpose,@ReprintReason,@ReprintNote,
            @PreviousLabelDisposition,@ReplacesLabelPrintId,@QrPayload,@LabelTemplateCode,
            @LabelTemplateVersion,@CopyCount,'REQUESTED',@RequestedBy,@IdempotencyKey,
            CASE WHEN @PreviousLabelDisposition='LEGACY_UNKNOWN' THEN 'LEGACY_REPRINT_FROM' ELSE NULL END,
            CASE WHEN @PreviousLabelDisposition='LEGACY_UNKNOWN' THEN @ReplacesLabelPrintId ELSE NULL END
        );
        DECLARE @Id bigint=SCOPE_IDENTITY();
        COMMIT TRANSACTION;
        SELECT * FROM MES.FVN_HandlingUnitLabelPrint WHERE LabelPrintId=@Id;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

/* Keep the existing HU procedure signature for already-wired FG/component callers. */
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_LabelPrintRequest
    @QrPayload nvarchar(120),
    @PrintPurpose varchar(8),
    @ReprintReason varchar(20)=NULL,
    @PreviousLabelDisposition varchar(16)=NULL,
    @ReplacesLabelPrintId bigint=NULL,
    @LabelTemplateCode nvarchar(80),
    @LabelTemplateVersion nvarchar(40),
    @CopyCount int=1,
    @RequestedBy nvarchar(128),
    @IdempotencyKey nvarchar(180)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @HandlingUnitId bigint;
    SELECT @HandlingUnitId=HandlingUnitId
    FROM MES.FVN_HandlingUnit
    WHERE QrPayload=@QrPayload;
    IF @HandlingUnitId IS NULL THROW 59631,N'QR không ánh xạ tới HU hiện có.',1;
    EXEC MES.usp_FVN_LabelPrint_Request
        @LabelSubjectType='HU',@LabelSubjectId=@HandlingUnitId,@QrPayload=@QrPayload,
        @PrintPurpose=@PrintPurpose,@ReprintReason=@ReprintReason,
        @PreviousLabelDisposition=@PreviousLabelDisposition,@ReplacesLabelPrintId=@ReplacesLabelPrintId,
        @LabelTemplateCode=@LabelTemplateCode,@LabelTemplateVersion=@LabelTemplateVersion,
        @CopyCount=@CopyCount,@RequestedBy=@RequestedBy,@IdempotencyKey=@IdempotencyKey;
END;
GO

/* Generic history by immutable subject; HU QR history wrapper remains compatible. */
IF OBJECT_ID(N'MES.usp_FVN_LabelPrint_History',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_LabelPrint_History AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_LabelPrint_History
    @LabelSubjectType varchar(32),
    @LabelSubjectId bigint
AS
BEGIN
    SET NOCOUNT ON;
    SELECT * FROM MES.FVN_HandlingUnitLabelPrint
    WHERE LabelSubjectType=UPPER(LTRIM(RTRIM(@LabelSubjectType)))
      AND LabelSubjectId=@LabelSubjectId
    ORDER BY RequestedAtUtc DESC,LabelPrintId DESC;
END;
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_LabelPrintHistory
    @QrPayload nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @HandlingUnitId bigint;
    SELECT @HandlingUnitId=HandlingUnitId FROM MES.FVN_HandlingUnit WHERE QrPayload=@QrPayload;
    IF @HandlingUnitId IS NULL THROW 59632,N'QR không ánh xạ tới HU hiện có.',1;
    EXEC MES.usp_FVN_LabelPrint_History 'HU',@HandlingUnitId;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_LabelPrint_HistoryByQr',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_LabelPrint_HistoryByQr AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_LabelPrint_HistoryByQr
    @QrPayload nvarchar(500)
AS
BEGIN
    SET NOCOUNT ON;
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    IF @QrPayload IS NULL THROW 59633,N'QR là bắt buộc.',1;
    DECLARE @QrHash binary(32)=CONVERT(binary(32),HASHBYTES('SHA2_256',CONVERT(varbinary(1000),@QrPayload)));
    SELECT * FROM MES.FVN_HandlingUnitLabelPrint
    WHERE QrPayloadHash=@QrHash AND QrPayloadSnapshot=@QrPayload
    ORDER BY RequestedAtUtc DESC,LabelPrintId DESC;
END;
GO

/* Make old list filters respect the shared print journal for pallet and production-order identities. */
ALTER PROCEDURE MES.usp_FVN_ComponentPO_PalletData
    @PurchaseOrderId bigint,
    @OnlyUnprinted bit=0,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0 THROW 59640,N'PurchaseOrderId không hợp lệ.',1;
    EXEC MES.usp_FVN_ComponentPO_PalletBuild @PurchaseOrderId=@PurchaseOrderId,@ActorCode=@ActorCode;
    ;WITH x AS
    (
        SELECT p.ComponentPalletId,p.PalletNo,p.QrPayload,p.PalletSeq,p.TotalQty,p.LotCount,p.PartNo,
               l.PartDescription,l.[LineNo],h.PurchaseOrderNo,h.SiteCode,h.SupplierCode,
               h.SupplierNameSnapshot AS SupplierName,
               COUNT(*) OVER(PARTITION BY p.PurchaseOrderLineId) AS PalletCount,
               (SELECT MIN(c.LotIssueDate) FROM MES.FVN_ComponentLot c WHERE c.ComponentPalletId=p.ComponentPalletId) AS LotIssueDate,
               CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_ComponentPalletLabelHistory old
                                 WHERE old.ComponentPalletId=p.ComponentPalletId AND old.ActionCode='INITIAL_PRINT')
                      OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint z
                                 WHERE z.LabelSubjectType='COMPONENT_PALLET' AND z.LabelSubjectId=p.ComponentPalletId
                                   AND z.PrintStatus IN('REQUESTED','PRINTED','FAILED')) THEN 1 ELSE 0 END AS IsPrinted
          FROM MES.FVN_ComponentPallet p
          JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=p.PurchaseOrderLineId
          JOIN MES.FVN_ComponentPurchaseOrder h ON h.PurchaseOrderId=l.PurchaseOrderId
         WHERE l.PurchaseOrderId=@PurchaseOrderId
    )
    SELECT * FROM x WHERE @OnlyUnprinted=0 OR IsPrinted=0 ORDER BY [LineNo],PalletSeq;
END;
GO

ALTER PROCEDURE MES.usp_FVN_ProductionOrder_LabelData
    @ProductionOrderId bigint,
    @LabelKind varchar(10),
    @OnlyUnprinted bit=0
AS
BEGIN
    SET NOCOUNT ON;
    IF @LabelKind NOT IN('CARTON','PALLET') THROW 59641,N'LabelKind không hợp lệ.',1;
    ;WITH x AS
    (
        SELECT l.ProductionOrderLabelId,l.ProductionOrderId,l.LabelKind,l.Seq,l.LabelNo,l.QrPayload,l.Qty,l.PalletCode,
               o.SiteCode,o.OrderNo,o.ProductPartNo,ip.Description AS ProductDescription,o.ProductionDate,
               o.ShiftCode,ISNULL(sh.ShiftName,o.ShiftCode) AS ShiftName,o.DepartmentCode,o.ProductionLineCode,
               ISNULL(p.FactoryName,N'FCC VIET NAM CO.L.T.D') AS FactoryName,
               ISNULL(p.DepartmentText,o.DepartmentCode) AS DepartmentText,
               ISNULL(p.FactoryAddress,N'ĐC: LÔ A5 , KCN THĂNG LONG , THIÊN LỘC ,HÀ NỘI') AS FactoryAddress,
               ISNULL(p.OriginText,N'Việt Nam') AS OriginText,
               COUNT(*) OVER(PARTITION BY l.ProductionOrderId,l.LabelKind) AS LabelCount,
               CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_ProductionOrderLabelHistory old
                                 WHERE old.ProductionOrderLabelId=l.ProductionOrderLabelId AND old.ActionCode='INITIAL_PRINT')
                      OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint z
                                 WHERE z.LabelSubjectType='PRODUCTION_ORDER_LABEL' AND z.LabelSubjectId=l.ProductionOrderLabelId
                                   AND z.PrintStatus IN('REQUESTED','PRINTED')) THEN 1 ELSE 0 END AS IsPrinted
          FROM MES.FVN_ProductionOrderLabel l
          JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
          LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=o.SiteCode AND ip.PartNo=o.ProductPartNo
          LEFT JOIN MES.FVN_ProductionShift sh ON sh.SiteCode=o.SiteCode AND sh.ShiftCode=o.ShiftCode
          LEFT JOIN MES.FVN_ProductionLabelProfile p ON p.SiteCode=o.SiteCode
         WHERE l.ProductionOrderId=@ProductionOrderId AND l.LabelKind=@LabelKind
    )
    SELECT * FROM x WHERE @OnlyUnprinted=0 OR IsPrinted=0 ORDER BY Seq;
END;
GO

/* Pallet claim now consults the shared journal as well as the immutable legacy claim/history rows. */
ALTER PROCEDURE MES.usp_FVN_ComponentLabel_Reserve
    @PurchaseOrderId bigint,
    @TargetKind varchar(10),
    @TargetIdsJson nvarchar(max),
    @ClaimedBy nvarchar(100),
    @TtlMinutes int=15
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0 OR @TargetKind IS NULL OR @TargetKind NOT IN('LOT','PALLET')
       OR NULLIF(LTRIM(RTRIM(@ClaimedBy)),N'') IS NULL OR @TtlMinutes IS NULL OR @TtlMinutes NOT BETWEEN 1 AND 120
        THROW 59642,N'Thông tin giữ chỗ tem không hợp lệ.',1;
    DECLARE @Ids TABLE(TargetId bigint PRIMARY KEY);
    INSERT @Ids SELECT DISTINCT CONVERT(bigint,[value]) FROM OPENJSON(@TargetIdsJson);
    IF NOT EXISTS(SELECT 1 FROM @Ids) THROW 59643,N'Không có tem cần giữ chỗ.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrder WITH(UPDLOCK,HOLDLOCK)
                      WHERE PurchaseOrderId=@PurchaseOrderId)
            THROW 59644,N'Không tìm thấy PO linh kiện.',1;
        DELETE MES.FVN_ComponentLabelClaim
         WHERE PurchaseOrderId=@PurchaseOrderId AND ExpiresAtUtc<=SYSUTCDATETIME();
        DECLARE @Token uniqueidentifier=NEWID(),@Now datetime2(3)=SYSUTCDATETIME();
        IF @TargetKind='LOT'
            INSERT MES.FVN_ComponentLabelClaim
                (TargetKind,TargetId,PurchaseOrderId,ClaimToken,ClaimedBy,ClaimedAtUtc,ExpiresAtUtc)
            SELECT 'LOT',i.TargetId,@PurchaseOrderId,@Token,@ClaimedBy,@Now,DATEADD(MINUTE,@TtlMinutes,@Now)
              FROM @Ids i
              JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=i.TargetId AND c.Status<>'CANCELLED'
              JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
                                                       AND l.PurchaseOrderId=@PurchaseOrderId
             WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentLotLabelHistory old
                               WHERE old.ComponentLotId=i.TargetId AND old.ActionCode='INITIAL_PRINT')
               AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit hu
                               JOIN MES.FVN_HandlingUnitLabelPrint z ON z.LabelSubjectType='HU'
                                AND z.LabelSubjectId=hu.HandlingUnitId
                              WHERE hu.QrPayload=c.QrPayload AND z.PrintStatus IN('REQUESTED','PRINTED'))
               AND NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentLabelClaim k
                               WHERE k.TargetKind='LOT' AND k.TargetId=i.TargetId);
        ELSE
            INSERT MES.FVN_ComponentLabelClaim
                (TargetKind,TargetId,PurchaseOrderId,ClaimToken,ClaimedBy,ClaimedAtUtc,ExpiresAtUtc)
            SELECT 'PALLET',i.TargetId,@PurchaseOrderId,@Token,@ClaimedBy,@Now,DATEADD(MINUTE,@TtlMinutes,@Now)
              FROM @Ids i
              JOIN MES.FVN_ComponentPallet p ON p.ComponentPalletId=i.TargetId
              JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=p.PurchaseOrderLineId
                                                       AND l.PurchaseOrderId=@PurchaseOrderId
             WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPalletLabelHistory old
                               WHERE old.ComponentPalletId=i.TargetId AND old.ActionCode='INITIAL_PRINT')
               AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint z
                               WHERE z.LabelSubjectType='COMPONENT_PALLET' AND z.LabelSubjectId=i.TargetId
                                 AND z.PrintStatus IN('REQUESTED','PRINTED'))
               AND NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentLabelClaim k
                               WHERE k.TargetKind='PALLET' AND k.TargetId=i.TargetId);
        SELECT @Token ClaimToken,k.TargetId FROM MES.FVN_ComponentLabelClaim k
         WHERE k.ClaimToken=@Token ORDER BY k.TargetId;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

/* Fail closed: do not write the ledger if any required object or legacy audit import is incomplete. */
DECLARE @Missing296 TABLE(ObjectName sysname NOT NULL);
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'LabelSubjectType') IS NULL INSERT @Missing296 VALUES(N'FVN_HandlingUnitLabelPrint.LabelSubjectType');
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'LabelSubjectId') IS NULL INSERT @Missing296 VALUES(N'FVN_HandlingUnitLabelPrint.LabelSubjectId');
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'ReprintNote') IS NULL INSERT @Missing296 VALUES(N'FVN_HandlingUnitLabelPrint.ReprintNote');
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'LegacySourceType') IS NULL INSERT @Missing296 VALUES(N'FVN_HandlingUnitLabelPrint.LegacySourceType');
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'LegacySourceId') IS NULL INSERT @Missing296 VALUES(N'FVN_HandlingUnitLabelPrint.LegacySourceId');
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'QrPayloadHash') IS NULL INSERT @Missing296 VALUES(N'FVN_HandlingUnitLabelPrint.QrPayloadHash');
IF COL_LENGTH(N'MES.FVN_FgLotCombine',N'PrintQrPayload') IS NULL INSERT @Missing296 VALUES(N'FVN_FgLotCombine.PrintQrPayload');
IF OBJECT_ID(N'MES.tr_FVN_HULabelPrint_QrSnapshot',N'TR') IS NULL INSERT @Missing296 VALUES(N'tr_FVN_HULabelPrint_QrSnapshot');
IF OBJECT_ID(N'MES.usp_FVN_LabelPrint_Request',N'P') IS NULL INSERT @Missing296 VALUES(N'usp_FVN_LabelPrint_Request');
IF OBJECT_ID(N'MES.usp_FVN_LabelPrint_History',N'P') IS NULL INSERT @Missing296 VALUES(N'usp_FVN_LabelPrint_History');
IF OBJECT_ID(N'MES.usp_FVN_LabelPrint_HistoryByQr',N'P') IS NULL INSERT @Missing296 VALUES(N'usp_FVN_LabelPrint_HistoryByQr');
IF OBJECT_ID(N'MES.usp_FVN_LabelPrint_RegisterLegacyComponentCombine',N'P') IS NULL INSERT @Missing296 VALUES(N'usp_FVN_LabelPrint_RegisterLegacyComponentCombine');
IF OBJECT_ID(N'MES.usp_FVN_FgLotCombine_SetPrintQr',N'P') IS NULL INSERT @Missing296 VALUES(N'usp_FVN_FgLotCombine_SetPrintQr');
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_LabelPrintRequest',N'P') IS NULL INSERT @Missing296 VALUES(N'usp_FVN_HandlingUnit_LabelPrintRequest');
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_LabelPrintHistory',N'P') IS NULL INSERT @Missing296 VALUES(N'usp_FVN_HandlingUnit_LabelPrintHistory');
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_PalletData',N'P') IS NULL INSERT @Missing296 VALUES(N'usp_FVN_ComponentPO_PalletData');
IF OBJECT_ID(N'MES.usp_FVN_ProductionOrder_LabelData',N'P') IS NULL INSERT @Missing296 VALUES(N'usp_FVN_ProductionOrder_LabelData');
IF OBJECT_ID(N'MES.usp_FVN_ComponentLabel_Reserve',N'P') IS NULL INSERT @Missing296 VALUES(N'usp_FVN_ComponentLabel_Reserve');
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_EnsureLabelIdentity',N'P') IS NULL INSERT @Missing296 VALUES(N'usp_FVN_HandlingUnit_EnsureLabelIdentity');
IF EXISTS(SELECT 1 FROM @Missing296)
BEGIN
    SELECT ObjectName AS MissingObject FROM @Missing296 ORDER BY ObjectName;
    THROW 59660,N'Postcondition migration 296 không đạt; xem danh sách MissingObject phía trên, không ghi ledger.',1;
END;

IF (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotLabelHistory h
    JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=h.ComponentLotId
    JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload)
   <>
   (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint
    WHERE LegacySourceType='COMPONENT_LOT_HISTORY')
    THROW 59661,N'Backfill lịch sử tem LOT linh kiện chưa đủ; không ghi ledger.',1;

IF (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentPalletLabelHistory)
   <>
   (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint
    WHERE LegacySourceType='COMPONENT_PALLET_HISTORY')
    THROW 59662,N'Backfill lịch sử tem pallet linh kiện chưa đủ; không ghi ledger.',1;

IF (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOrderLabelHistory)
   <>
   (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint
    WHERE LegacySourceType='PRODUCTION_ORDER_LABEL_HISTORY')
    THROW 59663,N'Backfill lịch sử tem ProductionOrder chưa đủ; không ghi ledger.',1;

IF (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotCombine WHERE Status='ISSUED')
   <>
   (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint
    WHERE LegacySourceType='COMPONENT_LOT_COMBINE_ISSUED')
    THROW 59664,N'Backfill tem ghép linh kiện ISSUED chưa đủ; không ghi ledger.',1;

IF (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOutputPallet p
    JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
    WHERE v.PackageStatus='PRINTED')
   <>
   (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint
    WHERE LegacySourceType='FG_OUTPUT_PALLET_STATUS')
    THROW 59665,N'Backfill phiếu pallet FG chưa đủ; không ghi ledger.',1;

IF (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOutputCarton ct
    JOIN MES.FVN_ProductionOutputPallet p ON p.PalletId=ct.PalletId
    JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
    JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=ct.HandlingUnitId
    WHERE v.PackageStatus='PRINTED')
   <>
   (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint
    WHERE LegacySourceType='FG_OUTPUT_CARTON_STATUS')
    THROW 59666,N'Backfill tem thùng FG chưa đủ; không ghi ledger.',1;
GO

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('296',N'Shared print journal for HU, component/FG pallet, production-order and LOT-combine label identities');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='296';
GO
