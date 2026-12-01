/*
 Migration 138: persisted delivery scans and canonical LOT/location allocations.
 Prerequisites: 136 (canonical FIFO allocation preview), 137 (delivery session read model),
                129 (MaterialLotId standard), 025 (canonical inventory posting adapter).
 This migration adds persistence only. Scan/FIFO/Preflight/Confirm procedures are separate
 reviewed steps; no legacy TMP/DOCQR rows are copied and no stock is changed.
 SQL Server 2016.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58300,N'Migration 138 may run only in FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58301,N'MES.FVN_SchemaMigration is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='129')
    THROW 58302,N'Migration 129 (MaterialLotId standard) is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='025')
    THROW 58303,N'Migration 025 (canonical inventory posting adapter) is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='136')
    THROW 58304,N'Migration 136 (canonical FIFO allocation preview) is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='137')
    THROW 58305,N'Migration 137 (delivery session read model) is required.',1;
IF OBJECT_ID(N'MES.FVN_DeliverySession',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_DeliverySessionLine',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_InventoryTransaction',N'U') IS NULL
    THROW 58306,N'Required canonical session/LOT/transaction tables are missing.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='138')
    RETURN;
GO

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.FVN_DeliveryScan',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_DeliveryScan
        (
            DeliveryScanId bigint IDENTITY(1,1) NOT NULL,
            DeliverySessionId uniqueidentifier NOT NULL,
            DeliverySessionLineId bigint NULL,
            QrHash binary(32) NOT NULL,
            QrPayload nvarchar(1000) NULL,
            FactoryPartNo nvarchar(100) NULL,
            LotNo nvarchar(120) NULL,
            MaterialLotId bigint NULL,
            ScanQty decimal(19,6) NOT NULL
                CONSTRAINT DF_FVN_DeliveryScan_Qty DEFAULT(0),
            ScanStatus varchar(20) NOT NULL
                CONSTRAINT DF_FVN_DeliveryScan_Status DEFAULT('RECEIVED'),
            ValidationCode varchar(50) NULL,
            ValidationMessage nvarchar(500) NULL,
            ScannerStationCode nvarchar(100) NULL,
            ScannedBy nvarchar(128) NOT NULL,
            ScannedAtUtc datetime2(3) NOT NULL
                CONSTRAINT DF_FVN_DeliveryScan_ScannedAt DEFAULT SYSUTCDATETIME(),
            RowVersion rowversion NOT NULL,
            CONSTRAINT PK_FVN_DeliveryScan PRIMARY KEY(DeliveryScanId),
            CONSTRAINT FK_FVN_DeliveryScan_Session FOREIGN KEY(DeliverySessionId)
                REFERENCES MES.FVN_DeliverySession(DeliverySessionId),
            CONSTRAINT FK_FVN_DeliveryScan_MaterialLot FOREIGN KEY(MaterialLotId)
                REFERENCES MES.FVN_MaterialLot(MaterialLotId),
            CONSTRAINT UQ_FVN_DeliveryScan_SessionQrHash UNIQUE(DeliverySessionId,QrHash),
            CONSTRAINT UQ_FVN_DeliveryScan_SessionScan UNIQUE(DeliverySessionId,DeliveryScanId),
            CONSTRAINT CK_FVN_DeliveryScan_Qty CHECK(ScanQty>=0),
            CONSTRAINT CK_FVN_DeliveryScan_Status CHECK
                (ScanStatus IN('RECEIVED','ACCEPTED','REJECTED','ALLOCATED','POSTED'))
        );
        CREATE INDEX IX_FVN_DeliveryScan_SessionStatus
            ON MES.FVN_DeliveryScan(DeliverySessionId,ScanStatus,DeliveryScanId)
            INCLUDE(FactoryPartNo,LotNo,MaterialLotId,ScanQty,ScannedAtUtc);
    END;

    IF NOT EXISTS
    (
        SELECT 1 FROM sys.indexes
        WHERE object_id=OBJECT_ID(N'MES.FVN_DeliverySessionLine')
          AND name=N'UX_FVN_DeliverySessionLine_SessionLine'
    )
        CREATE UNIQUE INDEX UX_FVN_DeliverySessionLine_SessionLine
            ON MES.FVN_DeliverySessionLine(DeliverySessionId,DeliverySessionLineId);

    IF NOT EXISTS
    (
        SELECT 1 FROM sys.indexes
        WHERE object_id=OBJECT_ID(N'MES.FVN_DeliverySession')
          AND name=N'UX_FVN_DeliverySession_SessionSite'
    )
        CREATE UNIQUE INDEX UX_FVN_DeliverySession_SessionSite
            ON MES.FVN_DeliverySession(DeliverySessionId,SiteCode);

    IF OBJECT_ID(N'MES.FVN_DeliveryAllocation',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_DeliveryAllocation
        (
            DeliveryAllocationId bigint IDENTITY(1,1) NOT NULL,
            DeliverySessionId uniqueidentifier NOT NULL,
            DeliverySessionLineId bigint NOT NULL,
            DeliveryScanId bigint NULL,
            SiteCode nvarchar(30) NOT NULL,
            PartNo nvarchar(100) NOT NULL,
            MaterialLotId bigint NOT NULL,
            LocationNo nvarchar(100) NOT NULL,
            StockState varchar(16) NOT NULL,
            AllocatedQty decimal(19,6) NOT NULL,
            AllocationStatus varchar(20) NOT NULL
                CONSTRAINT DF_FVN_DeliveryAllocation_Status DEFAULT('ALLOCATED'),
            InventoryTransactionId bigint NULL,
            CreatedBy nvarchar(128) NOT NULL,
            CreatedAtUtc datetime2(3) NOT NULL
                CONSTRAINT DF_FVN_DeliveryAllocation_CreatedAt DEFAULT SYSUTCDATETIME(),
            PostedAtUtc datetime2(3) NULL,
            RowVersion rowversion NOT NULL,
            CONSTRAINT PK_FVN_DeliveryAllocation PRIMARY KEY(DeliveryAllocationId),
            CONSTRAINT FK_FVN_DeliveryAllocation_SessionSite FOREIGN KEY(DeliverySessionId,SiteCode)
                REFERENCES MES.FVN_DeliverySession(DeliverySessionId,SiteCode),
            CONSTRAINT FK_FVN_DeliveryAllocation_Line FOREIGN KEY(DeliverySessionId,DeliverySessionLineId)
                REFERENCES MES.FVN_DeliverySessionLine(DeliverySessionId,DeliverySessionLineId),
            CONSTRAINT FK_FVN_DeliveryAllocation_Scan FOREIGN KEY(DeliverySessionId,DeliveryScanId)
                REFERENCES MES.FVN_DeliveryScan(DeliverySessionId,DeliveryScanId),
            CONSTRAINT FK_FVN_DeliveryAllocation_MaterialLot FOREIGN KEY(MaterialLotId)
                REFERENCES MES.FVN_MaterialLot(MaterialLotId),
            CONSTRAINT FK_FVN_DeliveryAllocation_InventoryTxn FOREIGN KEY(InventoryTransactionId)
                REFERENCES MES.FVN_InventoryTransaction(InventoryTransactionId),
            CONSTRAINT CK_FVN_DeliveryAllocation_Qty CHECK(AllocatedQty>0),
            CONSTRAINT CK_FVN_DeliveryAllocation_StockState CHECK(StockState IN('AVAILABLE','FG')),
            CONSTRAINT CK_FVN_DeliveryAllocation_Status CHECK
                (AllocationStatus IN('ALLOCATED','POSTED','CANCELLED'))
        );
        CREATE INDEX IX_FVN_DeliveryAllocation_Session
            ON MES.FVN_DeliveryAllocation(DeliverySessionId,AllocationStatus,DeliveryAllocationId)
            INCLUDE(DeliverySessionLineId,DeliveryScanId,SiteCode,PartNo,MaterialLotId,LocationNo,StockState,AllocatedQty);
        CREATE UNIQUE INDEX UX_FVN_DeliveryAllocation_InventoryTxn
            ON MES.FVN_DeliveryAllocation(InventoryTransactionId)
            WHERE InventoryTransactionId IS NOT NULL;
        CREATE INDEX IX_FVN_DeliveryAllocation_LotLocation
            ON MES.FVN_DeliveryAllocation(SiteCode,PartNo,MaterialLotId,LocationNo,StockState,AllocationStatus)
            INCLUDE(AllocatedQty,DeliverySessionId,DeliverySessionLineId);
    END;

    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('138',N'Persist delivery QR scans and canonical LOT/location allocations');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='138';
GO
