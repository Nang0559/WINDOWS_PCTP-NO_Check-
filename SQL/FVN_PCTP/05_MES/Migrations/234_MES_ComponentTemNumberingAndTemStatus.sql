/*
 Migration 234 - component tem numbering, split/merge guards and per-carton tem status.

 Problems fixed (verified in migrations 221, 224, 226, 233):
   1. usp_FVN_ComponentLot_IssueTem (221) numbered new tems with MAX(TemNo)+1 over MES.FVN_ComponentLot only, so it could not see
      the tem QRs FVN1|<LOT>|<n> created by split/merge (they exist only in MES.FVN_HandlingUnit). A later receipt then hit
      usp_FVN_ComponentLot_SyncTemHandlingUnit (224), which found the existing carton by QR and silently ADDED the received quantity.
      -> new shared proc usp_FVN_ComponentLot_NextTemNo (max over ComponentLot AND HandlingUnit QRs) used by IssueTem;
         SyncTemHandlingUnit now refuses to add quantity to a carton that was produced by a split/merge.
   2. Tem numbering used three different applock names (221: FVN_ComponentLot:Site:LotNo, 233: FVN_COMPONENT_TEMNO:Site|LotNo,
      226 split/merge: none). All paths now take FVN_ComponentLot:<Site>:<LotNo> (usp_FVN_ComponentLot_LockTemNo).
   3. Split/Merge of one LOT carton (226) ignored an OPEN manual combine tem (FVNG, 233); only SplitMulti blocked it.
      Split and Merge now refuse a carton held by an OPEN combine. Merge also refuses cartons with different ProductionLotCode
      (it used to keep the first carton's code and silently drop the others).
   4. MES.vw_FVN_ComponentTemStatus: per-carton tem status (received / split child / merge target, remaining quantity at PART / WIP,
      source and derived tem QRs, OPEN combine hold) for the warehouse screen.

 Not changed: stock quantities. Nothing here writes FVN_InventoryTransaction / FVN_InventoryBalance.
 The patched procedures are rewritten from OBJECT_DEFINITION with an exact single-occurrence text replacement; if a definition no
 longer contains the expected text the migration stops with 6154x instead of guessing. Re-running is safe.
 Requires 221, 224, 226 and 233. SQL Server 2016 RTM compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61530, 'Migration 234 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '233')
    THROW 61531, 'Migration 233 must be applied before 234.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_IssueTem', N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit', N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ComponentHU_Split', N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ComponentHU_Merge', N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ComponentHU_SplitMulti', N'P') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentLotCombine', N'U') IS NULL
    THROW 61536, 'Procedures / tables from 221, 224, 226 and 233 are missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '234')
    THROW 61537, 'Migration 234 was already applied.', 1;
GO

/* ===================== 1. Shared tem numbering ===================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_LockTemNo', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLot_LockTemNo;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentLot_LockTemNo
    @SiteCode nvarchar(30), @LotNo nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    /* Same resource name as usp_FVN_ComponentLot_IssueTem (221). Held until the caller's transaction ends. */
    IF @@TRANCOUNT = 0 THROW 61538, 'usp_FVN_ComponentLot_LockTemNo must run inside a transaction.', 1;
    DECLARE @Lock int, @Resource nvarchar(255) = LEFT(N'FVN_ComponentLot:' + @SiteCode + N':' + @LotNo, 255);
    EXEC @Lock = sys.sp_getapplock @Resource = @Resource, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
    IF @Lock < 0 THROW 61539, 'Cannot lock the component LOT for tem numbering.', 1;
END
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_NextTemNo', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLot_NextTemNo;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentLot_NextTemNo
    @SiteCode nvarchar(30), @LotNo nvarchar(120), @TemNo int OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    /* Next tem number of a LOT = 1 + the highest number used by a received tem OR by any carton QR FVN1|<LotNo>|<n>
       (split/merge children live only in MES.FVN_HandlingUnit). Numbers are never reused. */
    EXEC MES.usp_FVN_ComponentLot_LockTemNo @SiteCode = @SiteCode, @LotNo = @LotNo;
    DECLARE @Prefix nvarchar(140) = N'FVN1|' + @LotNo + N'|', @Pattern nvarchar(400), @MaxLot int, @MaxHu int;
    SET @Pattern = REPLACE(REPLACE(REPLACE(REPLACE(@Prefix, N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'[', N'\[') + N'%';
    SELECT @MaxLot = ISNULL(MAX(TemNo), 0) FROM MES.FVN_ComponentLot WHERE LotNo = @LotNo;
    SELECT @MaxHu = ISNULL(MAX(TRY_CONVERT(int, SUBSTRING(h.QrPayload, LEN(@Prefix) + 1, 20))), 0)
      FROM MES.FVN_HandlingUnit h
     WHERE h.QrPayload LIKE @Pattern ESCAPE N'\' AND LEFT(h.QrPayload, LEN(@Prefix)) = @Prefix;
    SET @TemNo = CASE WHEN @MaxLot > @MaxHu THEN @MaxLot ELSE @MaxHu END + 1;
END
GO
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLot_LockTemNo TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLot_NextTemNo TO MES_Operator;
END;
GO

/* ===================== 2. Patch live definitions (single exact replacement each) ===================== */

/* patch usp_FVN_ComponentLot_IssueTem */
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_IssueTem')), @new nvarchar(max), @p int, @n int;
DECLARE @from nvarchar(max) = N'SELECT @TemNo = ISNULL(MAX(TemNo), 0) + 1 FROM MES.FVN_ComponentLot WHERE SiteCode = @SiteCode AND LotNo = @LotNo;';
DECLARE @to   nvarchar(max) = N'EXEC MES.usp_FVN_ComponentLot_NextTemNo @SiteCode = @SiteCode, @LotNo = @LotNo, @TemNo = @TemNo OUTPUT;';
IF @def IS NULL THROW 61541, N'MES.usp_FVN_ComponentLot_IssueTem is missing.', 1;
IF CHARINDEX(@from, @def) > 0
BEGIN
    SET @n = (LEN(REPLACE(@def, @from, N'#')) - LEN(@def)) / (LEN(@from) - 1) * -1;
    IF @n <> 1 THROW 61542, N'MES.usp_FVN_ComponentLot_IssueTem: expected text must occur exactly once; definition changed, review manually.', 1;
    SET @new = REPLACE(@def, @from, @to);
    SET @p = CHARINDEX(N'PROCEDURE', @new);
    IF @p = 0 THROW 61543, N'MES.usp_FVN_ComponentLot_IssueTem: cannot locate PROCEDURE keyword.', 1;
    SET @new = N'ALTER ' + SUBSTRING(@new, @p, 2147483647);
    EXEC(@new);
END
ELSE IF CHARINDEX(@to, @def) > 0
    PRINT N'MES.usp_FVN_ComponentLot_IssueTem: already in the target state.';
ELSE
    THROW 61544, N'MES.usp_FVN_ComponentLot_IssueTem: neither the original nor the patched text was found; review manually.', 1;
GO

/* patch usp_FVN_ComponentHU_Split */
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_Split')), @new nvarchar(max), @p int, @n int;
DECLARE @from nvarchar(max) = N'IF LEN(@Prefix)+10>120 THROW 61215';
DECLARE @to   nvarchar(max) = N'IF EXISTS(SELECT 1 FROM MES.FVN_ComponentLotCombineLine y JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId=y.ComponentLotCombineId AND g.Status=''OPEN'' WHERE y.HandlingUnitId=@HuId) THROW 61532, N''Thùng đang nằm trong tem ghép LOT chưa xuất. Hủy tem ghép trước khi tách.'', 1; EXEC MES.usp_FVN_ComponentLot_LockTemNo @SiteCode=@SiteCode, @LotNo=@LotNo; IF LEN(@Prefix)+10>120 THROW 61215';
IF @def IS NULL THROW 61541, N'MES.usp_FVN_ComponentHU_Split is missing.', 1;
IF CHARINDEX(@to, @def) > 0
    PRINT N'MES.usp_FVN_ComponentHU_Split: already in the target state.';
ELSE IF CHARINDEX(@from, @def) > 0
BEGIN
    SET @n = (LEN(REPLACE(@def, @from, N'#')) - LEN(@def)) / (LEN(@from) - 1) * -1;
    IF @n <> 1 THROW 61542, N'MES.usp_FVN_ComponentHU_Split: expected text must occur exactly once; definition changed, review manually.', 1;
    SET @new = REPLACE(@def, @from, @to);
    SET @p = CHARINDEX(N'PROCEDURE', @new);
    IF @p = 0 THROW 61543, N'MES.usp_FVN_ComponentHU_Split: cannot locate PROCEDURE keyword.', 1;
    SET @new = N'ALTER ' + SUBSTRING(@new, @p, 2147483647);
    EXEC(@new);
END
ELSE
    THROW 61544, N'MES.usp_FVN_ComponentHU_Split: neither the original nor the patched text was found; review manually.', 1;
GO

/* patch usp_FVN_ComponentHU_Merge */
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_Merge')), @new nvarchar(max), @p int, @n int;
DECLARE @from nvarchar(max) = N'IF LEN(@Prefix)+10>120 THROW 61225';
DECLARE @to   nvarchar(max) = N'IF EXISTS(SELECT 1 FROM #Source s JOIN MES.FVN_ComponentLotCombineLine y ON y.HandlingUnitId=s.HandlingUnitId JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId=y.ComponentLotCombineId AND g.Status=''OPEN'') THROW 61533, N''Có thùng đang nằm trong tem ghép LOT chưa xuất. Hủy tem ghép trước khi ghép thùng.'', 1; IF EXISTS(SELECT 1 FROM #Source WHERE ISNULL(ProductionLotCode,N'''')<>(SELECT TOP(1) ISNULL(ProductionLotCode,N'''') FROM #Source ORDER BY HandlingUnitId)) THROW 61534, N''Chỉ ghép các thùng cùng ProductionLotCode; ghép khác mã sẽ làm mất truy xuất mã sản xuất.'', 1; EXEC MES.usp_FVN_ComponentLot_LockTemNo @SiteCode=@SiteCode, @LotNo=@LotNo; IF LEN(@Prefix)+10>120 THROW 61225';
IF @def IS NULL THROW 61541, N'MES.usp_FVN_ComponentHU_Merge is missing.', 1;
IF CHARINDEX(@to, @def) > 0
    PRINT N'MES.usp_FVN_ComponentHU_Merge: already in the target state.';
ELSE IF CHARINDEX(@from, @def) > 0
BEGIN
    SET @n = (LEN(REPLACE(@def, @from, N'#')) - LEN(@def)) / (LEN(@from) - 1) * -1;
    IF @n <> 1 THROW 61542, N'MES.usp_FVN_ComponentHU_Merge: expected text must occur exactly once; definition changed, review manually.', 1;
    SET @new = REPLACE(@def, @from, @to);
    SET @p = CHARINDEX(N'PROCEDURE', @new);
    IF @p = 0 THROW 61543, N'MES.usp_FVN_ComponentHU_Merge: cannot locate PROCEDURE keyword.', 1;
    SET @new = N'ALTER ' + SUBSTRING(@new, @p, 2147483647);
    EXEC(@new);
END
ELSE
    THROW 61544, N'MES.usp_FVN_ComponentHU_Merge: neither the original nor the patched text was found; review manually.', 1;
GO

/* patch usp_FVN_ComponentHU_SplitMulti */
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_SplitMulti')), @new nvarchar(max), @p int, @n int;
DECLARE @from nvarchar(max) = N'N''FVN_COMPONENT_TEMNO:'' + @SiteCode + N''|'' + @LotNo';
DECLARE @to   nvarchar(max) = N'N''FVN_ComponentLot:'' + @SiteCode + N'':'' + @LotNo';
IF @def IS NULL THROW 61541, N'MES.usp_FVN_ComponentHU_SplitMulti is missing.', 1;
IF CHARINDEX(@from, @def) > 0
BEGIN
    SET @n = (LEN(REPLACE(@def, @from, N'#')) - LEN(@def)) / (LEN(@from) - 1) * -1;
    IF @n <> 1 THROW 61542, N'MES.usp_FVN_ComponentHU_SplitMulti: expected text must occur exactly once; definition changed, review manually.', 1;
    SET @new = REPLACE(@def, @from, @to);
    SET @p = CHARINDEX(N'PROCEDURE', @new);
    IF @p = 0 THROW 61543, N'MES.usp_FVN_ComponentHU_SplitMulti: cannot locate PROCEDURE keyword.', 1;
    SET @new = N'ALTER ' + SUBSTRING(@new, @p, 2147483647);
    EXEC(@new);
END
ELSE IF CHARINDEX(@to, @def) > 0
    PRINT N'MES.usp_FVN_ComponentHU_SplitMulti: already in the target state.';
ELSE
    THROW 61544, N'MES.usp_FVN_ComponentHU_SplitMulti: neither the original nor the patched text was found; review manually.', 1;
GO

/* patch usp_FVN_ComponentLot_SyncTemHandlingUnit */
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit')), @new nvarchar(max), @p int, @n int;
DECLARE @from nvarchar(max) = N'IF @HuSite <> @Site OR @HuStatus <> ''SEALED''';
DECLARE @to   nvarchar(max) = N'IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMergeLine WHERE HandlingUnitId = @HuId AND LineRole = ''TARGET'') THROW 61535, N''QR của tem nhận hàng trùng với tem con sinh ra từ tách/ghép; không cộng số lượng vào tem đó. Hãy phát hành lại tem.'', 1; IF @HuSite <> @Site OR @HuStatus <> ''SEALED''';
IF @def IS NULL THROW 61541, N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit is missing.', 1;
IF CHARINDEX(@to, @def) > 0
    PRINT N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit: already in the target state.';
ELSE IF CHARINDEX(@from, @def) > 0
BEGIN
    SET @n = (LEN(REPLACE(@def, @from, N'#')) - LEN(@def)) / (LEN(@from) - 1) * -1;
    IF @n <> 1 THROW 61542, N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit: expected text must occur exactly once; definition changed, review manually.', 1;
    SET @new = REPLACE(@def, @from, @to);
    SET @p = CHARINDEX(N'PROCEDURE', @new);
    IF @p = 0 THROW 61543, N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit: cannot locate PROCEDURE keyword.', 1;
    SET @new = N'ALTER ' + SUBSTRING(@new, @p, 2147483647);
    EXEC(@new);
END
ELSE
    THROW 61544, N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit: neither the original nor the patched text was found; review manually.', 1;
GO

/* ===================== 3. Per-carton tem status ===================== */
IF OBJECT_ID(N'MES.vw_FVN_ComponentTemStatus', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ComponentTemStatus;
GO
CREATE VIEW MES.vw_FVN_ComponentTemStatus
AS
SELECT b.HandlingUnitId, b.SiteCode, b.PartNo, b.MaterialLotId, b.LotNo, b.QrPayload, b.ContainerCode,
       TRY_CONVERT(int, RIGHT(b.QrPayload, NULLIF(CHARINDEX(N'|', REVERSE(b.QrPayload)), 0) - 1)) AS TemNo,
       b.HandlingUnitStatus,
       CASE WHEN op.OperationType = 'SPLIT' THEN 'SPLIT_CHILD'
            WHEN op.OperationType = 'MERGE' THEN 'MERGE_TARGET'
            WHEN c.ComponentLotId IS NOT NULL THEN 'RECEIVED'
            ELSE 'OTHER' END AS TemKind,
       c.ComponentLotId, c.IssuedQty AS LabelQty, c.ReceivedQty,
       b.EffectivePackedQty, b.PartNotIssuedQty, b.WipRemainingQty, b.ConsumedQty, b.SplitOutQty, b.MergeOutQty,
       b.CartonMaterialState,
       CASE WHEN b.HandlingUnitStatus = 'VOID' AND b.MergeOutQty > 0 THEN N'Đã ghép sang tem mới'
            WHEN b.HandlingUnitStatus = 'VOID' THEN N'Đã hủy'
            WHEN b.SplitOutQty > 0 AND b.PartNotIssuedQty + b.WipRemainingQty > 0 THEN N'Tem gốc đã tách (còn lại)'
            WHEN b.PartNotIssuedQty > 0 AND b.WipRemainingQty > 0 THEN N'Còn tại PART và WIP'
            WHEN b.PartNotIssuedQty > 0 THEN N'Còn tại PART'
            WHEN b.WipRemainingQty > 0 THEN N'Đang ở WIP'
            WHEN b.NgReturnedQty > 0 THEN N'Đã trả NG'
            ELSE N'Đã dùng hết' END AS TemStateText,
       src.SourceTemQr, drv.DerivedTemQr,
       hold.OpenCombineNo, ISNULL(hold.HeldQty, 0) AS HeldByOpenCombineQty
FROM MES.vw_FVN_HandlingUnitWipBalance b
LEFT JOIN MES.FVN_ComponentLot c ON c.QrPayload = b.QrPayload
OUTER APPLY (SELECT TOP (1) m.SplitMergeId, m.OperationType
               FROM MES.FVN_HandlingUnitSplitMergeLine l
               JOIN MES.FVN_HandlingUnitSplitMerge m ON m.SplitMergeId = l.SplitMergeId
              WHERE l.HandlingUnitId = b.HandlingUnitId AND l.LineRole = 'TARGET'
              ORDER BY m.SplitMergeId) op
OUTER APPLY (SELECT STUFF((SELECT N'; ' + h2.QrPayload
                             FROM MES.FVN_HandlingUnitSplitMergeLine l2
                             JOIN MES.FVN_HandlingUnit h2 ON h2.HandlingUnitId = l2.HandlingUnitId
                            WHERE l2.SplitMergeId = op.SplitMergeId AND l2.LineRole = 'SOURCE'
                            ORDER BY l2.LineSeq
                              FOR XML PATH(N''), TYPE).value('.', 'nvarchar(1000)'), 1, 2, N'') AS SourceTemQr) src
OUTER APPLY (SELECT STUFF((SELECT N'; ' + h3.QrPayload
                             FROM MES.FVN_HandlingUnitSplitMergeLine ls
                             JOIN MES.FVN_HandlingUnitSplitMergeLine lt ON lt.SplitMergeId = ls.SplitMergeId AND lt.LineRole = 'TARGET'
                             JOIN MES.FVN_HandlingUnit h3 ON h3.HandlingUnitId = lt.HandlingUnitId
                            WHERE ls.HandlingUnitId = b.HandlingUnitId AND ls.LineRole = 'SOURCE'
                            ORDER BY lt.SplitMergeId
                              FOR XML PATH(N''), TYPE).value('.', 'nvarchar(1000)'), 1, 2, N'') AS DerivedTemQr) drv
OUTER APPLY (SELECT SUM(y.Quantity) AS HeldQty,
                    STUFF((SELECT N', ' + g2.CombineNo
                             FROM MES.FVN_ComponentLotCombineLine y2
                             JOIN MES.FVN_ComponentLotCombine g2 ON g2.ComponentLotCombineId = y2.ComponentLotCombineId AND g2.Status = 'OPEN'
                            WHERE y2.HandlingUnitId = b.HandlingUnitId
                            ORDER BY g2.ComponentLotCombineId
                              FOR XML PATH(N''), TYPE).value('.', 'nvarchar(400)'), 1, 2, N'') AS OpenCombineNo
               FROM MES.FVN_ComponentLotCombineLine y
               JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId = y.ComponentLotCombineId AND g.Status = 'OPEN'
              WHERE y.HandlingUnitId = b.HandlingUnitId) hold;
GO
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT SELECT ON OBJECT::MES.vw_FVN_ComponentTemStatus TO MES_Operator;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '234')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('234', N'Component tem numbering shared lock/max, split-merge guards, per-carton tem status');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '234';
GO
