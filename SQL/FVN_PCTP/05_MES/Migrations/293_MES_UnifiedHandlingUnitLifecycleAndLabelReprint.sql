/*
 Migration 293: shared Handling Unit lifecycle, transformation lineage and label reprint audit.
 Additive foundation only. Does not alter existing HU/content/stock/receipt/issue/delivery tables.
 SQL Server 2016 RTM / compatibility 130. No CREATE OR ALTER.
 Apply only after reconciling the target DB ledger through migration 292.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59300, N'Migration 293 chỉ chạy trong FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 59301, N'Thiếu MES.FVN_SchemaMigration.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '292')
    THROW 59302, N'Cần xác nhận migration 292 đã được áp dụng trước migration 293.', 1;
IF OBJECT_ID(N'MES.FVN_HandlingUnit', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_MaterialLot', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_PCTPSite', N'U') IS NULL
    THROW 59303, N'Thiếu bảng nền HandlingUnit, MaterialLot hoặc Site.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '293')
    THROW 59304, N'Migration 293 đã được ghi nhận; không chạy lại.', 1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitOperation', N'U') IS NOT NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitOperationLine', N'U') IS NOT NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle', N'U') IS NOT NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycleEvent', N'U') IS NOT NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint', N'U') IS NOT NULL
    THROW 59305, N'Đã tồn tại một phần đối tượng của migration 293. Dừng để kiểm tra, không tự nhận hoặc ghi đè schema.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    /* One business operation groups source and output carton/LOT quantities. */
    CREATE TABLE MES.FVN_HandlingUnitOperation
    (
        OperationId bigint IDENTITY(1,1) NOT NULL,
        OperationUid uniqueidentifier NOT NULL
            CONSTRAINT DF_FVN_HUOperation_Uid DEFAULT NEWSEQUENTIALID(),
        SiteCode nvarchar(30) NOT NULL,
        OperationType varchar(12) NOT NULL,
        OperationStatus varchar(12) NOT NULL
            CONSTRAINT DF_FVN_HUOperation_Status DEFAULT('DRAFT'),
        Reason nvarchar(400) NULL,
        SourceDocumentType nvarchar(60) NULL,
        SourceDocumentId bigint NULL,
        SourceDocumentLineId bigint NULL,
        IdempotencyKey nvarchar(180) NOT NULL,
        CreatedBy nvarchar(128) NOT NULL,
        CreatedAtUtc datetime2(3) NOT NULL
            CONSTRAINT DF_FVN_HUOperation_CreatedAt DEFAULT SYSUTCDATETIME(),
        PostedBy nvarchar(128) NULL,
        PostedAtUtc datetime2(3) NULL,
        RowVersion rowversion NOT NULL,
        CONSTRAINT PK_FVN_HandlingUnitOperation PRIMARY KEY(OperationId),
        CONSTRAINT UQ_FVN_HUOperation_Uid UNIQUE(OperationUid),
        CONSTRAINT UQ_FVN_HUOperation_Idempotency UNIQUE(IdempotencyKey),
        CONSTRAINT FK_FVN_HUOperation_Site FOREIGN KEY(SiteCode)
            REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT CK_FVN_HUOperation_Type CHECK(OperationType IN
            ('CREATE','RECEIVE','SPLIT','MERGE','ISSUE','SHIP','VOID','RECONCILE')),
        CONSTRAINT CK_FVN_HUOperation_Status CHECK(OperationStatus IN
            ('DRAFT','POSTED','CANCELLED')),
        CONSTRAINT CK_FVN_HUOperation_Posted CHECK
            ((OperationStatus='POSTED' AND PostedBy IS NOT NULL AND PostedAtUtc IS NOT NULL)
             OR OperationStatus<>'POSTED')
    );

    /* One row per HU + MaterialLot in each operation role. A resulting HU may have many LOT rows. */
    CREATE TABLE MES.FVN_HandlingUnitOperationLine
    (
        OperationLineId bigint IDENTITY(1,1) NOT NULL,
        OperationId bigint NOT NULL,
        LineNo int NOT NULL,
        LineRole varchar(8) NOT NULL,
        HandlingUnitId bigint NOT NULL,
        MaterialLotId bigint NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        Quantity decimal(19,6) NOT NULL,
        CreatedAtUtc datetime2(3) NOT NULL
            CONSTRAINT DF_FVN_HUOperationLine_CreatedAt DEFAULT SYSUTCDATETIME(),
        CONSTRAINT PK_FVN_HandlingUnitOperationLine PRIMARY KEY(OperationLineId),
        CONSTRAINT UQ_FVN_HUOperationLine_No UNIQUE(OperationId,LineNo),
        CONSTRAINT UQ_FVN_HUOperationLine_HuLot UNIQUE
            (OperationId,LineRole,HandlingUnitId,MaterialLotId),
        CONSTRAINT FK_FVN_HUOperationLine_Operation FOREIGN KEY(OperationId)
            REFERENCES MES.FVN_HandlingUnitOperation(OperationId),
        CONSTRAINT FK_FVN_HUOperationLine_HU FOREIGN KEY(HandlingUnitId)
            REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
        CONSTRAINT FK_FVN_HUOperationLine_Lot FOREIGN KEY(MaterialLotId)
            REFERENCES MES.FVN_MaterialLot(MaterialLotId),
        CONSTRAINT CK_FVN_HUOperationLine_Role CHECK(LineRole IN('SOURCE','OUTPUT')),
        CONSTRAINT CK_FVN_HUOperationLine_Qty CHECK(Quantity>0),
        CONSTRAINT CK_FVN_HUOperationLine_No CHECK(LineNo>0)
    );
    CREATE INDEX IX_FVN_HUOperationLine_HU
        ON MES.FVN_HandlingUnitOperationLine(HandlingUnitId,OperationId)
        INCLUDE(LineRole,MaterialLotId,PartNo,Quantity);

    /* Current business state is deliberately separate from OPEN/SEALED/SHIPPED/VOID physical state. */
    CREATE TABLE MES.FVN_HandlingUnitLifecycle
    (
        HandlingUnitId bigint NOT NULL,
        LifecycleState varchar(24) NOT NULL,
        StateChangedAtUtc datetime2(3) NOT NULL,
        StateChangedBy nvarchar(128) NOT NULL,
        RowVersion rowversion NOT NULL,
        CONSTRAINT PK_FVN_HandlingUnitLifecycle PRIMARY KEY(HandlingUnitId),
        CONSTRAINT FK_FVN_HULifecycle_HU FOREIGN KEY(HandlingUnitId)
            REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
        CONSTRAINT CK_FVN_HULifecycle_State CHECK(LifecycleState IN
            ('LEGACY_UNCLASSIFIED','CREATED','AWAITING_RECEIPT','IN_STOCK','RESERVED',
             'CONSUMED','SHIPPED','HOLD','VOID'))
    );

    /* Append-only state-transition evidence. Quantity snapshots are informational and never replace inventory ledger. */
    CREATE TABLE MES.FVN_HandlingUnitLifecycleEvent
    (
        LifecycleEventId bigint IDENTITY(1,1) NOT NULL,
        HandlingUnitId bigint NOT NULL,
        EventType varchar(32) NOT NULL,
        FromState varchar(24) NULL,
        ToState varchar(24) NOT NULL,
        QuantityBefore decimal(19,6) NULL,
        QuantityAfter decimal(19,6) NULL,
        OperationId bigint NULL,
        OperationLineId bigint NULL,
        SourceDocumentType nvarchar(60) NULL,
        SourceDocumentId bigint NULL,
        IdempotencyKey nvarchar(180) NOT NULL,
        ActorCode nvarchar(128) NOT NULL,
        OccurredAtUtc datetime2(3) NOT NULL
            CONSTRAINT DF_FVN_HULifecycleEvent_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT PK_FVN_HandlingUnitLifecycleEvent PRIMARY KEY(LifecycleEventId),
        CONSTRAINT UQ_FVN_HULifecycleEvent_Idempotency UNIQUE(IdempotencyKey),
        CONSTRAINT FK_FVN_HULifecycleEvent_HU FOREIGN KEY(HandlingUnitId)
            REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
        CONSTRAINT FK_FVN_HULifecycleEvent_Operation FOREIGN KEY(OperationId)
            REFERENCES MES.FVN_HandlingUnitOperation(OperationId),
        CONSTRAINT FK_FVN_HULifecycleEvent_OperationLine FOREIGN KEY(OperationLineId)
            REFERENCES MES.FVN_HandlingUnitOperationLine(OperationLineId),
        CONSTRAINT CK_FVN_HULifecycleEvent_Type CHECK(EventType IN
            ('BASELINE_IMPORTED','HU_CREATED','PRODUCTION_RELEASED','RECEIVED_INTO_STOCK',
             'RESERVED','RESERVATION_RELEASED','SPLIT_SOURCE_RETIRED','MERGE_SOURCE_RETIRED',
             'SPLIT_OUTPUT_CREATED','MERGE_OUTPUT_CREATED','ISSUED_TO_PRODUCTION',
             'SHIPPED','VOIDED','HOLD','RELEASED_FROM_HOLD','STATUS_CORRECTED')),
        CONSTRAINT CK_FVN_HULifecycleEvent_FromState CHECK(FromState IS NULL OR FromState IN
            ('LEGACY_UNCLASSIFIED','CREATED','AWAITING_RECEIPT','IN_STOCK','RESERVED',
             'CONSUMED','SHIPPED','HOLD','VOID')),
        CONSTRAINT CK_FVN_HULifecycleEvent_ToState CHECK(ToState IN
            ('LEGACY_UNCLASSIFIED','CREATED','AWAITING_RECEIPT','IN_STOCK','RESERVED',
             'CONSUMED','SHIPPED','HOLD','VOID')),
        CONSTRAINT CK_FVN_HULifecycleEvent_Qty CHECK
            ((QuantityBefore IS NULL OR QuantityBefore>=0)
             AND (QuantityAfter IS NULL OR QuantityAfter>=0))
    );
    CREATE INDEX IX_FVN_HULifecycleEvent_HU_Time
        ON MES.FVN_HandlingUnitLifecycleEvent(HandlingUnitId,OccurredAtUtc DESC,LifecycleEventId DESC)
        INCLUDE(EventType,FromState,ToState,OperationId,SourceDocumentType,SourceDocumentId);

    /* Lifecycle events are immutable evidence; corrections are new events. */
    EXEC(N'CREATE TRIGGER MES.tr_FVN_HULifecycleEvent_Immutable
        ON MES.FVN_HandlingUnitLifecycleEvent
        AFTER UPDATE, DELETE
        AS
        BEGIN
            SET NOCOUNT ON;
            IF EXISTS(SELECT 1 FROM inserted) OR EXISTS(SELECT 1 FROM deleted)
                THROW 59306, N''Handling Unit lifecycle events are append-only. Record a correction as a new event.'', 1;
        END;');

    /* Every original print and reprint is an auditable request; reprint retains the exact HU QR. */
    CREATE TABLE MES.FVN_HandlingUnitLabelPrint
    (
        LabelPrintId bigint IDENTITY(1,1) NOT NULL,
        PrintBatchUid uniqueidentifier NOT NULL
            CONSTRAINT DF_FVN_HULabelPrint_Batch DEFAULT NEWSEQUENTIALID(),
        HandlingUnitId bigint NOT NULL,
        PrintPurpose varchar(8) NOT NULL,
        ReprintReason varchar(20) NULL,
        PreviousLabelDisposition varchar(16) NULL,
        ReplacesLabelPrintId bigint NULL,
        QrPayloadSnapshot nvarchar(120) NOT NULL,
        LabelTemplateCode nvarchar(80) NOT NULL,
        LabelTemplateVersion nvarchar(40) NOT NULL,
        CopyCount int NOT NULL
            CONSTRAINT DF_FVN_HULabelPrint_CopyCount DEFAULT(1),
        PrintStatus varchar(12) NOT NULL
            CONSTRAINT DF_FVN_HULabelPrint_Status DEFAULT('REQUESTED'),
        RequestedBy nvarchar(128) NOT NULL,
        RequestedAtUtc datetime2(3) NOT NULL
            CONSTRAINT DF_FVN_HULabelPrint_RequestedAt DEFAULT SYSUTCDATETIME(),
        PrintedAtUtc datetime2(3) NULL,
        PrinterName nvarchar(128) NULL,
        WorkstationName nvarchar(128) NULL,
        FailureReason nvarchar(400) NULL,
        IdempotencyKey nvarchar(180) NOT NULL,
        CONSTRAINT PK_FVN_HandlingUnitLabelPrint PRIMARY KEY(LabelPrintId),
        CONSTRAINT UQ_FVN_HULabelPrint_Batch UNIQUE(PrintBatchUid),
        CONSTRAINT UQ_FVN_HULabelPrint_Idempotency UNIQUE(IdempotencyKey),
        CONSTRAINT FK_FVN_HULabelPrint_HU FOREIGN KEY(HandlingUnitId)
            REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
        CONSTRAINT FK_FVN_HULabelPrint_Replaces FOREIGN KEY(ReplacesLabelPrintId)
            REFERENCES MES.FVN_HandlingUnitLabelPrint(LabelPrintId),
        CONSTRAINT CK_FVN_HULabelPrint_Purpose CHECK(PrintPurpose IN('ORIGINAL','REPRINT')),
        CONSTRAINT CK_FVN_HULabelPrint_Reason CHECK
            ((PrintPurpose='ORIGINAL' AND ReprintReason IS NULL AND PreviousLabelDisposition IS NULL)
             OR (PrintPurpose='REPRINT' AND ReprintReason IN
                 ('DAMAGED','FADED','UNREADABLE','LOST','PRINT_ERROR','OTHER')
              AND PreviousLabelDisposition IN('REMOVED','DESTROYED','LOST','NOT_PRESENT'))),
        CONSTRAINT CK_FVN_HULabelPrint_Status CHECK(PrintStatus IN
            ('REQUESTED','PRINTED','FAILED','CANCELLED')),
        CONSTRAINT CK_FVN_HULabelPrint_Copies CHECK(CopyCount>0),
        CONSTRAINT CK_FVN_HULabelPrint_PrintedAt CHECK
            (PrintStatus<>'PRINTED' OR PrintedAtUtc IS NOT NULL)
    );
    CREATE INDEX IX_FVN_HULabelPrint_HU_Time
        ON MES.FVN_HandlingUnitLabelPrint(HandlingUnitId,RequestedAtUtc DESC,LabelPrintId DESC)
        INCLUDE(PrintPurpose,ReprintReason,PrintStatus,CopyCount,LabelTemplateCode,LabelTemplateVersion);

    /* A reprint must carry the same immutable QR identity as the HU it represents. */
    EXEC(N'CREATE TRIGGER MES.tr_FVN_HULabelPrint_QrSnapshot
        ON MES.FVN_HandlingUnitLabelPrint
        AFTER INSERT, UPDATE
        AS
        BEGIN
            SET NOCOUNT ON;
            IF EXISTS
            (
                SELECT 1
                FROM inserted i
                JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=i.HandlingUnitId
                WHERE i.QrPayloadSnapshot<>h.QrPayload
            )
                THROW 59307, N''Label QR snapshot must equal the existing Handling Unit QR. Reprint cannot create or replace HU identity.'', 1;
            IF EXISTS
            (
                SELECT 1
                FROM inserted i
                JOIN MES.FVN_HandlingUnitLabelPrint p ON p.LabelPrintId=i.ReplacesLabelPrintId
                WHERE p.HandlingUnitId<>i.HandlingUnitId
                   OR p.QrPayloadSnapshot<>i.QrPayloadSnapshot
            )
                THROW 59308, N''A replacement print must reference a prior label print for the same Handling Unit and QR.'', 1;
        END;');

    /* Do not guess the operational state of pre-existing cartons. Baseline them as explicitly unclassified. */
    INSERT MES.FVN_HandlingUnitLifecycle
        (HandlingUnitId,LifecycleState,StateChangedAtUtc,StateChangedBy)
    SELECT h.HandlingUnitId,'LEGACY_UNCLASSIFIED',h.CreatedAtUtc,
           COALESCE(NULLIF(LTRIM(RTRIM(h.CreatedBy)),N''),N'MIGRATION-293')
    FROM MES.FVN_HandlingUnit h
    WHERE NOT EXISTS
        (SELECT 1 FROM MES.FVN_HandlingUnitLifecycle s
         WHERE s.HandlingUnitId=h.HandlingUnitId);

    INSERT MES.FVN_HandlingUnitLifecycleEvent
        (HandlingUnitId,EventType,FromState,ToState,SourceDocumentType,SourceDocumentId,
         IdempotencyKey,ActorCode,OccurredAtUtc)
    SELECT h.HandlingUnitId,'BASELINE_IMPORTED',NULL,'LEGACY_UNCLASSIFIED',
           N'MIGRATION_293_BASELINE',h.HandlingUnitId,
           N'M293-BASELINE-'+CONVERT(nvarchar(30),h.HandlingUnitId),
           COALESCE(NULLIF(LTRIM(RTRIM(h.CreatedBy)),N''),N'MIGRATION-293'),
           h.CreatedAtUtc
    FROM MES.FVN_HandlingUnit h
    WHERE NOT EXISTS
        (SELECT 1 FROM MES.FVN_HandlingUnitLifecycleEvent e
         WHERE e.IdempotencyKey=N'M293-BASELINE-'+CONVERT(nvarchar(30),h.HandlingUnitId));

    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('293',N'Unified Handling Unit lifecycle, operation lineage and label reprint audit');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='293';
SELECT COUNT_BIG(*) AS HandlingUnitCount FROM MES.FVN_HandlingUnit;
SELECT COUNT_BIG(*) AS LifecycleRows FROM MES.FVN_HandlingUnitLifecycle;
SELECT COUNT_BIG(*) AS BaselineEvents
FROM MES.FVN_HandlingUnitLifecycleEvent
WHERE EventType='BASELINE_IMPORTED';
