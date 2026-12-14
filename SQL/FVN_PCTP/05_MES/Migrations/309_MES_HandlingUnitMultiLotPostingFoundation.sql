/*
 Migration 309 - WP2b foundation for atomic per-LOT posting.
 SQL Server 2016 compatible. No CREATE OR ALTER.

 Scope:
   1) Repair vw_FVN_HandlingUnitWipBalance so event quantities are attributed to
      (HandlingUnitId, MaterialLotId), not only HandlingUnitId. Migration 196's
      HU-only aggregate duplicates the whole HU event balance onto every LOT row.
   2) Add an idempotency parent/line ledger. A public request has one base key;
      each LOT child gets a deterministic child key. This is required because
      FVN_HandlingUnitMaterialEvent.IdempotencyKey and
      FVN_WhComponentVoucherPosting.IdempotencyKey are UNIQUE.
   3) Do NOT remove 60710 guards and do NOT change MULTILOT_HU_MODE.
      The six posting procedures remain GUARDED until WP2b procedure migration
      and caller/test updates are completed.

 This migration is foundation only. It does not post inventory or enable multi-LOT HU.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF DB_NAME()<>N'FVN_PCTP'
    THROW 60900,N'Migration 309 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='308')
    THROW 60901,N'Cần migration 308 trước migration 309.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='309')
    THROW 60902,N'Migration 309 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent',N'U') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V') IS NULL
   OR OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NULL
    THROW 60903,N'Thiếu đối tượng HU/LOT cần thiết cho migration 309.',1;
GO

BEGIN TRY
    BEGIN TRANSACTION;

    /* One parent per logical request; line rows persist the exact LOT allocation
       so retries never recalculate against already-posted inventory. */
    IF OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPosting',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_HandlingUnitMultiLotPosting
        (
            MultiLotPostId       bigint IDENTITY(1,1) NOT NULL
                CONSTRAINT PK_FVN_HUMultiLotPosting PRIMARY KEY,
            OperationCode        varchar(32) NOT NULL,
            IdempotencyKey       nvarchar(180) NOT NULL,
            RequestFingerprint   varbinary(32) NOT NULL,
            HandlingUnitId       bigint NOT NULL,
            SiteCode             nvarchar(30) NOT NULL,
            RequestedQty         decimal(19,6) NOT NULL,
            CreatedBy            nvarchar(128) NOT NULL,
            CreatedAtUtc         datetime2(3) NOT NULL
                CONSTRAINT DF_FVN_HUMultiLotPosting_At DEFAULT(SYSUTCDATETIME()),
            CONSTRAINT UQ_FVN_HUMultiLotPosting_Key UNIQUE(OperationCode,IdempotencyKey),
            CONSTRAINT CK_FVN_HUMultiLotPosting_Operation CHECK
                (OperationCode IN('COMPONENT_ISSUE','WIP_CONSUME','WIP_OPENING',
                                  'NG_RETURN','REPLACEMENT_ISSUE','WH_VOUCHER')),
            CONSTRAINT CK_FVN_HUMultiLotPosting_Fingerprint CHECK(DATALENGTH(RequestFingerprint)=32),
            CONSTRAINT CK_FVN_HUMultiLotPosting_Qty CHECK(RequestedQty>0),
            CONSTRAINT FK_FVN_HUMultiLotPosting_HU FOREIGN KEY(HandlingUnitId)
                REFERENCES MES.FVN_HandlingUnit(HandlingUnitId)
        );
    END;

    IF OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_HandlingUnitMultiLotPostingLine
        (
            MultiLotPostLineId    bigint IDENTITY(1,1) NOT NULL
                CONSTRAINT PK_FVN_HUMultiLotPostingLine PRIMARY KEY,
            MultiLotPostId        bigint NOT NULL,
            [LineNo]                int NOT NULL,
            MaterialLotId         bigint NOT NULL,
            AllocatedQty          decimal(19,6) NOT NULL,
            ChildIdempotencyKey   nvarchar(180) NOT NULL,
            CreatedAtUtc          datetime2(3) NOT NULL
                CONSTRAINT DF_FVN_HUMultiLotPostingLine_At DEFAULT(SYSUTCDATETIME()),
            CONSTRAINT UQ_FVN_HUMultiLotPostingLine_Lot UNIQUE(MultiLotPostId,MaterialLotId),
            CONSTRAINT UQ_FVN_HUMultiLotPostingLine_ChildKey UNIQUE(ChildIdempotencyKey),
            CONSTRAINT CK_FVN_HUMultiLotPostingLine_No CHECK([LineNo]>0),
            CONSTRAINT CK_FVN_HUMultiLotPostingLine_Qty CHECK(AllocatedQty>0),
            CONSTRAINT FK_FVN_HUMultiLotPostingLine_Parent FOREIGN KEY(MultiLotPostId)
                REFERENCES MES.FVN_HandlingUnitMultiLotPosting(MultiLotPostId),
            CONSTRAINT FK_FVN_HUMultiLotPostingLine_Lot FOREIGN KEY(MaterialLotId)
                REFERENCES MES.FVN_MaterialLot(MaterialLotId)
        );
    END;

    IF NOT EXISTS(SELECT 1 FROM sys.indexes
                  WHERE object_id=OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPostingLine')
                    AND name=N'IX_FVN_HUMultiLotPostingLine_Parent')
        CREATE NONCLUSTERED INDEX IX_FVN_HUMultiLotPostingLine_Parent
            ON MES.FVN_HandlingUnitMultiLotPostingLine(MultiLotPostId,[LineNo])
            INCLUDE(MaterialLotId,AllocatedQty,ChildIdempotencyKey);

    /* The balance view must be per HU + LOT. Keep the public column contract/order. */
    EXEC sys.sp_executesql N'
ALTER VIEW MES.vw_FVN_HandlingUnitWipBalance
AS
SELECT h.HandlingUnitId, h.SiteCode, h.ContainerCode, h.QrPayload,
       c.PartNo, c.MaterialLotId, ml.LotNo AS LotNo, c.PackedQty,
       ISNULL(x.OpeningWipQty,0) AS OpeningWipQty,
       ISNULL(x.IssuedToWipQty,0) AS IssuedToWipQty,
       ISNULL(x.ConsumedQty,0) AS ConsumedQty,
       CASE WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)
                       -ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)>0
            THEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)
                       -ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)
            ELSE 0 END AS WipRemainingQty,
       CASE WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)
                       +ISNULL(x.DirectReturnedQty,0)>0
            THEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)
                       +ISNULL(x.DirectReturnedQty,0)
            ELSE 0 END AS PartNotIssuedQty,
       CASE
         WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0)>0
          AND ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)
                       -ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)>0
          THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN ''SPLIT_IN_USE'' ELSE ''SPLIT_PART_WIP'' END
         WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0)>0
          THEN ''PART_AVAILABLE''
         WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)
                       -ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)>0
          THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN ''WIP_IN_USE'' ELSE ''WIP_AVAILABLE'' END
         WHEN ISNULL(x.NgReturnedQty,0)>0 THEN ''NG_RETURNED''
         WHEN ISNULL(x.ConsumedQty,0)>0 THEN ''CONSUMED''
         ELSE ''NOT_ISSUED'' END AS CartonMaterialState,
       h.HandlingUnitStatus,
       ISNULL(x.NgReturnedQty,0) AS NgReturnedQty,
       ISNULL(x.DirectReturnedQty,0) AS DirectReturnedQty
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
OUTER APPLY
(
 SELECT SUM(CASE WHEN e.EventType=''OPENING_WIP'' THEN e.Quantity ELSE 0 END) AS OpeningWipQty,
        SUM(CASE WHEN e.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''DIRECT_ISSUE'') THEN e.Quantity ELSE 0 END) AS IssuedToWipQty,
        SUM(CASE WHEN e.EventType=''CONSUME_FROM_WIP'' THEN e.Quantity ELSE 0 END) AS ConsumedQty,
        SUM(CASE WHEN e.EventType=''NG_RETURN'' THEN e.Quantity ELSE 0 END) AS NgReturnedQty,
        SUM(CASE WHEN e.EventType=''DIRECT_RETURN'' THEN e.Quantity ELSE 0 END) AS DirectReturnedQty
 FROM MES.FVN_HandlingUnitMaterialEvent e
 WHERE e.HandlingUnitId=h.HandlingUnitId
   AND e.MaterialLotId=c.MaterialLotId
) x;';

    IF OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V')) NOT LIKE N'%e.MaterialLotId=c.MaterialLotId%'
        THROW 60904,N'View WIP balance chưa được sửa theo (HU,LOT).',1;

    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('309',N'WP2b foundation: per-LOT HU WIP balance view and atomic multi-LOT idempotency ledger');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* Read-only postcheck */
SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration WHERE MigrationVersion='309';

SELECT
    OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPosting',N'U') AS ParentLedgerObjectId,
    OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'U') AS ChildLedgerObjectId,
    CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V'))
                   LIKE N'%e.MaterialLotId=c.MaterialLotId%' THEN 1 ELSE 0 END AS WipBalanceIsPerLot,
    (SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE') AS MultiLotMode;
GO
