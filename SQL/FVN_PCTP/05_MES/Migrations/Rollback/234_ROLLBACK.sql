/*
 Rollback 234: restores the live text of IssueTem (221), SyncTemHandlingUnit (224), Split/Merge (226) and SplitMulti (233)
 by reversing the exact replacements of migration 234, then drops the shared procs and the status view.
 The procedures are reverted FIRST because IssueTem calls usp_FVN_ComponentLot_NextTemNo. Does not touch any data.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61550, 'Rollback 234 may run only in FVN_PCTP.', 1;
GO

/* revert usp_FVN_ComponentLot_SyncTemHandlingUnit */
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit')), @new nvarchar(max), @p int, @n int;
DECLARE @from nvarchar(max) = N'IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMergeLine WHERE HandlingUnitId = @HuId AND LineRole = ''TARGET'') THROW 61535, N''QR của tem nhận hàng trùng với tem con sinh ra từ tách/ghép; không cộng số lượng vào tem đó. Hãy phát hành lại tem.'', 1; IF @HuSite <> @Site OR @HuStatus <> ''SEALED''';
DECLARE @to   nvarchar(max) = N'IF @HuSite <> @Site OR @HuStatus <> ''SEALED''';
IF @def IS NULL THROW 61541, N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit is missing.', 1;
IF CHARINDEX(@from, @def) > 0
BEGIN
    SET @n = (LEN(REPLACE(@def, @from, N'#')) - LEN(@def)) / (LEN(@from) - 1) * -1;
    IF @n <> 1 THROW 61542, N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit: expected text must occur exactly once; definition changed, review manually.', 1;
    SET @new = REPLACE(@def, @from, @to);
    SET @p = CHARINDEX(N'PROCEDURE', @new);
    IF @p = 0 THROW 61543, N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit: cannot locate PROCEDURE keyword.', 1;
    SET @new = N'ALTER ' + SUBSTRING(@new, @p, 2147483647);
    EXEC(@new);
END
ELSE IF CHARINDEX(@to, @def) > 0
    PRINT N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit: already in the target state.';
ELSE
    THROW 61544, N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit: neither the original nor the patched text was found; review manually.', 1;
GO

/* revert usp_FVN_ComponentHU_SplitMulti */
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_SplitMulti')), @new nvarchar(max), @p int, @n int;
DECLARE @from nvarchar(max) = N'N''FVN_ComponentLot:'' + @SiteCode + N'':'' + @LotNo';
DECLARE @to   nvarchar(max) = N'N''FVN_COMPONENT_TEMNO:'' + @SiteCode + N''|'' + @LotNo';
IF @def IS NULL THROW 61541, N'MES.usp_FVN_ComponentHU_SplitMulti is missing.', 1;
IF CHARINDEX(@to, @def) > 0
    PRINT N'MES.usp_FVN_ComponentHU_SplitMulti: already in the target state.';
ELSE IF CHARINDEX(@from, @def) > 0
BEGIN
    SET @n = (LEN(REPLACE(@def, @from, N'#')) - LEN(@def)) / (LEN(@from) - 1) * -1;
    IF @n <> 1 THROW 61542, N'MES.usp_FVN_ComponentHU_SplitMulti: expected text must occur exactly once; definition changed, review manually.', 1;
    SET @new = REPLACE(@def, @from, @to);
    SET @p = CHARINDEX(N'PROCEDURE', @new);
    IF @p = 0 THROW 61543, N'MES.usp_FVN_ComponentHU_SplitMulti: cannot locate PROCEDURE keyword.', 1;
    SET @new = N'ALTER ' + SUBSTRING(@new, @p, 2147483647);
    EXEC(@new);
END
ELSE
    THROW 61544, N'MES.usp_FVN_ComponentHU_SplitMulti: neither the original nor the patched text was found; review manually.', 1;
GO

/* revert usp_FVN_ComponentHU_Merge */
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_Merge')), @new nvarchar(max), @p int, @n int;
DECLARE @from nvarchar(max) = N'IF EXISTS(SELECT 1 FROM #Source s JOIN MES.FVN_ComponentLotCombineLine y ON y.HandlingUnitId=s.HandlingUnitId JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId=y.ComponentLotCombineId AND g.Status=''OPEN'') THROW 61533, N''Có thùng đang nằm trong tem ghép LOT chưa xuất. Hủy tem ghép trước khi ghép thùng.'', 1; IF EXISTS(SELECT 1 FROM #Source WHERE ISNULL(ProductionLotCode,N'''')<>(SELECT TOP(1) ISNULL(ProductionLotCode,N'''') FROM #Source ORDER BY HandlingUnitId)) THROW 61534, N''Chỉ ghép các thùng cùng ProductionLotCode; ghép khác mã sẽ làm mất truy xuất mã sản xuất.'', 1; EXEC MES.usp_FVN_ComponentLot_LockTemNo @SiteCode=@SiteCode, @LotNo=@LotNo; IF LEN(@Prefix)+10>120 THROW 61225';
DECLARE @to   nvarchar(max) = N'IF LEN(@Prefix)+10>120 THROW 61225';
IF @def IS NULL THROW 61541, N'MES.usp_FVN_ComponentHU_Merge is missing.', 1;
IF CHARINDEX(@from, @def) > 0
BEGIN
    SET @n = (LEN(REPLACE(@def, @from, N'#')) - LEN(@def)) / (LEN(@from) - 1) * -1;
    IF @n <> 1 THROW 61542, N'MES.usp_FVN_ComponentHU_Merge: expected text must occur exactly once; definition changed, review manually.', 1;
    SET @new = REPLACE(@def, @from, @to);
    SET @p = CHARINDEX(N'PROCEDURE', @new);
    IF @p = 0 THROW 61543, N'MES.usp_FVN_ComponentHU_Merge: cannot locate PROCEDURE keyword.', 1;
    SET @new = N'ALTER ' + SUBSTRING(@new, @p, 2147483647);
    EXEC(@new);
END
ELSE IF CHARINDEX(@to, @def) > 0
    PRINT N'MES.usp_FVN_ComponentHU_Merge: already in the target state.';
ELSE
    THROW 61544, N'MES.usp_FVN_ComponentHU_Merge: neither the original nor the patched text was found; review manually.', 1;
GO

/* revert usp_FVN_ComponentHU_Split */
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_Split')), @new nvarchar(max), @p int, @n int;
DECLARE @from nvarchar(max) = N'IF EXISTS(SELECT 1 FROM MES.FVN_ComponentLotCombineLine y JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId=y.ComponentLotCombineId AND g.Status=''OPEN'' WHERE y.HandlingUnitId=@HuId) THROW 61532, N''Thùng đang nằm trong tem ghép LOT chưa xuất. Hủy tem ghép trước khi tách.'', 1; EXEC MES.usp_FVN_ComponentLot_LockTemNo @SiteCode=@SiteCode, @LotNo=@LotNo; IF LEN(@Prefix)+10>120 THROW 61215';
DECLARE @to   nvarchar(max) = N'IF LEN(@Prefix)+10>120 THROW 61215';
IF @def IS NULL THROW 61541, N'MES.usp_FVN_ComponentHU_Split is missing.', 1;
IF CHARINDEX(@from, @def) > 0
BEGIN
    SET @n = (LEN(REPLACE(@def, @from, N'#')) - LEN(@def)) / (LEN(@from) - 1) * -1;
    IF @n <> 1 THROW 61542, N'MES.usp_FVN_ComponentHU_Split: expected text must occur exactly once; definition changed, review manually.', 1;
    SET @new = REPLACE(@def, @from, @to);
    SET @p = CHARINDEX(N'PROCEDURE', @new);
    IF @p = 0 THROW 61543, N'MES.usp_FVN_ComponentHU_Split: cannot locate PROCEDURE keyword.', 1;
    SET @new = N'ALTER ' + SUBSTRING(@new, @p, 2147483647);
    EXEC(@new);
END
ELSE IF CHARINDEX(@to, @def) > 0
    PRINT N'MES.usp_FVN_ComponentHU_Split: already in the target state.';
ELSE
    THROW 61544, N'MES.usp_FVN_ComponentHU_Split: neither the original nor the patched text was found; review manually.', 1;
GO

/* revert usp_FVN_ComponentLot_IssueTem */
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_IssueTem')), @new nvarchar(max), @p int, @n int;
DECLARE @from nvarchar(max) = N'EXEC MES.usp_FVN_ComponentLot_NextTemNo @SiteCode = @SiteCode, @LotNo = @LotNo, @TemNo = @TemNo OUTPUT;';
DECLARE @to   nvarchar(max) = N'SELECT @TemNo = ISNULL(MAX(TemNo), 0) + 1 FROM MES.FVN_ComponentLot WHERE SiteCode = @SiteCode AND LotNo = @LotNo;';
IF @def IS NULL THROW 61541, N'MES.usp_FVN_ComponentLot_IssueTem is missing.', 1;
IF CHARINDEX(@to, @def) > 0
    PRINT N'MES.usp_FVN_ComponentLot_IssueTem: already in the target state.';
ELSE IF CHARINDEX(@from, @def) > 0
BEGIN
    SET @n = (LEN(REPLACE(@def, @from, N'#')) - LEN(@def)) / (LEN(@from) - 1) * -1;
    IF @n <> 1 THROW 61542, N'MES.usp_FVN_ComponentLot_IssueTem: expected text must occur exactly once; definition changed, review manually.', 1;
    SET @new = REPLACE(@def, @from, @to);
    SET @p = CHARINDEX(N'PROCEDURE', @new);
    IF @p = 0 THROW 61543, N'MES.usp_FVN_ComponentLot_IssueTem: cannot locate PROCEDURE keyword.', 1;
    SET @new = N'ALTER ' + SUBSTRING(@new, @p, 2147483647);
    EXEC(@new);
END
ELSE
    THROW 61544, N'MES.usp_FVN_ComponentLot_IssueTem: neither the original nor the patched text was found; review manually.', 1;
GO

IF OBJECT_ID(N'MES.vw_FVN_ComponentTemStatus', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ComponentTemStatus;
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_NextTemNo', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLot_NextTemNo;
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_LockTemNo', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLot_LockTemNo;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '234';
GO
