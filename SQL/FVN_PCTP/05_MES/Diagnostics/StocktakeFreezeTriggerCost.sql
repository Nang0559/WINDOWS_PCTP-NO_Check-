/*
 Cost of the stocktake ledger fence (read-only). TR_FVN_InventoryTransaction_StocktakeFreeze evaluates MES.vw_FVN_StocktakeFrozenLocation
 (several joins + DISTINCT) for every insert into MES.FVN_InventoryTransaction while ANY freeze is active. Measure it on a copy of FVN_PCTP
 with a realistic number of Slots / Locations, with at least one active freeze, before relying on it during production hours.
 Compare the elapsed time of the view with the normal posting time of your busiest movements; if it is a visible share, index the joined
 dbo.FVN_SlotMesLocation (SiteCode,IsPrimary,IsActive,SlotId) / dbo.FVN_Slot / dbo.FVN_Rack keys or narrow the view per frozen Area.
*/
SET NOCOUNT ON;
SELECT COUNT(*) AS ActiveFreezes FROM MES.FVN_StocktakeFreeze WHERE UnfrozenAtUtc IS NULL;
SET STATISTICS IO ON;
SET STATISTICS TIME ON;
-- Full materialisation (worst case).
SELECT COUNT(*) AS FrozenLocations FROM MES.vw_FVN_StocktakeFrozenLocation;
-- What the trigger really asks: one Site + one Location per inserted row (replace with a real frozen / non-frozen Location).
DECLARE @Site nvarchar(30)=(SELECT TOP (1) SiteCode FROM MES.vw_FVN_StocktakeFrozenLocation),
        @Loc nvarchar(100)=(SELECT TOP (1) LocationNo FROM MES.vw_FVN_StocktakeFrozenLocation);
SELECT COUNT(*) AS HitsForOneLocation FROM MES.vw_FVN_StocktakeFrozenLocation WHERE SiteCode=@Site AND LocationNo=@Loc;
SET STATISTICS TIME OFF;
SET STATISTICS IO OFF;
