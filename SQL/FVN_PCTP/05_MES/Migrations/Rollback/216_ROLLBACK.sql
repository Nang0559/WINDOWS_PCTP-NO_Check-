/* Rollback of migration 216. Drops the FG receipt trigger and removes the 216 guards from the two 034 procedures
   (same OBJECT_DEFINITION technique, in reverse). Run in FVN_PCTP. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61320,N'Rollback 216 chi chay trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='216') THROW 61321,N'Migration 216 chua duoc ap dung.',1;
GO
IF OBJECT_ID(N'MES.tr_FVN_InventoryTransaction_FgReceiptNotOverProduced',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_InventoryTransaction_FgReceiptNotOverProduced;
GO
/* Consume: remove the block between the "216 guards" marker and the THROW 61302 statement. */
DECLARE @def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume'));
DECLARE @s int=CHARINDEX(N'/* 216 guards */',@def);
DECLARE @tail nvarchar(200)=N'THROW 61302,''Consumption exceeds the BOM required quantity of the order material line.'',1;';
DECLARE @e int=CHARINDEX(@tail,@def);
IF @s>0 AND @e>@s
BEGIN
    SET @def=STUFF(@def,@s,@e+LEN(@tail)-@s,N'');
    SET @def=STUFF(@def,CHARINDEX(N'CREATE',@def),6,N'ALTER');
    EXEC(@def);
END
GO
/* OperationComplete: restore the original single UPDATE. */
DECLARE @d2 nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete'));
DECLARE @a nvarchar(200)=N'UPDATE o SET Status=CASE WHEN NOT EXISTS(/*G216AllLotsDone*/';
DECLARE @s2 int=CHARINDEX(@a,@d2);
DECLARE @endMark nvarchar(40)=N'WHERE x3.ProductionLotId=pl3.ProductionLotId AND s3.RoutingId=@RoutingId AND s3.IsFinalOutput=1)),0)';
DECLARE @e2 int=CHARINDEX(@endMark,@d2);
IF @s2>0 AND @e2>@s2
BEGIN
    SET @d2=STUFF(@d2,@s2,@e2+LEN(@endMark)-@s2,N'UPDATE o SET Status=''COMPLETED'',CompletedQty=@GoodQty');
    SET @d2=STUFF(@d2,CHARINDEX(N'CREATE',@d2),6,N'ALTER');
    EXEC(@d2);
END
GO
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='216';
GO
