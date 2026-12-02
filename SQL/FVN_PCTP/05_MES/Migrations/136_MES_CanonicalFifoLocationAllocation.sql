/*
 Migration 136: canonical FIFO allocation preview by LOT and physical MES location.
 Prerequisite: 135.
 This procedure is read-only. It allocates a requested quantity across FIFO LOTs
 and across locations within each LOT. Posting must still occur through the
 canonical movement procedure in the caller's transaction; do not treat this
 preview as a reservation or as a concurrency guarantee.
 SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58600,N'Migration 136 may run only in FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58601,N'Run MES migrations 000..013 first.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='135')
    THROW 58602,N'Migration 135 (canonical inventory balance views) is required.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='136')
    RETURN;
GO
IF OBJECT_ID(N'MES.usp_FVN_Inventory_FifoAllocate',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Inventory_FifoAllocate AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Inventory_FifoAllocate
    @SiteCode nvarchar(30),
    @PartNo nvarchar(100),
    @RequestedQty decimal(19,6),
    @StockState varchar(16)=NULL,
    @AllowPartial bit=0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'') IS NULL
        THROW 58610,N'SiteCode is required.',1;
    IF NULLIF(LTRIM(RTRIM(@PartNo)),N'') IS NULL
        THROW 58611,N'PartNo is required.',1;
    IF @RequestedQty<=0
        THROW 58612,N'RequestedQty must be greater than zero.',1;
    IF @StockState IS NOT NULL AND @StockState NOT IN('AVAILABLE','FG')
        THROW 58613,N'StockState must be AVAILABLE, FG, or NULL.',1;

    ;WITH LocationQty AS
    (
        SELECT
            b.SiteCode,b.PartNo,b.MaterialLotId,b.LocationNo,b.StockState,
            SUM(b.OnHandQty-b.ReservedQty) AS AvailableQty
        FROM MES.FVN_InventoryBalance b
        WHERE b.SiteCode=@SiteCode
          AND b.PartNo=@PartNo
          AND b.StockState IN('AVAILABLE','FG')
          AND (@StockState IS NULL OR b.StockState=@StockState)
          AND b.OnHandQty>b.ReservedQty
        GROUP BY b.SiteCode,b.PartNo,b.MaterialLotId,b.LocationNo,b.StockState
    ),
    LotQty AS
    (
        SELECT
            l.SiteCode,l.PartNo,l.MaterialLotId,l.LotNo,l.FifoAtUtc,
            SUM(q.AvailableQty) AS LotAvailableQty
        FROM MES.vw_FVN_InventoryLotBalance l
        INNER JOIN LocationQty q
          ON q.SiteCode=l.SiteCode AND q.PartNo=l.PartNo AND q.MaterialLotId=l.MaterialLotId
        WHERE l.SiteCode=@SiteCode AND l.PartNo=@PartNo
        GROUP BY l.SiteCode,l.PartNo,l.MaterialLotId,l.LotNo,l.FifoAtUtc
    ),
    LotOrder AS
    (
        SELECT
            l.*,
            SUM(l.LotAvailableQty) OVER
            (ORDER BY l.FifoAtUtc,l.LotNo,l.MaterialLotId
             ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS LotCumQty
        FROM LotQty l
    ),
    LotAllocation AS
    (
        SELECT
            l.*,
            CASE WHEN l.LotCumQty-l.LotAvailableQty>=@RequestedQty THEN CONVERT(decimal(19,6),0)
                 WHEN l.LotCumQty<=@RequestedQty THEN l.LotAvailableQty
                 ELSE @RequestedQty-(l.LotCumQty-l.LotAvailableQty) END AS LotPickQty
        FROM LotOrder l
    ),
    LocationOrder AS
    (
        SELECT
            q.SiteCode,q.PartNo,q.MaterialLotId,q.LocationNo,q.StockState,q.AvailableQty,
            l.LotNo,l.FifoAtUtc,l.LotAvailableQty,l.LotPickQty,
            SUM(q.AvailableQty) OVER
            (PARTITION BY q.SiteCode,q.PartNo,q.MaterialLotId
             ORDER BY q.LocationNo,q.StockState
             ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS LocationCumQty
        FROM LocationQty q
        INNER JOIN LotAllocation l
          ON l.SiteCode=q.SiteCode AND l.PartNo=q.PartNo AND l.MaterialLotId=q.MaterialLotId
    ),
    Allocation AS
    (
        SELECT
            SiteCode,PartNo,LotNo,MaterialLotId,LocationNo,StockState,
            FifoAtUtc,AvailableQty,LotAvailableQty,LotPickQty,
            CASE WHEN LocationCumQty-AvailableQty>=LotPickQty THEN CONVERT(decimal(19,6),0)
                 WHEN LocationCumQty<=LotPickQty THEN AvailableQty
                 ELSE LotPickQty-(LocationCumQty-AvailableQty) END AS PickQty
        FROM LocationOrder
    )
    SELECT
        SiteCode,PartNo,LotNo,MaterialLotId,LocationNo,StockState,
        FifoAtUtc,AvailableQty,LotAvailableQty,LotPickQty,PickQty,
        @RequestedQty AS RequestedQty,
        CASE WHEN SUM(PickQty) OVER()=@RequestedQty THEN CONVERT(bit,1) ELSE CONVERT(bit,0) END AS IsFullyAllocated
    FROM Allocation
    WHERE PickQty>0
      AND (@AllowPartial=1 OR (SELECT ISNULL(SUM(PickQty),0) FROM Allocation)=@RequestedQty)
    ORDER BY FifoAtUtc,LotNo,MaterialLotId,LocationNo,StockState;
END;
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Inventory_FifoAllocate',N'P')) NOT LIKE N'%@RequestedQty%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Inventory_FifoAllocate',N'P')) NOT LIKE N'%FVN_InventoryBalance%'
    THROW 58621,N'Migration 136 chưa tạo đúng procedure FIFO canonical.',1;
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('136',N'Canonical FIFO allocation preview across LOTs and locations');
GO
SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='136';
GO
