/*
    HISTORICAL LEGACY CANDIDATE — DO NOT DEPLOY to FVN_PCTP.
    Superseded by ordered migration 110_MES_DeliveryCommandLedgerProcedures.sql,
    which adds SiteCode to the ledger keys and creates the required FVN stored procedures.
    This old candidate has globally unique BusinessKey/QrKey and no SiteCode.

    - FVN_DeliveryCommandLedger : one row per committed BusinessKey (P7 replay returns prior outcome).
    - FVN_DeliveryCommandQr     : one row per delivered QR; UNIQUE QR rejects replay under another key (P8).
    Both tables are written in the same transaction as STOCKTP/SlotLot (single UoW).
*/
SET XACT_ABORT ON;
BEGIN TRANSACTION;

IF OBJECT_ID(N'dbo.FVN_DeliveryCommandLedger', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_DeliveryCommandLedger
    (
        Id                INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DeliveryCommandLedger PRIMARY KEY,
        BusinessKey       NVARCHAR(200) NOT NULL,
        CustomerCode      NVARCHAR(50)  NOT NULL,
        DeliveryReference NVARCHAR(100) NOT NULL,
        PerformedBy       NVARCHAR(100) NOT NULL,
        OccurredAt        DATETIME2(0)  NOT NULL,
        TotalQuantity     INT           NOT NULL,
        PendingSttCsv     NVARCHAR(1000) NOT NULL,
        CreatedAt         DATETIME2(0)  NOT NULL CONSTRAINT DF_FVN_DeliveryCommandLedger_CreatedAt DEFAULT (SYSDATETIME()),
        CONSTRAINT CK_FVN_DeliveryCommandLedger_Qty CHECK (TotalQuantity > 0)
    );
END;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'dbo.FVN_DeliveryCommandLedger') AND name = N'UX_FVN_DeliveryCommandLedger_BusinessKey')
    CREATE UNIQUE INDEX UX_FVN_DeliveryCommandLedger_BusinessKey ON dbo.FVN_DeliveryCommandLedger(BusinessKey);

IF OBJECT_ID(N'dbo.FVN_DeliveryCommandQr', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_DeliveryCommandQr
    (
        Id          INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DeliveryCommandQr PRIMARY KEY,
        LedgerId    INT           NOT NULL CONSTRAINT FK_FVN_DeliveryCommandQr_Ledger REFERENCES dbo.FVN_DeliveryCommandLedger(Id),
        PartCode    NVARCHAR(100) NOT NULL,
        QrKey       NVARCHAR(450) NOT NULL,
        CreatedAt   DATETIME2(0)  NOT NULL CONSTRAINT DF_FVN_DeliveryCommandQr_CreatedAt DEFAULT (SYSDATETIME())
    );
END;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'dbo.FVN_DeliveryCommandQr') AND name = N'UX_FVN_DeliveryCommandQr_QrKey')
    CREATE UNIQUE INDEX UX_FVN_DeliveryCommandQr_QrKey ON dbo.FVN_DeliveryCommandQr(QrKey);

COMMIT TRANSACTION;
