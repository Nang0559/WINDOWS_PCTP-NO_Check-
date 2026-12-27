/* 415: after Session Confirm, trim dbo.FVN_SlotLot (oldest first) down to MES on-hand, in the same transaction.
   HU lifecycle for sessions is already handled by tr_FVN_DeliveryAllocation_HULifecycle. SQL Server 2016 RTM compatible (no CREATE OR ALTER). Rollback: Rollback/415_ROLLBACK.sql
   NOT EXECUTED: test DB first. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68300,N'Migration 415 is restricted to FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='413')
    THROW 68301,N'Migration 413 must be ledgered before migration 415.',1;
GO
IF OBJECT_ID(N'dbo.usp_FVN_SlotLot_TrimAfterDelivery',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_SlotLot_TrimAfterDelivery AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_SlotLot_TrimAfterDelivery @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT=0 THROW 68302,N'Must run inside the confirm transaction.',1;
    DECLARE @T TABLE(SlotLotId int PRIMARY KEY,Qty decimal(19,6),Cum decimal(19,6),Excess decimal(19,6));
    ;WITH k AS
    (
        SELECT DISTINCT SiteCode,PartNo,MaterialLotId,LocationNo FROM MES.FVN_DeliveryAllocation
        WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus='POSTED'
    ), s AS
    (
        SELECT sl.SlotLotId,CONVERT(decimal(19,6),sl.Quantity) AS Qty,
               SUM(CONVERT(decimal(19,6),sl.Quantity)) OVER(PARTITION BY k.SiteCode,k.PartNo,k.MaterialLotId,k.LocationNo
                   ORDER BY sl.ImportDate,sl.SlotLotId ROWS UNBOUNDED PRECEDING) AS Cum,
               SUM(CONVERT(decimal(19,6),sl.Quantity)) OVER(PARTITION BY k.SiteCode,k.PartNo,k.MaterialLotId,k.LocationNo)
               -ISNULL((SELECT SUM(b.OnHandQty) FROM MES.FVN_InventoryBalance b WHERE b.SiteCode=k.SiteCode
                   AND b.PartNo=k.PartNo AND b.MaterialLotId=k.MaterialLotId AND b.LocationNo=k.LocationNo),0) AS Excess
        FROM k
        JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode=k.SiteCode AND m.LocationNo=k.LocationNo
             AND m.IsPrimary=1 AND m.IsActive=1
        JOIN dbo.FVN_SlotLot sl WITH(UPDLOCK,HOLDLOCK) ON sl.SiteCode=m.SiteCode AND sl.SlotId=m.SlotId
             AND sl.ItemCode=k.PartNo AND sl.MaterialLotId=k.MaterialLotId
    )
    INSERT @T SELECT SlotLotId,Qty,Cum,Excess FROM s WHERE Excess>0 AND Cum-Qty<Excess;

    IF EXISTS(SELECT 1 FROM @T WHERE Excess<>FLOOR(Excess))
        THROW 68303,N'QTY_MISMATCH: fractional quantity cannot be projected to FVN_SlotLot.',1;

    DELETE sl FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId WHERE t.Cum<=t.Excess;
    UPDATE sl SET Quantity=t.Cum-t.Excess FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId
    WHERE t.Cum>t.Excess;
END;
GO
BEGIN TRANSACTION;
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P')),
        @Anchor nvarchar(200)=N'THROW 58446,N''Delivery session state changed before final confirmation.'',1;',@P int,@Q int;
IF @Def IS NULL THROW 68304,N'MES.usp_FVN_Delivery_Confirm is missing.',1;
IF CHARINDEX(N'usp_FVN_SlotLot_TrimAfterDelivery',@Def)=0
BEGIN
    SET @P=CHARINDEX(@Anchor,@Def);
    IF @P=0 THROW 68305,N'Delivery_Confirm anchor not found.',1;
    SET @Def=STUFF(@Def,@P+LEN(@Anchor),0,N'
        EXEC dbo.usp_FVN_SlotLot_TrimAfterDelivery @DeliverySessionId=@DeliverySessionId;');
    SET @P=CHARINDEX(N'CREATE',@Def);
    WHILE @P>0
    BEGIN
        SET @Q=@P+6;
        WHILE SUBSTRING(@Def,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
        IF SUBSTRING(@Def,@Q,4)=N'PROC' BREAK;
        SET @P=CHARINDEX(N'CREATE',@Def,@P+6);
    END;
    IF @P>0 SET @Def=STUFF(@Def,@P,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='415')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('415',N'SlotLot projection after session confirm');
COMMIT TRANSACTION;
GO
