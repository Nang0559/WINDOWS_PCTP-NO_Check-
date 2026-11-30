/*
 Migration 108: site-scoped FVN stock history report procedure.
 Prerequisite: 107 (delivery part/genealogy chain).
 Replaces the missing B7R2_FCC.sp_GetStockHistory fallback.
 SQL Server 2016. Read-only. Returns the established history columns consumed by
 StockHistoryRepository, including QR/document/slot evidence.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 51800, 'Migration 108 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 51801, 'Run MES migrations 000..013 first.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='107')
    THROW 51802, 'Migration 107 must be applied before migration 108.', 1;
IF OBJECT_ID(N'dbo.FVN_StockHistory', N'U') IS NULL
    THROW 51803, 'dbo.FVN_StockHistory (migration 015) is required.', 1;
GO

IF OBJECT_ID(N'dbo.usp_FVN_Report_StockHistory', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Report_StockHistory AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_Report_StockHistory
    @SiteCode nvarchar(30),
    @FromDate datetime = NULL,
    @ToDate datetime = NULL,
    @ItemCode nvarchar(100) = NULL,
    @LotNo nvarchar(400) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SET @SiteCode = NULLIF(LTRIM(RTRIM(@SiteCode)),N'');
    IF @SiteCode IS NULL
        THROW 51810, N'usp_FVN_Report_StockHistory: @SiteCode is required.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 51811, N'usp_FVN_Report_StockHistory: SiteCode is not active.', 1;
    IF @FromDate IS NOT NULL AND @ToDate IS NOT NULL AND @FromDate>@ToDate
        THROW 51812, N'usp_FVN_Report_StockHistory: FromDate must be <= ToDate.', 1;

    SELECT SH.Id,
           SH.ActionType,
           SH.ItemCode,
           SH.TemCode,
           SH.LotNo,
           SH.Quantity,
           SH.[Date],
           SH.PerformedBy,
           SH.MaPhieu,
           SH.FromSlotId,
           SH.ToSlotId,
           COALESCE(SH.SlotId, SL.SlotId) AS SlotId,
           COALESCE(NULLIF(SH.QrData,N''),SL.QrData) AS QrData
    FROM dbo.FVN_StockHistory AS SH
    OUTER APPLY
    (
        SELECT TOP (1) sl.SlotId, sl.QrData
        FROM dbo.FVN_SlotLot AS sl
        WHERE sl.SiteCode=SH.SiteCode
          AND (NULLIF(SH.QrData,N'') IS NULL
               OR COALESCE(SH.ToSlotId,SH.FromSlotId,SH.SlotId) IS NULL)
          AND sl.LotNo=SH.LotNo
          AND sl.ItemCode=SH.ItemCode
          AND (SH.TemCode IS NULL OR sl.TemCode=SH.TemCode)
          AND (COALESCE(SH.ToSlotId,SH.FromSlotId,SH.SlotId) IS NULL
               OR sl.SlotId=COALESCE(SH.ToSlotId,SH.FromSlotId,SH.SlotId))
        ORDER BY ABS(DATEDIFF(SECOND,sl.CreatedDate,SH.[Date]))
    ) AS SL
    WHERE SH.SiteCode=@SiteCode
      AND (@FromDate IS NULL OR SH.[Date]>=@FromDate)
      AND (@ToDate IS NULL OR SH.[Date]<=@ToDate)
      AND (@ItemCode IS NULL OR SH.ItemCode=@ItemCode)
      AND (@LotNo IS NULL OR SH.LotNo LIKE N'%'+@LotNo+N'%')
    ORDER BY SH.[Date] DESC, SH.Id DESC;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='108')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('108',N'Site-scoped FVN stock history report procedure');
GO
SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration WHERE MigrationVersion='108';
GO
