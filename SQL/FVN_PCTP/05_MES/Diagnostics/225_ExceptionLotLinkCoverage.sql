/* Read-only. Coverage of MaterialLotId on exception-flow tables. Run before and after migration 225.
   Unresolved = NULL MaterialLotId. Composite = LOT text with ',' (cannot be split; stays NULL by design). */
SET NOCOUNT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59909, 'Run in FVN_PCTP.', 1;
DECLARE @T TABLE (Seq int IDENTITY(1,1), TableName sysname, LotCol sysname);
INSERT @T (TableName, LotCol) VALUES
 (N'FVN_PhieuTraHangCT', N'LotNo'), (N'FVN_PhieuXuLyBatThuongAffectedLot', N'LotNo'), (N'FVN_PXLB_ReworkMovement', N'LotNo'),
 (N'FVN_PXLB_CompensationMovement', N'LotNo'), (N'FVN_TraHangQTChungXuat', N'LotXuat'), (N'FVN_TraHangQTChungGiao', N'LotGiao'),
 (N'FVN_TraHangQTChungNhapNG', N'LotNhapLai'), (N'FVN_HangChoGiao', N'LotThung');
CREATE TABLE #R (TableName sysname, TotalRows int, Linked int, Composite int, Unresolved int, Note nvarchar(100));
DECLARE @i int = 1, @n int = (SELECT COUNT(*) FROM @T), @t sysname, @l sysname, @sql nvarchar(max);
WHILE @i <= @n
BEGIN
    SELECT @t = TableName, @l = LotCol FROM @T WHERE Seq = @i; SET @i += 1;
    IF OBJECT_ID(N'dbo.' + QUOTENAME(@t), N'U') IS NULL OR COL_LENGTH(N'dbo.' + @t, N'MaterialLotId') IS NULL OR COL_LENGTH(N'dbo.' + @t, @l) IS NULL
    BEGIN INSERT #R VALUES (@t, 0, 0, 0, 0, N'table/column missing'); CONTINUE; END;
    SET @sql = N'INSERT #R SELECT N''' + @t + N''', COUNT(*),
        SUM(CASE WHEN MaterialLotId IS NOT NULL THEN 1 ELSE 0 END),
        SUM(CASE WHEN MaterialLotId IS NULL AND CHARINDEX(N'','', ' + QUOTENAME(@l) + N') > 0 THEN 1 ELSE 0 END),
        SUM(CASE WHEN MaterialLotId IS NULL AND CHARINDEX(N'','', ' + QUOTENAME(@l) + N') = 0 THEN 1 ELSE 0 END), NULL
        FROM dbo.' + QUOTENAME(@t) + N' WHERE NULLIF(LTRIM(RTRIM(' + QUOTENAME(@l) + N')), N'''') IS NOT NULL;';
    EXEC(@sql);
END;
SELECT * FROM #R ORDER BY TableName;
/* Delivery lots that did not resolve (cannot be traced by MaterialLotId). */
SELECT SiteCode, ResolveStatus, COUNT(*) AS Lots FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot WHERE ResolveStatus <> 'RESOLVED' GROUP BY SiteCode, ResolveStatus;
/* Replacement links available (ticket level). */
IF OBJECT_ID(N'MES.vw_FVN_LotReplacementLink', N'V') IS NOT NULL SELECT COUNT(*) AS ReplacementLinks FROM MES.vw_FVN_LotReplacementLink;
