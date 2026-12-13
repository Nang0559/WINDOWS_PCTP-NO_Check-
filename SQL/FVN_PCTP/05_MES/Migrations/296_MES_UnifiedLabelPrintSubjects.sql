/*
 Migration 296: extend the single shared label-print ledger to existing non-HU label identities.
 Depends on 293-295, component pallet migration 063, production-order label migration 065, FG package migration 251, component combine 233 and FG combine 290.
 SQL Server 2016 RTM / compatibility 130. Additive; no QR rewriting, stock posting or legacy-history deletion.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME()<>N'FVN_PCTP' THROW 59600,N'Migration 296 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='295')
    THROW 59601,N'Cần migration 295.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='222')
    THROW 59628,N'Cần migration 222.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='224')
    THROW 59629,N'Cần migration 224.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='292')
    THROW 59645,N'Cần migration 292.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='063')
    THROW 59602,N'Cần migration 063.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='065')
    THROW 59603,N'Cần migration 065.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='251')
    THROW 59606,N'Cần migration 251 để xác nhận định danh pallet FG.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='233')
    THROW 59623,N'Cần migration 233 để xác nhận tem ghép linh kiện.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='290')
    THROW 59624,N'Cần migration 290 để xác nhận tem ghép FG.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='291')
    THROW 59646,N'Cần migration 291 để xác nhận trạng thái in tem ghép FG.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentPallet',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOrderLabel',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputPallet',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentLotCombine',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_FgLotCombine',N'U') IS NULL
    THROW 59604,N'Thiếu bảng lịch sử in chung hoặc bảng định danh tem nguồn.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='296')
    THROW 59605,N'Migration 296 đã được ghi nhận; không chạy lại.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint WHERE PrintStatus='REQUESTED')
    THROW 59625,N'Có yêu cầu in đang REQUESTED; cần đối soát kết quả trước khi nâng cấp lịch sử tem.',1;
GO

IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'LabelSubjectType') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD LabelSubjectType varchar(32) NULL;
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'LabelSubjectId') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD LabelSubjectId bigint NULL;
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'ReprintNote') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD ReprintNote nvarchar(300) NULL;
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'LegacySourceType') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD LegacySourceType varchar(32) NULL;
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'LegacySourceId') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD LegacySourceId bigint NULL;
GO
IF COL_LENGTH(N'MES.FVN_FgLotCombine',N'PrintQrPayload') IS NULL
    ALTER TABLE MES.FVN_FgLotCombine ADD PrintQrPayload nvarchar(500) NULL;
GO
IF COL_LENGTH(N'MES.FVN_FgLotCombine',N'PrintLabelTemplateCode') IS NULL
    ALTER TABLE MES.FVN_FgLotCombine ADD PrintLabelTemplateCode nvarchar(80) NULL;
GO
IF COL_LENGTH(N'MES.FVN_FgLotCombine',N'PrintQrLegacyUnknown') IS NULL
    ALTER TABLE MES.FVN_FgLotCombine
        ADD PrintQrLegacyUnknown bit NOT NULL
            CONSTRAINT DF_FVN_FgLotCombine_PrintQrLegacyUnknown DEFAULT(0) WITH VALUES;
GO
/* The script is forward-only and the app must remain closed until ledger 296 is written.
   Re-running after a partial DDL failure therefore still classifies all pre-cutover records. */
UPDATE MES.FVN_FgLotCombine
   SET PrintQrLegacyUnknown=1
 WHERE PrintQrLegacyUnknown=0
   AND PrintQrPayload IS NULL
   AND NOT EXISTS
       (SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint p
        WHERE p.LabelSubjectType='FG_LOT_COMBINE'
          AND p.LabelSubjectId=MES.FVN_FgLotCombine.FgLotCombineId);
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_FgLotCombine') AND name=N'UX_FVN_FgLotCombine_PrintQrPayload')
    CREATE UNIQUE INDEX UX_FVN_FgLotCombine_PrintQrPayload
      ON MES.FVN_FgLotCombine(PrintQrPayload) WHERE PrintQrPayload IS NOT NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint') AND name=N'UX_FVN_HULabelPrint_LegacySource')
    CREATE UNIQUE INDEX UX_FVN_HULabelPrint_LegacySource
      ON MES.FVN_HandlingUnitLabelPrint(LegacySourceType,LegacySourceId)
      WHERE LegacySourceType IS NOT NULL AND LegacySourceId IS NOT NULL;
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'HandlingUnitId') IS NOT NULL
   AND EXISTS
   (
       SELECT 1 FROM sys.columns
       WHERE object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint')
         AND name=N'HandlingUnitId' AND is_nullable=0
   )
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ALTER COLUMN HandlingUnitId bigint NULL;
GO
IF EXISTS
(
    SELECT 1 FROM sys.columns
    WHERE object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint')
      AND name=N'QrPayloadSnapshot' AND max_length=240
)
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint ALTER COLUMN QrPayloadSnapshot nvarchar(500) NOT NULL;
GO
IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint') AND name=N'CK_FVN_HULabelPrint_Subject')
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint DROP CONSTRAINT CK_FVN_HULabelPrint_Subject;
GO
ALTER TABLE MES.FVN_HandlingUnitLabelPrint WITH CHECK ADD CONSTRAINT CK_FVN_HULabelPrint_Subject
CHECK
(
    (HandlingUnitId IS NOT NULL AND LabelSubjectType IS NULL AND LabelSubjectId IS NULL)
    OR
    (HandlingUnitId IS NULL AND LabelSubjectType IN('COMPONENT_PALLET','PRODUCTION_ORDER_LABEL','FG_OUTPUT_PALLET','COMPONENT_LOT_COMBINE','FG_LOT_COMBINE')
     AND LabelSubjectId IS NOT NULL)
);
GO
IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint') AND name=N'CK_FVN_HULabelPrint_Purpose')
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint DROP CONSTRAINT CK_FVN_HULabelPrint_Purpose;
GO
ALTER TABLE MES.FVN_HandlingUnitLabelPrint WITH CHECK ADD CONSTRAINT CK_FVN_HULabelPrint_Purpose
CHECK(PrintPurpose IN('ORIGINAL','REPRINT','LEGACY'));
GO
IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint') AND name=N'CK_FVN_HULabelPrint_Reason')
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint DROP CONSTRAINT CK_FVN_HULabelPrint_Reason;
GO
ALTER TABLE MES.FVN_HandlingUnitLabelPrint WITH CHECK ADD CONSTRAINT CK_FVN_HULabelPrint_Reason
CHECK
(
    (PrintPurpose='ORIGINAL' AND ReprintReason IS NULL AND PreviousLabelDisposition IS NULL)
    OR
    (PrintPurpose='REPRINT' AND ReprintReason IN('DAMAGED','FADED','UNREADABLE','LOST','PRINT_ERROR','OTHER')
     AND PreviousLabelDisposition IN('REMOVED','DESTROYED','LOST','NOT_PRESENT'))
    OR
    (PrintPurpose='LEGACY' AND ReprintReason IS NULL AND PreviousLabelDisposition IS NULL)
);
GO
IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint') AND name=N'CK_FVN_HULabelPrint_Status')
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint DROP CONSTRAINT CK_FVN_HULabelPrint_Status;
GO
ALTER TABLE MES.FVN_HandlingUnitLabelPrint WITH CHECK ADD CONSTRAINT CK_FVN_HULabelPrint_Status
CHECK(PrintStatus IN('REQUESTED','PRINTED','FAILED','CANCELLED','LEGACY_UNK'));
GO

/* Import old component-carton print history into the shared HU history without inventing printer data.
   Only LOTs that actually have legacy print-history rows get a shell; no stock/content is created. */
IF EXISTS
(
    SELECT 1
    FROM MES.FVN_ComponentLot c
    JOIN MES.FVN_ComponentLotLabelHistory old ON old.ComponentLotId=c.ComponentLotId
    LEFT JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload
    WHERE hu.HandlingUnitId IS NULL
      AND (c.ReceivedQty>0 OR c.Status IN('PARTIALLY_RECEIVED','RECEIVED','CANCELLED'))
)
    THROW 59627,N'Có LOT đã nhận hoặc đã hủy nhưng chưa có HU identity; dừng để đối soát, không tạo HU giả.',1;

IF OBJECT_ID('tempdb..#M296LegacyLots') IS NOT NULL DROP TABLE #M296LegacyLots;
SELECT DISTINCT c.ComponentLotId,c.SiteCode,c.LotNo,c.TemNo,c.QrPayload,
       LEFT(N'TEM-'+c.LotNo+N'-'+CONVERT(nvarchar(10),ISNULL(c.TemNo,0)),80) AS ContainerCode
INTO #M296LegacyLots
FROM MES.FVN_ComponentLot c
JOIN MES.FVN_ComponentLotLabelHistory old ON old.ComponentLotId=c.ComponentLotId
WHERE c.Status<>'CANCELLED';

IF EXISTS(SELECT 1 FROM #M296LegacyLots WHERE QrPayload IS NULL OR LEN(QrPayload)=0 OR LEN(QrPayload)>120)
    THROW 59607,N'Có QR LOT cũ rỗng hoặc vượt 120 ký tự; dừng để đối soát trước khi tạo HU.',1;
IF EXISTS(SELECT QrPayload FROM #M296LegacyLots GROUP BY QrPayload HAVING COUNT(*)>1)
    THROW 59608,N'Một QR component đang thuộc nhiều LOT; dừng để đối soát.',1;
IF EXISTS
(
    SELECT 1 FROM #M296LegacyLots x
    JOIN MES.FVN_HandlingUnit h ON h.QrPayload=x.QrPayload
    WHERE h.SiteCode<>x.SiteCode
)
    THROW 59609,N'QR component đã ánh xạ sang HU khác Site; dừng để đối soát.',1;
IF EXISTS
(
    SELECT 1 FROM #M296LegacyLots x
    JOIN MES.FVN_HandlingUnit h ON h.SiteCode=x.SiteCode AND h.ContainerCode=x.ContainerCode
    WHERE h.QrPayload<>x.QrPayload
)
    THROW 59621,N'ContainerCode component bị trùng với HU khác; dừng để đối soát.',1;
IF EXISTS
(
    SELECT SiteCode,ContainerCode FROM #M296LegacyLots
    GROUP BY SiteCode,ContainerCode HAVING COUNT(*)>1
)
    THROW 59622,N'ContainerCode component bị trùng giữa các LOT cũ; dừng để đối soát.',1;

BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @CreatedHu TABLE(HandlingUnitId bigint NOT NULL,QrPayload nvarchar(120) NOT NULL);
    INSERT MES.FVN_HandlingUnit
        (SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
    OUTPUT inserted.HandlingUnitId,inserted.QrPayload INTO @CreatedHu(HandlingUnitId,QrPayload)
    SELECT x.SiteCode,x.ContainerCode,x.QrPayload,'BOX','SEALED',N'MIGRATION-296',N'MIGRATION-296',SYSUTCDATETIME()
    FROM #M296LegacyLots x
    WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit h WHERE h.QrPayload=x.QrPayload);

    INSERT MES.FVN_HandlingUnitLifecycle
        (HandlingUnitId,LifecycleState,StateChangedAtUtc,StateChangedBy)
    SELECT c.HandlingUnitId,'AWAITING_RECEIPT',SYSUTCDATETIME(),N'MIGRATION-296'
    FROM @CreatedHu c;

    INSERT MES.FVN_HandlingUnitLifecycleEvent
        (HandlingUnitId,EventType,FromState,ToState,SourceDocumentType,SourceDocumentId,IdempotencyKey,ActorCode)
    SELECT c.HandlingUnitId,'HU_CREATED',NULL,'AWAITING_RECEIPT',N'COMPONENT_PO_LOT',
           x.ComponentLotId,N'M296-COMP-HU-'+CONVERT(nvarchar(30),c.HandlingUnitId),N'MIGRATION-296'
    FROM @CreatedHu c
    JOIN #M296LegacyLots x ON x.QrPayload=c.QrPayload;

    INSERT MES.FVN_HandlingUnitLabelPrint
        (HandlingUnitId,PrintPurpose,ReprintReason,ReprintNote,PreviousLabelDisposition,
         QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,CopyCount,PrintStatus,
         RequestedBy,RequestedAtUtc,PrintedAtUtc,PrinterName,WorkstationName,LegacySourceType,LegacySourceId,IdempotencyKey)
    SELECT hu.HandlingUnitId,'LEGACY',NULL,
           LEFT(N'Legacy component carton action='+old.ActionCode+N'; '+ISNULL(old.Reason,N''),300),
           NULL,c.QrPayload,N'LEGACY_COMPONENT_CARTON',N'LEGACY',
           CASE WHEN old.CopyCount>0 THEN old.CopyCount ELSE 1 END,'PRINTED',
           COALESCE(NULLIF(old.RequestedBy,N''),N'LEGACY-UNKNOWN'),old.RequestedAtUtc,old.RequestedAtUtc,
           N'LEGACY-UNKNOWN',N'LEGACY-UNKNOWN',N'COMPONENT_LOT_LABEL_HISTORY',old.LabelHistoryId,
           N'M296-COMP-LOT-'+CONVERT(nvarchar(30),old.LabelHistoryId)
    FROM MES.FVN_ComponentLotLabelHistory old
    JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=old.ComponentLotId
    JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload
    WHERE c.Status<>'CANCELLED'
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint p
                     WHERE p.IdempotencyKey=N'M296-COMP-LOT-'+CONVERT(nvarchar(30),old.LabelHistoryId));

    /* PackageStatus=PRINTED is the pre-296 operator-confirmed print evidence for FG output cartons and pallet vouchers. */
    INSERT MES.FVN_HandlingUnitLabelPrint
        (HandlingUnitId,PrintPurpose,ReprintReason,ReprintNote,PreviousLabelDisposition,
         QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,CopyCount,PrintStatus,
         RequestedBy,RequestedAtUtc,PrintedAtUtc,PrinterName,WorkstationName,LegacySourceType,LegacySourceId,IdempotencyKey)
    SELECT hu.HandlingUnitId,'LEGACY',NULL,N'Legacy FG output package status=PRINTED',NULL,
           hu.QrPayload,N'LEGACY_FG_OUTPUT_CARTON',N'LEGACY',1,'PRINTED',
           COALESCE(NULLIF(v.CreatedBy,N''),N'LEGACY-UNKNOWN'),v.CreatedAtUtc,v.CreatedAtUtc,
           N'LEGACY-UNKNOWN',N'LEGACY-UNKNOWN',N'FG_OUTPUT_PACKAGE_CARTON',ct.CartonId,
           N'M296-FG-CARTON-'+CONVERT(nvarchar(30),ct.CartonId)
    FROM MES.FVN_ProductionOutputPalletVoucher v
    JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
    JOIN MES.FVN_ProductionOutputCarton ct ON ct.PalletId=p.PalletId
    JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=ct.HandlingUnitId
    WHERE v.PackageStatus='PRINTED'
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint x
                     WHERE x.IdempotencyKey=N'M296-FG-CARTON-'+CONVERT(nvarchar(30),ct.CartonId));

    INSERT MES.FVN_HandlingUnitLabelPrint
        (LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,PreviousLabelDisposition,
         QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,CopyCount,PrintStatus,
         RequestedBy,RequestedAtUtc,PrintedAtUtc,PrinterName,WorkstationName,LegacySourceType,LegacySourceId,IdempotencyKey)
    SELECT 'FG_OUTPUT_PALLET',p.PalletId,'LEGACY',NULL,N'Legacy FG output package status=PRINTED',NULL,
           p.QrPayload,N'LEGACY_FG_OUTPUT_PALLET',N'LEGACY',1,'PRINTED',
           COALESCE(NULLIF(v.CreatedBy,N''),N'LEGACY-UNKNOWN'),v.CreatedAtUtc,v.CreatedAtUtc,
           N'LEGACY-UNKNOWN',N'LEGACY-UNKNOWN',N'FG_OUTPUT_PACKAGE_PALLET',p.PalletId,
           N'M296-FG-PALLET-'+CONVERT(nvarchar(30),p.PalletId)
    FROM MES.FVN_ProductionOutputPalletVoucher v
    JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
    WHERE v.PackageStatus='PRINTED'
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint x
                     WHERE x.IdempotencyKey=N'M296-FG-PALLET-'+CONVERT(nvarchar(30),p.PalletId));

    /* Existing combine records have no reliable print log. Preserve that uncertainty explicitly:
       force the first post-migration physical copy through REPRINT/reconciliation rather than duplicate ORIGINAL. */
    INSERT MES.FVN_HandlingUnitLabelPrint
        (LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,PreviousLabelDisposition,
         QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,CopyCount,PrintStatus,FailureReason,
         RequestedBy,RequestedAtUtc,PrintedAtUtc,PrinterName,WorkstationName,LegacySourceType,LegacySourceId,IdempotencyKey)
    SELECT 'COMPONENT_LOT_COMBINE',g.ComponentLotCombineId,'LEGACY',NULL,
           N'Legacy combine QR; historical physical print result is unknown.',NULL,
           g.QrPayload,N'LEGACY_COMPONENT_COMBINE',N'LEGACY',1,'LEGACY_UNK',
           N'Legacy print evidence was not retained; reconcile before issuing a replacement label.',
           COALESCE(NULLIF(g.CreatedBy,N''),N'LEGACY-UNKNOWN'),g.CreatedAtUtc,NULL,NULL,NULL,N'COMPONENT_LOT_COMBINE',g.ComponentLotCombineId,
           N'M296-COMP-COMBINE-'+CONVERT(nvarchar(30),g.ComponentLotCombineId)
    FROM MES.FVN_ComponentLotCombine g
    WHERE g.Status<>'VOID'
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint x
                     WHERE x.IdempotencyKey=N'M296-COMP-COMBINE-'+CONVERT(nvarchar(30),g.ComponentLotCombineId));

    INSERT MES.FVN_HandlingUnitLabelPrint
        (LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,PreviousLabelDisposition,
         QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,CopyCount,PrintStatus,FailureReason,
         RequestedBy,RequestedAtUtc,PrintedAtUtc,PrinterName,WorkstationName,LegacySourceType,LegacySourceId,IdempotencyKey)
    SELECT 'FG_LOT_COMBINE',g.FgLotCombineId,'LEGACY',NULL,
           N'Legacy combine QR; historical physical print result is unknown.',NULL,
           g.PrintQrPayload,N'LEGACY_FG_COMBINE',N'LEGACY',1,'LEGACY_UNK',
           N'Legacy print evidence was not retained; reconcile before issuing a replacement label.',
           COALESCE(NULLIF(g.CreatedBy,N''),N'LEGACY-UNKNOWN'),g.CreatedAtUtc,NULL,NULL,NULL,N'FG_LOT_COMBINE',g.FgLotCombineId,
           N'M296-FG-COMBINE-'+CONVERT(nvarchar(30),g.FgLotCombineId)
    FROM MES.FVN_FgLotCombine g
    WHERE g.Status<>'VOID' AND g.PrintQrPayload IS NOT NULL
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint x
                     WHERE x.IdempotencyKey=N'M296-FG-COMBINE-'+CONVERT(nvarchar(30),g.FgLotCombineId));

    INSERT MES.FVN_HandlingUnitLabelPrint
        (LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,PreviousLabelDisposition,
         QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,CopyCount,PrintStatus,
         RequestedBy,RequestedAtUtc,PrintedAtUtc,PrinterName,WorkstationName,LegacySourceType,LegacySourceId,IdempotencyKey)
    SELECT 'COMPONENT_PALLET',p.ComponentPalletId,'LEGACY',NULL,
           LEFT(N'Legacy pallet action='+old.ActionCode+N'; '+ISNULL(old.Reason,N''),300),NULL,
           p.QrPayload,N'LEGACY_COMPONENT_PALLET',N'LEGACY',1,'PRINTED',
           COALESCE(NULLIF(old.RequestedBy,N''),N'LEGACY-UNKNOWN'),old.RequestedAtUtc,old.RequestedAtUtc,
           N'LEGACY-UNKNOWN',N'LEGACY-UNKNOWN',N'COMPONENT_PALLET_LABEL_HISTORY',old.PalletLabelHistoryId,
           N'M296-COMP-PALLET-'+CONVERT(nvarchar(30),old.PalletLabelHistoryId)
    FROM MES.FVN_ComponentPalletLabelHistory old
    JOIN MES.FVN_ComponentPallet p ON p.ComponentPalletId=old.ComponentPalletId
    WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint x
                     WHERE x.IdempotencyKey=N'M296-COMP-PALLET-'+CONVERT(nvarchar(30),old.PalletLabelHistoryId));

    INSERT MES.FVN_HandlingUnitLabelPrint
        (LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,PreviousLabelDisposition,
         QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,CopyCount,PrintStatus,
         RequestedBy,RequestedAtUtc,PrintedAtUtc,PrinterName,WorkstationName,LegacySourceType,LegacySourceId,IdempotencyKey)
    SELECT 'PRODUCTION_ORDER_LABEL',l.ProductionOrderLabelId,'LEGACY',NULL,
           LEFT(N'Legacy production label action='+old.ActionCode+N'; '+ISNULL(old.Reason,N''),300),NULL,
           l.QrPayload,N'LEGACY_PRODUCTION_ORDER_LABEL',N'LEGACY',1,'PRINTED',
           COALESCE(NULLIF(old.RequestedBy,N''),N'LEGACY-UNKNOWN'),old.RequestedAtUtc,old.RequestedAtUtc,
           N'LEGACY-UNKNOWN',N'LEGACY-UNKNOWN',N'PRODUCTION_ORDER_LABEL_HISTORY',old.LabelHistoryId,
           N'M296-PROD-LABEL-'+CONVERT(nvarchar(30),old.LabelHistoryId)
    FROM MES.FVN_ProductionOrderLabelHistory old
    JOIN MES.FVN_ProductionOrderLabel l ON l.ProductionOrderLabelId=old.ProductionOrderLabelId
    WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint x
                     WHERE x.IdempotencyKey=N'M296-PROD-LABEL-'+CONVERT(nvarchar(30),old.LabelHistoryId));

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint') AND name=N'IX_FVN_HULabelPrint_Subject_Time')
    CREATE INDEX IX_FVN_HULabelPrint_Subject_Time
      ON MES.FVN_HandlingUnitLabelPrint(LabelSubjectType,LabelSubjectId,RequestedAtUtc DESC,LabelPrintId DESC)
      INCLUDE(PrintPurpose,ReprintReason,ReprintNote,PreviousLabelDisposition,PrintStatus,CopyCount,LabelTemplateCode,LabelTemplateVersion)
      WHERE LabelSubjectType IS NOT NULL;
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'QrPayloadHash') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitLabelPrint
        ADD QrPayloadHash AS CONVERT(binary(32),HASHBYTES('SHA2_256',QrPayloadSnapshot)) PERSISTED;
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint') AND name=N'IX_FVN_HULabelPrint_Qr_Time')
    CREATE INDEX IX_FVN_HULabelPrint_Qr_Time
      ON MES.FVN_HandlingUnitLabelPrint(QrPayloadHash,RequestedAtUtc DESC,LabelPrintId DESC)
      INCLUDE(QrPayloadSnapshot,HandlingUnitId,LabelSubjectType,LabelSubjectId,PrintPurpose,PrintStatus);
GO

/* Keep the QR/replace invariant for both HU and non-HU subjects. */
ALTER TRIGGER MES.tr_FVN_HULabelPrint_QrSnapshot
ON MES.FVN_HandlingUnitLabelPrint
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=i.HandlingUnitId
        WHERE i.QrPayloadSnapshot<>h.QrPayload
    )
        THROW 59610,N'QR snapshot phải khớp QR HU hiện hữu.',1;

    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_HandlingUnitLabelPrint p ON p.LabelPrintId=i.ReplacesLabelPrintId
        WHERE p.QrPayloadSnapshot<>i.QrPayloadSnapshot
           OR
           (
               i.HandlingUnitId IS NOT NULL
               AND (p.HandlingUnitId IS NULL OR p.HandlingUnitId<>i.HandlingUnitId)
           )
           OR
           (
               i.HandlingUnitId IS NULL
               AND (p.HandlingUnitId IS NOT NULL
                    OR p.LabelSubjectType<>i.LabelSubjectType
                    OR p.LabelSubjectId<>i.LabelSubjectId)
           )
    )
        THROW 59611,N'Tem thay thế phải thuộc cùng định danh và cùng QR.',1;
END;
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
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    SET @LabelTemplateCode=NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'');
    IF @FgLotCombineId IS NULL OR @FgLotCombineId<=0 OR @QrPayload IS NULL OR @LabelTemplateCode IS NULL
        THROW 59640,N'Thiếu định danh tem ghép FG, QR in hoặc mã mẫu tem.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @ExistingQr nvarchar(500),@Status varchar(8),@LegacyUnknown bit,@CreatedAtUtc datetime2(3),@CreatedBy nvarchar(128),
                @PrintCount int,@PrintedAtUtc datetime2(3),@PrintedBy nvarchar(128);
        SELECT @ExistingQr=PrintQrPayload,@Status=Status,@LegacyUnknown=PrintQrLegacyUnknown,
               @CreatedAtUtc=CreatedAtUtc,@CreatedBy=CreatedBy,
               @PrintCount=PrintCount,@PrintedAtUtc=PrintedAtUtc,@PrintedBy=PrintedBy
          FROM MES.FVN_FgLotCombine WITH(UPDLOCK,HOLDLOCK)
         WHERE FgLotCombineId=@FgLotCombineId;
        IF @Status IS NULL THROW 59641,N'Không tìm thấy chứng từ ghép LOT FG.',1;
        IF @Status='VOID' THROW 59642,N'Chứng từ ghép LOT FG đã VOID.',1;
        IF @ExistingQr IS NOT NULL AND @ExistingQr<>@QrPayload
            THROW 59643,N'QR in đã được gắn với chứng từ ghép FG; không được thay đổi alias.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_FgLotCombine WHERE PrintQrPayload=@QrPayload AND FgLotCombineId<>@FgLotCombineId)
            THROW 59644,N'QR in đã thuộc chứng từ ghép FG khác.',1;
        UPDATE MES.FVN_FgLotCombine
           SET PrintQrPayload=@QrPayload,
               PrintLabelTemplateCode=CASE WHEN PrintLabelTemplateCode IS NULL THEN @LabelTemplateCode ELSE PrintLabelTemplateCode END,
               PrintQrLegacyUnknown=0
         WHERE FgLotCombineId=@FgLotCombineId;

        IF @LegacyUnknown=1 AND NOT EXISTS
        (
            SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
             WHERE LabelSubjectType='FG_LOT_COMBINE' AND LabelSubjectId=@FgLotCombineId
        )
        BEGIN
            INSERT MES.FVN_HandlingUnitLabelPrint
                (LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,
                 PreviousLabelDisposition,QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,
                 CopyCount,PrintStatus,FailureReason,RequestedBy,RequestedAtUtc,
                 PrintedAtUtc,PrinterName,WorkstationName,LegacySourceType,LegacySourceId,IdempotencyKey)
            VALUES
                ('FG_LOT_COMBINE',@FgLotCombineId,'LEGACY',NULL,
                 CASE WHEN ISNULL(@PrintCount,0)>0
                      THEN N'Imported from legacy FG combine PrintCount='+CONVERT(nvarchar(20),@PrintCount)
                      ELSE N'Legacy FG combine QR alias; prior physical print result is unknown.' END,
                 NULL,@QrPayload,N'LEGACY_FG_COMBINE',N'LEGACY',
                 CASE WHEN ISNULL(@PrintCount,0)>0 THEN @PrintCount ELSE 1 END,
                 CASE WHEN ISNULL(@PrintCount,0)>0 THEN 'PRINTED' ELSE 'LEGACY_UNK' END,
                 CASE WHEN ISNULL(@PrintCount,0)>0 THEN NULL
                      ELSE N'Legacy print evidence was not retained; reconcile before issuing a replacement label.' END,
                 COALESCE(NULLIF(@PrintedBy,N''),NULLIF(@CreatedBy,N''),N'LEGACY-UNKNOWN'),@CreatedAtUtc,
                 CASE WHEN ISNULL(@PrintCount,0)>0 THEN COALESCE(@PrintedAtUtc,@CreatedAtUtc) ELSE NULL END,
                 CASE WHEN ISNULL(@PrintCount,0)>0 THEN N'LEGACY-UNKNOWN' ELSE NULL END,
                 CASE WHEN ISNULL(@PrintCount,0)>0 THEN N'LEGACY-UNKNOWN' ELSE NULL END,
                 'FG_LOT_COMBINE',@FgLotCombineId,
                 N'M296-FG-COMBINE-'+CONVERT(nvarchar(30),@FgLotCombineId));
        END;
        COMMIT TRANSACTION;
        SELECT FgLotCombineId,QrPayload,PrintQrPayload,PrintLabelTemplateCode
          FROM MES.FVN_FgLotCombine WHERE FgLotCombineId=@FgLotCombineId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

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
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @LabelSubjectType=UPPER(LTRIM(RTRIM(ISNULL(@LabelSubjectType,''))));
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    SET @PrintPurpose=UPPER(LTRIM(RTRIM(ISNULL(@PrintPurpose,''))));
    SET @ReprintReason=UPPER(NULLIF(LTRIM(RTRIM(ISNULL(@ReprintReason,''))),''));
    SET @PreviousLabelDisposition=UPPER(NULLIF(LTRIM(RTRIM(ISNULL(@PreviousLabelDisposition,''))),''));
    SET @ReprintNote=NULLIF(LTRIM(RTRIM(@ReprintNote)),N'');
    SET @LabelTemplateCode=NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'');
    SET @LabelTemplateVersion=NULLIF(LTRIM(RTRIM(@LabelTemplateVersion)),N'');
    SET @RequestedBy=NULLIF(LTRIM(RTRIM(@RequestedBy)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');

    IF @LabelSubjectType NOT IN('COMPONENT_PALLET','PRODUCTION_ORDER_LABEL','FG_OUTPUT_PALLET','COMPONENT_LOT_COMBINE','FG_LOT_COMBINE')
       OR @LabelSubjectId IS NULL OR @LabelSubjectId<=0 OR @QrPayload IS NULL
       OR @LabelTemplateCode IS NULL OR @LabelTemplateVersion IS NULL
       OR @RequestedBy IS NULL OR @IdempotencyKey IS NULL OR @CopyCount IS NULL OR @CopyCount<=0
        THROW 59612,N'Thiếu định danh tem, QR, mẫu, người yêu cầu hoặc số bản in không hợp lệ.',1;
    IF @PrintPurpose NOT IN('ORIGINAL','REPRINT')
        THROW 59613,N'PrintPurpose chỉ nhận ORIGINAL hoặc REPRINT.',1;
    IF @PrintPurpose='ORIGINAL' AND
       (@ReprintReason IS NOT NULL OR @ReprintNote IS NOT NULL OR @PreviousLabelDisposition IS NOT NULL OR @ReplacesLabelPrintId IS NOT NULL)
        THROW 59614,N'Tem ORIGINAL không được khai báo thông tin in lại.',1;
    IF @PrintPurpose='REPRINT' AND
       (@ReprintReason NOT IN('DAMAGED','FADED','UNREADABLE','LOST','PRINT_ERROR','OTHER')
        OR @PreviousLabelDisposition NOT IN('REMOVED','DESTROYED','LOST','NOT_PRESENT'))
        THROW 59615,N'Tem REPRINT bắt buộc có mã lý do và cách xử lý tem cũ.',1;

    DECLARE @SourceQr nvarchar(500),@SourceFound bit=0,@SourceStatus varchar(8)=NULL;
    BEGIN TRY
        BEGIN TRANSACTION;

        IF @LabelSubjectType='COMPONENT_PALLET'
        BEGIN
            SELECT @SourceQr=QrPayload,@SourceFound=1
              FROM MES.FVN_ComponentPallet WITH(UPDLOCK,HOLDLOCK)
             WHERE ComponentPalletId=@LabelSubjectId;
        END
        ELSE IF @LabelSubjectType='FG_OUTPUT_PALLET'
        BEGIN
            SELECT @SourceQr=QrPayload,@SourceFound=1
              FROM MES.FVN_ProductionOutputPallet WITH(UPDLOCK,HOLDLOCK)
             WHERE PalletId=@LabelSubjectId;
        END
        ELSE IF @LabelSubjectType='COMPONENT_LOT_COMBINE'
        BEGIN
            SELECT @SourceQr=QrPayload,@SourceStatus=Status,@SourceFound=1
              FROM MES.FVN_ComponentLotCombine WITH(UPDLOCK,HOLDLOCK)
             WHERE ComponentLotCombineId=@LabelSubjectId;
        END
        ELSE IF @LabelSubjectType='FG_LOT_COMBINE'
        BEGIN
            SELECT @SourceQr=PrintQrPayload,@SourceStatus=Status,@SourceFound=CASE WHEN PrintQrPayload IS NULL THEN 0 ELSE 1 END
              FROM MES.FVN_FgLotCombine WITH(UPDLOCK,HOLDLOCK)
             WHERE FgLotCombineId=@LabelSubjectId;
        END
        ELSE
        BEGIN
            SELECT @SourceQr=QrPayload,@SourceFound=1
              FROM MES.FVN_ProductionOrderLabel WITH(UPDLOCK,HOLDLOCK)
             WHERE ProductionOrderLabelId=@LabelSubjectId;
        END;
        IF @SourceFound=0 OR @SourceQr<>@QrPayload
            THROW 59616,N'QR không khớp định danh tem nguồn. Không được tự tạo hoặc thay QR.',1;
        IF @SourceStatus='VOID'
            THROW 59626,N'Định danh tem ghép đã VOID; không được in hoặc in lại.',1;

        DECLARE @ExistingId bigint;
        SELECT @ExistingId=LabelPrintId
          FROM MES.FVN_HandlingUnitLabelPrint WITH(UPDLOCK,HOLDLOCK)
         WHERE IdempotencyKey=@IdempotencyKey;

        IF @ExistingId IS NOT NULL
        BEGIN
            IF NOT EXISTS
            (
                SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
                 WHERE LabelPrintId=@ExistingId
                   AND HandlingUnitId IS NULL
                   AND LabelSubjectType=@LabelSubjectType
                   AND LabelSubjectId=@LabelSubjectId
                   AND QrPayloadSnapshot=@QrPayload
                   AND PrintPurpose=@PrintPurpose
                   AND ISNULL(ReprintReason,'')=ISNULL(@ReprintReason,'')
                   AND ISNULL(ReprintNote,N'')=ISNULL(@ReprintNote,N'')
                   AND ISNULL(PreviousLabelDisposition,'')=ISNULL(@PreviousLabelDisposition,'')
                   AND ISNULL(ReplacesLabelPrintId,0)=ISNULL(@ReplacesLabelPrintId,0)
                   AND LabelTemplateCode=@LabelTemplateCode
                   AND LabelTemplateVersion=@LabelTemplateVersion
                   AND CopyCount=@CopyCount
                   AND RequestedBy=@RequestedBy
            )
                THROW 59617,N'IdempotencyKey đã được dùng cho yêu cầu in khác.',1;
            COMMIT TRANSACTION;
            SELECT * FROM MES.FVN_HandlingUnitLabelPrint WHERE LabelPrintId=@ExistingId;
            RETURN;
        END;

        IF EXISTS
        (
            SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint WITH(UPDLOCK,HOLDLOCK)
             WHERE LabelSubjectType=@LabelSubjectType AND LabelSubjectId=@LabelSubjectId
               AND PrintStatus='REQUESTED'
        )
            THROW 59618,N'Định danh tem đang có yêu cầu in chưa kết thúc; cần đối soát trước.',1;

        IF @PrintPurpose='ORIGINAL' AND EXISTS
        (
            SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
             WHERE LabelSubjectType=@LabelSubjectType AND LabelSubjectId=@LabelSubjectId
               AND PrintStatus IN('PRINTED','LEGACY_UNK')
        )
            THROW 59619,N'Tem đã có bản in hoặc trạng thái in cũ chưa xác định. Hãy dùng chức năng in lại.',1;

        IF @PrintPurpose='REPRINT' AND EXISTS
        (
            SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
             WHERE LabelSubjectType=@LabelSubjectType AND LabelSubjectId=@LabelSubjectId
               AND PrintStatus IN('PRINTED','LEGACY_UNK')
        )
        BEGIN
            IF @ReplacesLabelPrintId IS NULL OR NOT EXISTS
            (
                SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
                 WHERE LabelPrintId=@ReplacesLabelPrintId
                   AND LabelSubjectType=@LabelSubjectType AND LabelSubjectId=@LabelSubjectId
                   AND QrPayloadSnapshot=@QrPayload AND PrintStatus IN('PRINTED','LEGACY_UNK')
            )
                THROW 59620,N'Phải chỉ rõ bản in thành công của cùng định danh tem cần thay thế.',1;
        END;

        INSERT MES.FVN_HandlingUnitLabelPrint
        (
            HandlingUnitId,LabelSubjectType,LabelSubjectId,PrintPurpose,ReprintReason,ReprintNote,
            PreviousLabelDisposition,ReplacesLabelPrintId,QrPayloadSnapshot,LabelTemplateCode,
            LabelTemplateVersion,CopyCount,PrintStatus,RequestedBy,IdempotencyKey
        )
        VALUES
        (
            NULL,@LabelSubjectType,@LabelSubjectId,@PrintPurpose,@ReprintReason,@ReprintNote,
            @PreviousLabelDisposition,@ReplacesLabelPrintId,@QrPayload,@LabelTemplateCode,
            @LabelTemplateVersion,@CopyCount,'REQUESTED',@RequestedBy,@IdempotencyKey
        );
        DECLARE @LabelPrintId bigint=SCOPE_IDENTITY();
        COMMIT TRANSACTION;
        SELECT * FROM MES.FVN_HandlingUnitLabelPrint WHERE LabelPrintId=@LabelPrintId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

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

IF OBJECT_ID(N'MES.usp_FVN_LabelPrint_HistoryByQr',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_LabelPrint_HistoryByQr AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_LabelPrint_HistoryByQr
    @QrPayload nvarchar(500)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT p.*,
           h.SiteCode,h.ContainerCode,h.HandlingUnitStatus
      FROM MES.FVN_HandlingUnitLabelPrint p
      LEFT JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=p.HandlingUnitId
     WHERE p.QrPayloadHash=CONVERT(binary(32),HASHBYTES('SHA2_256',@QrPayload))
       AND p.QrPayloadSnapshot=@QrPayload
     ORDER BY p.RequestedAtUtc DESC,p.LabelPrintId DESC;
END;
GO

/* Keep the legacy pickers in sync with the unified ledger; do not rely on old per-module history tables for new prints. */
IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_PalletData',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPO_PalletData AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPO_PalletData
    @PurchaseOrderId bigint,
    @OnlyUnprinted bit=0,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    EXEC MES.usp_FVN_ComponentPO_PalletBuild @PurchaseOrderId=@PurchaseOrderId,@ActorCode=@ActorCode;
    ;WITH x AS
    (
        SELECT p.ComponentPalletId,p.PalletNo,p.QrPayload,p.PalletSeq,p.TotalQty,p.LotCount,p.PartNo,
               l.PartDescription,l.[LineNo],h.PurchaseOrderNo,h.SiteCode,h.SupplierCode,
               h.SupplierNameSnapshot AS SupplierName,
               COUNT(*) OVER(PARTITION BY p.PurchaseOrderLineId) AS PalletCount,
               (SELECT MIN(c.LotIssueDate) FROM MES.FVN_ComponentLot c WHERE c.ComponentPalletId=p.ComponentPalletId) AS LotIssueDate,
               CASE WHEN EXISTS
                    (SELECT 1 FROM MES.FVN_ComponentPalletLabelHistory y
                     WHERE y.ComponentPalletId=p.ComponentPalletId AND y.ActionCode='INITIAL_PRINT')
                     OR EXISTS
                    (SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint q
                     WHERE q.LabelSubjectType='COMPONENT_PALLET' AND q.LabelSubjectId=p.ComponentPalletId
                       AND q.PrintStatus IN('REQUESTED','PRINTED','LEGACY_UNK'))
                    THEN 1 ELSE 0 END AS IsPrinted
          FROM MES.FVN_ComponentPallet p
          JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=p.PurchaseOrderLineId
          JOIN MES.FVN_ComponentPurchaseOrder h ON h.PurchaseOrderId=l.PurchaseOrderId
         WHERE l.PurchaseOrderId=@PurchaseOrderId
    )
    SELECT * FROM x WHERE @OnlyUnprinted=0 OR IsPrinted=0 ORDER BY [LineNo],PalletSeq;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ProductionOrder_LabelData',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOrder_LabelData AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOrder_LabelData
    @ProductionOrderId bigint,
    @LabelKind varchar(10),
    @OnlyUnprinted bit=0
AS
BEGIN
    SET NOCOUNT ON;
    IF @LabelKind NOT IN('CARTON','PALLET') THROW 59630,N'LabelKind không hợp lệ.',1;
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
               CASE WHEN EXISTS
                    (SELECT 1 FROM MES.FVN_ProductionOrderLabelHistory h
                     WHERE h.ProductionOrderLabelId=l.ProductionOrderLabelId AND h.ActionCode='INITIAL_PRINT')
                     OR EXISTS
                    (SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint q
                     WHERE q.LabelSubjectType='PRODUCTION_ORDER_LABEL' AND q.LabelSubjectId=l.ProductionOrderLabelId
                       AND q.PrintStatus IN('REQUESTED','PRINTED','LEGACY_UNK'))
                    THEN 1 ELSE 0 END AS IsPrinted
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

/* Keep the component first-print claim in step with the unified pallet history. */
ALTER PROCEDURE MES.usp_FVN_ComponentLabel_Reserve
    @PurchaseOrderId bigint,
    @TargetKind varchar(10),
    @TargetIdsJson nvarchar(max),
    @ClaimedBy nvarchar(100),
    @TtlMinutes int=15
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0 THROW 59631,N'PurchaseOrderId không hợp lệ.',1;
    IF @TargetKind NOT IN('LOT','PALLET') THROW 59632,N'TargetKind không hợp lệ.',1;
    IF NULLIF(LTRIM(RTRIM(@ClaimedBy)),N'') IS NULL THROW 59633,N'Thiếu người giữ chỗ.',1;
    IF @TtlMinutes IS NULL OR @TtlMinutes<1 OR @TtlMinutes>120 THROW 59634,N'TTL giữ chỗ không hợp lệ.',1;
    DECLARE @Ids TABLE(TargetId bigint PRIMARY KEY);
    INSERT @Ids SELECT DISTINCT CONVERT(bigint,[value]) FROM OPENJSON(@TargetIdsJson);
    IF NOT EXISTS(SELECT 1 FROM @Ids) THROW 59635,N'Không có tem cần giữ chỗ.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrder WITH(UPDLOCK,HOLDLOCK)
                      WHERE PurchaseOrderId=@PurchaseOrderId)
            THROW 59636,N'Không tìm thấy PO linh kiện.',1;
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
                              JOIN MES.FVN_HandlingUnitLabelPrint p ON p.HandlingUnitId=hu.HandlingUnitId
                              WHERE hu.QrPayload=c.QrPayload AND p.PrintStatus IN('REQUESTED','PRINTED'))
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
               AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint x
                              WHERE x.LabelSubjectType='COMPONENT_PALLET' AND x.LabelSubjectId=p.ComponentPalletId
                                AND x.PrintStatus IN('REQUESTED','PRINTED','LEGACY_UNK'))
               AND NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentLabelClaim k
                              WHERE k.TargetKind='PALLET' AND k.TargetId=i.TargetId);

        SELECT @Token ClaimToken,k.TargetId FROM MES.FVN_ComponentLabelClaim k
         WHERE k.ClaimToken=@Token ORDER BY k.TargetId;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='296')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('296',N'Unify HU, component pallet and production-order label print history');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='296';
GO
