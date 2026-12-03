/*
 Migration 166: repair the partially applied dynamic LOT cutover from migration 164.
 - Uses the live procedure definitions and token anchors; does not recreate or drop procedures.
 - Keeps canonical LOT data and migration history 163/164.
 - Makes Delivery Scan LOT matching layout-aware (no fixed 13/20 character offsets).
 - Makes production carton/pallet labels use the FG layout and retain the 8-char suffix.
 - Records 166 only after every postcondition succeeds.
 SQL Server 2016 RTM / compatibility 130. No CREATE OR ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME()<>N'FVN_PCTP'
    THROW 55680,N'Migration 166 is for FVN_PCTP only.',1;

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='163')
    THROW 55681,N'Migration 163 must be present before LOT repair.',1;

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='164')
    THROW 55682,N'Migration 164 ledger entry is required; this migration repairs its partial procedure cutover.',1;

IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='166')
    THROW 55683,N'Migration 166 is already recorded. Do not replay it.',1;

IF OBJECT_ID(N'MES.FVN_LotNoLayout',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_LotNoLayoutSegment',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NULL
 OR OBJECT_ID(N'MES.ufn_FVN_LotNo_ReadSegments',N'IF') IS NULL
 OR OBJECT_ID(N'MES.ufn_FVN_LotNoLayout_Resolve',N'IF') IS NULL
    THROW 55684,N'Migration 163 layout objects are incomplete.',1;

IF OBJECT_ID(N'MES.usp_FVN_BuildProductionLotNo',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionLot_Create',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionOrder_LabelBuild',N'P') IS NULL
    THROW 55685,N'One or more required LOT procedures are missing.',1;

DECLARE
    @ProductionCreate nvarchar(max),
    @ConfiguredScan nvarchar(max),
    @LabelBuild nvarchar(max),
    @Builder nvarchar(max),
    @p int,
    @q int,
    @n int,
    @replacement nvarchar(max);

BEGIN TRY
    BEGIN TRANSACTION;

    /* 1. Verify the renderer already installed by the successful part of migration 164. */
    SET @Builder=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_BuildProductionLotNo',N'P'));
    IF @Builder IS NULL
       OR CHARINDEX(N'@LotType varchar(12)',@Builder)=0
       OR CHARINDEX(N'@LayoutId bigint',@Builder)=0
       OR CHARINDEX(N'ufn_FVN_LotNoLayout_Resolve',@Builder)=0
       OR CHARINDEX(N'ufn_FVN_LotNo_ReadSegments',@Builder)=0
        THROW 55686,N'The dynamic LOT renderer is not the migration 164 layout-aware version. Stop; do not guess or overwrite it.',1;

    /* 2. Repair the canonical production LOT writer.
       Patch only the declaration, builder EXEC, canonical insert and existing-lot guard.
       Token-boundary STUFF operations avoid dependence on indentation. */
    SET @ProductionCreate=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionLot_Create',N'P'));
    IF @ProductionCreate IS NULL
        THROW 55687,N'Cannot read MES.usp_FVN_ProductionLot_Create.',1;

    IF CHARINDEX(N'@Lot nvarchar(120)',@ProductionCreate)=0
    BEGIN
        IF CHARINDEX(N'@Lot char(20)',@ProductionCreate)=0
            THROW 55688,N'Production LOT writer does not expose the known legacy @Lot char(20) declaration.',1;

        SET @ProductionCreate=REPLACE(@ProductionCreate,
            N'@Lot char(20),@ItemId5 char(5),@MaterialLotId bigint',
            N'@Lot nvarchar(120),@ItemId5 char(5),@LotType varchar(12),@LayoutId bigint,@GearCode nvarchar(20),@MaterialLotId bigint');

        IF CHARINDEX(N'@Lot nvarchar(120)',@ProductionCreate)=0
            THROW 55689,N'Could not widen the production LOT variable declaration.',1;
    END;

    IF CHARINDEX(N'@LayoutId=@LayoutId OUTPUT',@ProductionCreate)=0
    BEGIN
        SET @p=CHARINDEX(N'EXEC MES.usp_FVN_BuildProductionLotNo',@ProductionCreate);
        IF @p=0 THROW 55690,N'Production LOT writer builder call was not found.',1;
        SET @q=CHARINDEX(N';',@ProductionCreate,@p);
        IF @q=0 THROW 55691,N'Production LOT writer builder call terminator was not found.',1;

        SET @replacement=
            N'SET @LotType=CASE WHEN @IsFinishedProduct=1 THEN ''FG'' ELSE ''WIP'' END;' + CHAR(13)+CHAR(10)+
            N'    EXEC MES.usp_FVN_BuildProductionLotNo @RequestDate=@ProdDate,@SiteCode=@Site,@PartNo=@Part,'+CHAR(13)+CHAR(10)+
            N'         @ShiftCode=@Shift,@LineCode=@LotLine,@DepartmentCode=@LotDept,@LotNo=@Lot OUTPUT,@ItemId5=@ItemId5 OUTPUT,'+CHAR(13)+CHAR(10)+
            N'         @LotType=@LotType,@LayoutId=@LayoutId OUTPUT,@GearCode=@GearCode OUTPUT;';
        SET @ProductionCreate=STUFF(@ProductionCreate,@p,@q-@p+1,@replacement);
    END;

    IF CHARINDEX(N'LotLayoutId,GearCode',@ProductionCreate)=0
    BEGIN
        SET @p=CHARINDEX(N'INSERT MES.FVN_MaterialLot(',@ProductionCreate);
        IF @p=0 THROW 55692,N'Canonical MaterialLot INSERT was not found in production LOT writer.',1;
        SET @q=CHARINDEX(N'VALUES',@ProductionCreate,@p);
        IF @q=0 THROW 55693,N'Canonical MaterialLot VALUES clause was not found.',1;
        SET @q=CHARINDEX(N';',@ProductionCreate,@q);
        IF @q=0 THROW 55694,N'Canonical MaterialLot INSERT terminator was not found.',1;

        SET @replacement=
            N'INSERT MES.FVN_MaterialLot(SiteCode,PartNo,LotNo,LotType,ManufacturedDate,LotStatus,SourceSystem,SourceReference,LotLayoutId,GearCode)'+CHAR(13)+CHAR(10)+
            N'    VALUES(@Site,@Part,@Lot,@LotType,@ProdDate,''AVAILABLE'',''MES'',N''PRODUCTION_ORDER:''+CONVERT(nvarchar(30),@ProductionOrderId),@LayoutId,@GearCode);';
        SET @ProductionCreate=STUFF(@ProductionCreate,@p,@q-@p+1,@replacement);
    END;

    IF CHARINDEX(N'AND LotType=@LotType AND LotLayoutId=@LayoutId',@ProductionCreate)=0
    BEGIN
        SET @p=CHARINDEX(N'ELSE IF NOT EXISTS(SELECT 1 FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId',@ProductionCreate);
        IF @p=0 THROW 55695,N'Existing canonical LOT type guard was not found.',1;
        SET @q=CHARINDEX(N'THROW 53423',@ProductionCreate,@p);
        IF @q=0 THROW 55696,N'Existing canonical LOT conflict THROW was not found.',1;
        SET @n=CHARINDEX(N';',@ProductionCreate,@q);
        IF @n=0 THROW 55697,N'Existing canonical LOT conflict THROW terminator was not found.',1;

        SET @replacement=
            N'ELSE IF NOT EXISTS(SELECT 1 FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId'+CHAR(13)+CHAR(10)+
            N'      AND LotType=@LotType AND LotLayoutId=@LayoutId)'+CHAR(13)+CHAR(10)+
            N'    THROW 55698,N''Existing canonical LOT has a conflicting LotType or LayoutId.'',1;';
        SET @ProductionCreate=STUFF(@ProductionCreate,@p,@n-@p+1,@replacement);
    END;

    IF CHARINDEX(N'CREATE PROCEDURE MES.usp_FVN_ProductionLot_Create',@ProductionCreate)>0
        SET @ProductionCreate=REPLACE(@ProductionCreate,N'CREATE PROCEDURE MES.usp_FVN_ProductionLot_Create',N'ALTER PROCEDURE MES.usp_FVN_ProductionLot_Create');
    IF CHARINDEX(N'CREATE PROC MES.usp_FVN_ProductionLot_Create',@ProductionCreate)>0
        SET @ProductionCreate=REPLACE(@ProductionCreate,N'CREATE PROC MES.usp_FVN_ProductionLot_Create',N'ALTER PROCEDURE MES.usp_FVN_ProductionLot_Create');

    IF CHARINDEX(N'@Lot nvarchar(120)',@ProductionCreate)=0
       OR CHARINDEX(N'@LayoutId=@LayoutId OUTPUT',@ProductionCreate)=0
       OR CHARINDEX(N'LotLayoutId,GearCode',@ProductionCreate)=0
       OR CHARINDEX(N'AND LotType=@LotType AND LotLayoutId=@LayoutId',@ProductionCreate)=0
       OR CHARINDEX(N'ALTER PROCEDURE MES.usp_FVN_ProductionLot_Create',@ProductionCreate)=0
        THROW 55699,N'Production LOT writer repair did not satisfy all source checks.',1;

    EXEC sys.sp_executesql @ProductionCreate;

    /* 3. Repair Delivery Scan LOT pairing.
       Compare complete configured DATE/ITEM/SHIFT/GEAR segments within the scanned
       leading portion. The GEAR segment must be present; external LOTs use exact match.
       No fixed LEFT(...,13/20), SUBSTRING(...,13,1), or assumed LOT width remains. */
    SET @ConfiguredScan=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P'));
    IF @ConfiguredScan IS NULL
        THROW 55700,N'Cannot read MES.usp_FVN_Delivery_ScanAndAllocate.',1;

    IF CHARINDEX(N'ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,@ParsedLotNo)',@ConfiguredScan)=0
    BEGIN
        SET @p=CHARINDEX(N'AND (@ParsedLotNo IS NULL',@ConfiguredScan);
        IF @p=0
            THROW 55701,N'Delivery scan LOT filter is neither the known legacy filter nor the repaired layout-aware filter.',1;
        SET @q=CHARINDEX(N'AND b.StockState IN',@ConfiguredScan,@p);
        IF @q=0 OR @q<=@p
            THROW 55702,N'Delivery scan LOT filter boundary could not be identified.',1;

        SET @replacement=
N'AND
              (
                @ParsedLotNo IS NULL
                OR l.LotNo=@ParsedLotNo
                OR EXISTS
                (
                  SELECT 1
                  FROM MES.FVN_MaterialLot mlKey
                  WHERE mlKey.MaterialLotId=l.MaterialLotId
                    AND mlKey.LotLayoutId IS NOT NULL
                    AND LEN(@ParsedLotNo)<=LEN(l.LotNo)
                    AND EXISTS
                    (
                      SELECT 1
                      FROM MES.ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,@ParsedLotNo) p
                      WHERE p.SegmentCode=''GEAR''
                        AND p.StartPosition+p.SegmentLength-1<=LEN(@ParsedLotNo)
                    )
                    AND NOT EXISTS
                    (
                      SELECT 1
                      FROM MES.FVN_LotNoLayoutSegment k
                      CROSS APPLY MES.ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,@ParsedLotNo) p
                      WHERE k.LayoutId=mlKey.LotLayoutId
                        AND k.SegmentCode IN(''DATE'',''ITEM'',''SHIFT'',''GEAR'')
                        AND p.SegmentCode=k.SegmentCode
                        AND p.StartPosition+p.SegmentLength-1>LEN(@ParsedLotNo)
                    )
                    AND NOT EXISTS
                    (
                      SELECT 1
                      FROM MES.FVN_LotNoLayoutSegment k
                      CROSS APPLY MES.ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,@ParsedLotNo) p
                      CROSS APPLY MES.ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,l.LotNo) s
                      WHERE k.LayoutId=mlKey.LotLayoutId
                        AND k.SegmentCode IN(''DATE'',''ITEM'',''SHIFT'',''GEAR'')
                        AND p.SegmentCode=k.SegmentCode
                        AND s.SegmentCode=k.SegmentCode
                        AND p.StartPosition+p.SegmentLength-1<=LEN(@ParsedLotNo)
                        AND (p.SegmentLength<>s.SegmentLength
                             OR ISNULL(p.SegmentValue,N'''')<>ISNULL(s.SegmentValue,N''''))
                    )
                )
              )
              ';
        SET @ConfiguredScan=STUFF(@ConfiguredScan,@p,@q-@p,@replacement);
    END;

    IF CHARINDEX(N'ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,@ParsedLotNo)',@ConfiguredScan)=0
       OR CHARINDEX(N'LEFT(l.LotNo,'+N'13)',@ConfiguredScan)>0
       OR CHARINDEX(N'LEFT(l.LotNo,'+N'20)',@ConfiguredScan)>0
        THROW 55703,N'Delivery scan repair did not remove fixed LOT offsets or install the layout reader.',1;

    IF CHARINDEX(N'CREATE PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',@ConfiguredScan)>0
        SET @ConfiguredScan=REPLACE(@ConfiguredScan,N'CREATE PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate');
    IF CHARINDEX(N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',@ConfiguredScan)=0
        THROW 55704,N'Delivery scan procedure header was not normalized to ALTER PROCEDURE.',1;

    EXEC sys.sp_executesql @ConfiguredScan;

    /* 4. Repair production carton/pallet labels.
       These are finished-product labels, so they use the FG layout. The last eight
       characters remain Counter(4)+Quantity(4); 128 chars accommodates 120+8. */
    SET @LabelBuild=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOrder_LabelBuild',N'P'));
    IF @LabelBuild IS NULL
        THROW 55705,N'Cannot read MES.usp_FVN_ProductionOrder_LabelBuild.',1;

    IF CHARINDEX(N'DECLARE @Lot nvarchar(120)',@LabelBuild)=0
    BEGIN
        SET @LabelBuild=REPLACE(@LabelBuild,
            N'DECLARE @Lot char(20), @ItemId5 char(5), @ShiftCode varchar(2) = CONVERT(varchar(2), LTRIM(RTRIM(@Shift)));',
            N'DECLARE @Lot nvarchar(120), @ItemId5 char(5), @LayoutId bigint, @GearCode nvarchar(20), @LotType varchar(12)=''FG'', '+
            N'@ShiftCode varchar(2) = CONVERT(varchar(2), LTRIM(RTRIM(@Shift)));');

        IF CHARINDEX(N'DECLARE @Lot nvarchar(120)',@LabelBuild)=0
            THROW 55706,N'Could not widen the production label LOT declaration.',1;
    END;

    IF CHARINDEX(N'@LayoutId=@LayoutId OUTPUT',@LabelBuild)=0
    BEGIN
        SET @LabelBuild=REPLACE(@LabelBuild,
            N'@LotNo = @Lot OUTPUT, @ItemId5 = @ItemId5 OUTPUT;',
            N'@LotNo = @Lot OUTPUT, @ItemId5 = @ItemId5 OUTPUT,'+CHAR(13)+CHAR(10)+
            N'             @LotType=@LotType,@LayoutId=@LayoutId OUTPUT,@GearCode=@GearCode OUTPUT;');
    END;

    SET @LabelBuild=REPLACE(@LabelBuild,N'@LabelNo varchar(28)',N'@LabelNo varchar(128)');
    IF CHARINDEX(N'CREATE  PROCEDURE MES.usp_FVN_ProductionOrder_LabelBuild',@LabelBuild)>0
        SET @LabelBuild=REPLACE(@LabelBuild,N'CREATE  PROCEDURE MES.usp_FVN_ProductionOrder_LabelBuild',N'ALTER PROCEDURE MES.usp_FVN_ProductionOrder_LabelBuild');
    IF CHARINDEX(N'CREATE PROCEDURE MES.usp_FVN_ProductionOrder_LabelBuild',@LabelBuild)>0
        SET @LabelBuild=REPLACE(@LabelBuild,N'CREATE PROCEDURE MES.usp_FVN_ProductionOrder_LabelBuild',N'ALTER PROCEDURE MES.usp_FVN_ProductionOrder_LabelBuild');

    IF CHARINDEX(N'DECLARE @Lot nvarchar(120)',@LabelBuild)=0
       OR CHARINDEX(N'@LotType=@LotType',@LabelBuild)=0
       OR CHARINDEX(N'@LabelNo varchar(128)',@LabelBuild)=0
       OR CHARINDEX(N'ALTER PROCEDURE MES.usp_FVN_ProductionOrder_LabelBuild',@LabelBuild)=0
        THROW 55707,N'Production label builder repair did not satisfy all source checks.',1;

    EXEC sys.sp_executesql @LabelBuild;

    /* 5. Verify the live definitions after ALTER, including the SQL column capacity.
       The migration ledger is written only after every check has passed. */
    SET @ProductionCreate=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionLot_Create',N'P'));
    SET @ConfiguredScan=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P'));
    SET @LabelBuild=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOrder_LabelBuild',N'P'));
    SET @Builder=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_BuildProductionLotNo',N'P'));

    IF @ProductionCreate IS NULL OR CHARINDEX(N'@Lot nvarchar(120)',@ProductionCreate)=0
       OR CHARINDEX(N'LotLayoutId,GearCode',@ProductionCreate)=0
       OR CHARINDEX(N'AND LotType=@LotType AND LotLayoutId=@LayoutId',@ProductionCreate)=0
        THROW 55708,N'Post-check failed: canonical production LOT writer is not layout-aware.',1;

    IF @ConfiguredScan IS NULL
       OR CHARINDEX(N'ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,@ParsedLotNo)',@ConfiguredScan)=0
       OR CHARINDEX(N'LEFT(l.LotNo,'+N'13)',@ConfiguredScan)>0
       OR CHARINDEX(N'LEFT(l.LotNo,'+N'20)',@ConfiguredScan)>0
        THROW 55709,N'Post-check failed: delivery scan still has fixed LOT offsets or lacks layout reader.',1;

    IF @LabelBuild IS NULL OR CHARINDEX(N'DECLARE @Lot nvarchar(120)',@LabelBuild)=0
       OR CHARINDEX(N'@LotType=@LotType',@LabelBuild)=0
       OR CHARINDEX(N'@LabelNo varchar(128)',@LabelBuild)=0
        THROW 55710,N'Post-check failed: production label builder is not layout-aware or label capacity is too small.',1;

    IF @Builder IS NULL OR CHARINDEX(N'ufn_FVN_LotNoLayout_Resolve',@Builder)=0
       OR CHARINDEX(N'@LotType varchar(12)',@Builder)=0
        THROW 55711,N'Post-check failed: dynamic LOT renderer is not available.',1;

    IF NOT EXISTS
    (
        SELECT 1 FROM sys.columns
        WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOrderLabel')
          AND name=N'LabelNo' AND max_length>=128
    )
        THROW 55712,N'Post-check failed: MES.FVN_ProductionOrderLabel.LabelNo must support at least varchar(128).',1;

    IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='165')
        THROW 55713,N'Migration 165 was already recorded before repair 166; stop and review deployment history.',1;

    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('166',N'Repair dynamic LOT migration 164: canonical writer, layout-aware delivery scan and FG carton/pallet label builder');

    COMMIT TRANSACTION;

    SELECT MigrationVersion,MigrationName
    FROM MES.FVN_SchemaMigration
    WHERE MigrationVersion IN('163','164','166')
    ORDER BY TRY_CONVERT(int,MigrationVersion);
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
