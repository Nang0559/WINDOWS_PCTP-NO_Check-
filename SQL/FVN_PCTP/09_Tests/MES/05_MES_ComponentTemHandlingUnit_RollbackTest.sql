/*
 Rollback-only test for migration 300 legacy component-tem backfill.
 Uses one objectively received legacy tem with no HU. All writes are rolled back.
 Run on a disposable database after migrations 297-300.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 59900,N'Run only in FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
    THROW 59901,N'Migration 300 is not applied.',1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit',N'P') IS NULL
    THROW 59902,N'Legacy backfill API is missing.',1;

DECLARE @ComponentLotId bigint,@Site nvarchar(30),@Qr nvarchar(500),@Part nvarchar(100),
        @MaterialLotId bigint,@Qty decimal(19,6),@HuId bigint;
SELECT TOP(1) @ComponentLotId=c.ComponentLotId,@Site=c.SiteCode,@Qr=c.QrPayload,
       @Part=c.PartNo,@MaterialLotId=c.MaterialLotId,@Qty=c.ReceivedQty
FROM MES.FVN_ComponentLot c
WHERE c.ReceivedQty>0 AND c.Status IN('RECEIVED','PARTIALLY_RECEIVED')
  AND c.MaterialLotId IS NOT NULL
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit h WHERE h.QrPayload=c.QrPayload)
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentIssueLine il WHERE il.MaterialLotId=c.MaterialLotId)
  AND ISNULL((SELECT SUM(b.OnHandQty) FROM MES.FVN_InventoryBalance b
              WHERE b.SiteCode=c.SiteCode AND b.PartNo=c.PartNo AND b.MaterialLotId=c.MaterialLotId),0)
      >= ISNULL((SELECT SUM(x.ReceivedQty) FROM MES.FVN_ComponentLot x
                 WHERE x.MaterialLotId=c.MaterialLotId AND x.Status<>'CANCELLED'),0)
ORDER BY c.ComponentLotId;
IF @ComponentLotId IS NULL
    THROW 59903,N'No unbackfilled received legacy tem is available; use a disposable fixture.',1;

BEGIN TRANSACTION;
BEGIN TRY
    EXEC MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit
        @ComponentLotId=@ComponentLotId,@Actor=N'TEST-M300-BACKFILL';

    SELECT @HuId=HandlingUnitId FROM MES.FVN_HandlingUnit WHERE SiteCode=@Site AND QrPayload=@Qr;
    IF @HuId IS NULL THROW 59904,N'Backfill did not create the legacy QR HU.',1;
    IF NOT EXISTS
    (
        SELECT 1 FROM MES.FVN_HandlingUnitContent
        WHERE HandlingUnitId=@HuId AND PartNo=@Part
          AND MaterialLotId=@MaterialLotId AND PackedQty=@Qty
    ) THROW 59905,N'Backfilled HU content does not match source tem.',1;
    IF NOT EXISTS
    (
        SELECT 1 FROM MES.FVN_HandlingUnitLifecycle
        WHERE HandlingUnitId=@HuId AND LifecycleState='IN_STOCK'
    ) THROW 59906,N'Backfilled HU lifecycle is not IN_STOCK.',1;

    /* Idempotent replay must preserve the same HU and QR. */
    EXEC MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit
        @ComponentLotId=@ComponentLotId,@Actor=N'TEST-M300-BACKFILL';
    IF (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnit WHERE QrPayload=@Qr)<>1
        THROW 59907,N'Backfill replay created a duplicate HU.',1;

    ROLLBACK TRANSACTION;
    DECLARE @GuardError int=NULL;
    BEGIN TRY
        EXEC MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit
            @ComponentLotId=@ComponentLotId,@Actor=N'TEST-M300-BACKFILL';
    END TRY
    BEGIN CATCH
        SET @GuardError=ERROR_NUMBER();
    END CATCH;
    IF ISNULL(@GuardError,0)<>60071
        THROW 59908,N'Backfill must reject calls outside a transaction with error 60071.',1;
    PRINT 'PASS: legacy tem backfill, lifecycle, QR preservation, idempotent replay and transaction guard.';
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
