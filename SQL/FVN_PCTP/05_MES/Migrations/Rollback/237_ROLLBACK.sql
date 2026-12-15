/* Rollback 237: FIFO is again decided by dbo.FVN_ItemFifoConfig only (236). Tables FVN_FifoPolicy / _History are KEPT (configuration and audit). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61690, 'Rollback 237 may run only in FVN_PCTP.', 1;
GO
/* Restore the 236 guards. */
DECLARE @def nvarchar(max), @at int,
        @old nvarchar(max) = N' AND EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@SiteCode AND fc.PartNo=@PartNo AND fc.EnforceFifo=1)',
        @new nvarchar(max) = N' AND EXISTS(SELECT 1 FROM (SELECT MAX(sm.LocationNo) AS LocationNo FROM dbo.FVN_SlotMesLocation sm WHERE sm.SiteCode=@SiteCode AND sm.SlotId=@FromSlotId AND sm.IsPrimary=1 AND sm.IsActive=1) loc CROSS APPLY dbo.ufn_FVN_FifoDecision(@SiteCode,''PART'',loc.LocationNo,@PartNo) fd WHERE fd.EnforceFifo=1)';
SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit'));
IF CHARINDEX(N'ufn_FVN_FifoDecision', @def) > 0
BEGIN
    IF CHARINDEX(@new, @def) = 0
        THROW 61679, 'PostHandlingUnit does not contain exactly one 236 FIFO switch.', 1;
    SET @def = REPLACE(@def, @new, @old);
    SET @at = CHARINDEX(N'CREATE', @def);
    IF @at = 0 THROW 61680, 'Cannot locate CREATE in PostHandlingUnit definition.', 1;
    SET @def = STUFF(@def, @at, 6, N'ALTER');
    EXEC(@def);
END;
GO
DECLARE @def nvarchar(max), @at int,
        @old nvarchar(max) = N' AND EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@Site AND fc.PartNo=@PartNo AND fc.EnforceFifo=1)',
        @new nvarchar(max) = N' AND EXISTS(SELECT 1 FROM (SELECT MAX(sm.LocationNo) AS LocationNo FROM dbo.FVN_SlotMesLocation sm WHERE sm.SiteCode=@Site AND sm.SlotId=@FromSlotId AND sm.IsPrimary=1 AND sm.IsActive=1) loc CROSS APPLY dbo.ufn_FVN_FifoDecision(@Site,''PART'',loc.LocationNo,@PartNo) fd WHERE fd.EnforceFifo=1)';
SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_WhVoucher_PostCarton'));
IF CHARINDEX(N'ufn_FVN_FifoDecision', @def) > 0
BEGIN
    IF CHARINDEX(@new, @def) = 0
        THROW 61681, 'usp_FVN_WhVoucher_PostCarton does not contain exactly one 236 FIFO switch.', 1;
    SET @def = REPLACE(@def, @new, @old);
    SET @at = CHARINDEX(N'CREATE', @def);
    IF @at = 0 THROW 61682, 'Cannot locate CREATE in usp_FVN_WhVoucher_PostCarton definition.', 1;
    SET @def = STUFF(@def, @at, 6, N'ALTER');
    EXEC(@def);
END;
GO
/* Candidates: EnforceFifo per carton, at the PART location the carton would be issued from (same choice as ResolveHandlingUnit). */
DECLARE @def nvarchar(max), @at int,
        @col nvarchar(200) = N'ISNULL(fc.EnforceFifo,0) AS EnforceFifo',
        @join nvarchar(300) = N'LEFT JOIN dbo.FVN_ItemFifoConfig fc ON fc.SiteCode=b.SiteCode AND fc.PartNo=b.PartNo',
        @apply nvarchar(max) = N'OUTER APPLY
    (
        SELECT TOP (1) sm.LocationNo
        FROM MES.FVN_InventoryBalance ib
        JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=ib.SiteCode AND la.LocationNo=ib.LocationNo AND la.AreaCount=1 AND la.AreaCode=''PART''
        JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=la.SiteCode AND sm.LocationNo=ib.LocationNo AND sm.IsPrimary=1 AND sm.IsActive=1
        JOIN dbo.FVN_Slot s ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1
        JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
        JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
        WHERE ib.SiteCode=b.SiteCode AND ib.PartNo=b.PartNo AND ib.MaterialLotId=b.MaterialLotId
          AND ib.StockState=''AVAILABLE'' AND ib.OnHandQty>ib.ReservedQty
        ORDER BY ib.OnHandQty-ib.ReservedQty DESC, sm.SlotId
    ) issueFrom
    OUTER APPLY dbo.ufn_FVN_FifoDecision(b.SiteCode,''PART'',issueFrom.LocationNo,b.PartNo) fifoRule';
SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_ListIssueCandidates'));
IF CHARINDEX(N'ufn_FVN_FifoDecision', @def) > 0
BEGIN
    IF CHARINDEX(N'ISNULL(fifoRule.EnforceFifo,0) AS EnforceFifo', @def) = 0 OR CHARINDEX(@apply, @def) = 0
        THROW 61683, 'usp_FVN_ComponentHU_ListIssueCandidates is not the 236 version.', 1;
    SET @def = REPLACE(@def, N'ISNULL(fifoRule.EnforceFifo,0) AS EnforceFifo', @col);
    SET @def = REPLACE(@def, @apply, @join);
    SET @at = CHARINDEX(N'CREATE', @def);
    IF @at = 0 THROW 61684, 'Cannot locate CREATE in candidates definition.', 1;
    SET @def = STUFF(@def, @at, 6, N'ALTER');
    EXEC(@def);
END;
GO

IF OBJECT_ID(N'dbo.usp_FVN_FifoPolicy_List', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_FifoPolicy_List;
IF OBJECT_ID(N'dbo.usp_FVN_FifoPolicy_Save', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_FifoPolicy_Save;
IF OBJECT_ID(N'dbo.usp_FVN_FifoPolicy_Delete', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_FifoPolicy_Delete;
IF OBJECT_ID(N'dbo.usp_FVN_FifoPolicy_History', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_FifoPolicy_History;
IF OBJECT_ID(N'dbo.usp_FVN_FifoPolicy_Check', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_FifoPolicy_Check;
IF OBJECT_ID(N'dbo.ufn_FVN_FifoDecision', N'IF') IS NOT NULL DROP FUNCTION dbo.ufn_FVN_FifoDecision;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '237';
GO
