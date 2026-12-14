/*
 Migration 306: "which tem replaced this one?" lookup for retired Handling Units (additive, read-only objects).
   - MES.vw_FVN_HandlingUnitReplacementLink : source HU -> output HU of every POSTED SPLIT / MERGE operation (migration 293/299/300).
   - MES.usp_FVN_HandlingUnit_ReplacementLookup @QrPayload, @SiteCode : follows the links (max 10 hops) from a scanned QR to the HU(s)
     that are CURRENT (lifecycle not RETIRED / VOID) so the scanner can say "tem này đã thay bằng <QR mới>" instead of a bare rejection.
 Nothing is written except the migration ledger row. Stock, lifecycle, receipt, issue and delivery data are untouched.
 Only operations in MES.FVN_HandlingUnitOperation are followed; legacy FG split / combine documents (226, 233, 290, 304, 305) keep the
 original QR and therefore have no replacement to report.
 SQL Server 2016, no CREATE OR ALTER. Not executed on SQL Server by the author.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60600,N'Migration 306 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300') THROW 60601,N'Cần migration 300.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='306') THROW 60602,N'Migration 306 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitOperation',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_HandlingUnitOperationLine',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL OR OBJECT_ID(N'MES.vw_FVN_HandlingUnitCurrent',N'V') IS NULL
    THROW 60603,N'Thiếu đối tượng nền của 293/297.',1;
GO
IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitReplacementLink',N'V') IS NULL
    EXEC(N'CREATE VIEW MES.vw_FVN_HandlingUnitReplacementLink AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_HandlingUnitReplacementLink
AS
SELECT s.HandlingUnitId AS SourceHandlingUnitId,
       o.OperationId, o.OperationType, o.PostedAtUtc,
       t.HandlingUnitId AS ReplacementHandlingUnitId,
       CONVERT(decimal(19,6),SUM(t.Quantity)) AS ReplacementQty
FROM MES.FVN_HandlingUnitOperation o
JOIN MES.FVN_HandlingUnitOperationLine s ON s.OperationId=o.OperationId AND s.LineRole='SOURCE'
JOIN MES.FVN_HandlingUnitOperationLine t ON t.OperationId=o.OperationId AND t.LineRole='OUTPUT' AND t.HandlingUnitId<>s.HandlingUnitId
WHERE o.OperationStatus='POSTED' AND o.OperationType IN('SPLIT','MERGE')
GROUP BY s.HandlingUnitId,o.OperationId,o.OperationType,o.PostedAtUtc,t.HandlingUnitId;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_ReplacementLookup',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_ReplacementLookup AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_ReplacementLookup @QrPayload nvarchar(500),@SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    IF @QrPayload IS NULL THROW 60610,N'QR là bắt buộc.',1;
    DECLARE @hu bigint;
    SELECT @hu=h.HandlingUnitId FROM MES.FVN_HandlingUnit h
    WHERE h.QrPayload=@QrPayload AND (@SiteCode IS NULL OR h.SiteCode=@SiteCode);
    ;WITH chain AS
    (
        SELECT l.ReplacementHandlingUnitId AS CurrentId,l.OperationId,l.OperationType,l.PostedAtUtc,1 AS Depth
        FROM MES.vw_FVN_HandlingUnitReplacementLink l WHERE l.SourceHandlingUnitId=@hu
        UNION ALL
        SELECT l.ReplacementHandlingUnitId,l.OperationId,l.OperationType,l.PostedAtUtc,c.Depth+1
        FROM chain c JOIN MES.vw_FVN_HandlingUnitReplacementLink l ON l.SourceHandlingUnitId=c.CurrentId
        WHERE c.Depth<10
    )
    SELECT @QrPayload AS ScannedQr,
           src.LifecycleState AS ScannedState,
           v.HandlingUnitId AS ReplacementHandlingUnitId,
           v.QrPayload AS ReplacementQr,
           v.LifecycleState AS ReplacementState,
           v.PartNo AS ReplacementPartNo,
           v.EffectiveQty AS ReplacementQty,
           c.OperationType,c.OperationId,c.PostedAtUtc,c.Depth AS Hops
    FROM chain c
    JOIN MES.vw_FVN_HandlingUnitCurrent v ON v.HandlingUnitId=c.CurrentId
    LEFT JOIN MES.vw_FVN_HandlingUnitCurrent src ON src.HandlingUnitId=@hu
    WHERE v.LifecycleState NOT IN('RETIRED','VOID')
    ORDER BY c.Depth,v.HandlingUnitId;
END;
GO
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('306',N'HU replacement lookup: retired tem -> current replacement HU(s), read-only');
GO
