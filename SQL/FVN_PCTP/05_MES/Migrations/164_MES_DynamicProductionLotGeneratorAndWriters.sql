/*
 Migration 164: switch canonical production LOT generation and its two SQL consumers to
 the published Site + LotType layout introduced in migration 163.
 V1 output remains byte-for-byte 20 characters. No customer/business LotCodeRule is used.
 Apply after 163. SQL Server 2016 RTM compatible; database compatibility level 130. Avoid CREATE OR ALTER (requires SQL Server 2016 SP1+).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 55640,N'Migration 164 is for FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='163')
 THROW 55641,N'Apply migration 163 first.',1;
IF OBJECT_ID(N'MES.usp_FVN_BuildProductionLotNo',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionLot_Create',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionOrder_LabelBuild',N'P') IS NULL
 THROW 55642,N'Production LOT builder, production LOT writer or production label writer is missing.',1;
GO

/* Widen the legacy fixed 28-character label identity. The final eight characters
   remain counter(4)+quantity(4); LOT itself is now determined by LayoutId. */
IF EXISTS(SELECT 1 FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOrderLabel') AND name=N'LabelNo'
          AND max_length<128)
BEGIN
 IF EXISTS(SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOrderLabel')
           AND name=N'UQ_MES_FVN_ProductionOrderLabel_No')
  ALTER TABLE MES.FVN_ProductionOrderLabel DROP CONSTRAINT UQ_MES_FVN_ProductionOrderLabel_No;
 ALTER TABLE MES.FVN_ProductionOrderLabel ALTER COLUMN LabelNo varchar(128) NOT NULL;
 IF NOT EXISTS(SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOrderLabel')
               AND name=N'UQ_MES_FVN_ProductionOrderLabel_No')
  ALTER TABLE MES.FVN_ProductionOrderLabel ADD CONSTRAINT UQ_MES_FVN_ProductionOrderLabel_No UNIQUE(LabelKind,LabelNo);
END;
GO

/* Dynamic renderer. Existing named-parameter callers remain compatible:
   LotType defaults to WIP; the two new OUTPUT values are optional.
   @GearCodeInput is available only for future layouts with an independent Gear source.
   V1 deliberately obtains Gear from ShiftCode character 2, as configured in migration 163. */
ALTER PROCEDURE MES.usp_FVN_BuildProductionLotNo
    @RequestDate date,
    @SiteCode nvarchar(30),
    @PartNo nvarchar(100),
    @ShiftCode nvarchar(20),
    @LineCode varchar(3),
    @DepartmentCode varchar(4),
    @LotNo nvarchar(120) OUTPUT,
    @ItemId5 char(5) OUTPUT,
    @LotType varchar(12)='WIP',
    @LayoutId bigint=NULL OUTPUT,
    @GearCode nvarchar(20)=NULL OUTPUT,
    @GearCodeInput nvarchar(20)=NULL,
    @LotPurposeCode nvarchar(20)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @PartNo=LTRIM(RTRIM(ISNULL(@PartNo,N'')));
    SET @ShiftCode=LTRIM(RTRIM(ISNULL(@ShiftCode,N'')));
    SET @LineCode=LTRIM(RTRIM(ISNULL(@LineCode,'')));
    SET @DepartmentCode=LTRIM(RTRIM(ISNULL(@DepartmentCode,'')));
    SET @LotType=UPPER(LTRIM(RTRIM(ISNULL(@LotType,''))));
    SET @LotNo=NULL; SET @ItemId5=NULL; SET @LayoutId=NULL; SET @GearCode=NULL;

    IF @RequestDate IS NULL OR @SiteCode=N'' OR @PartNo=N''
        THROW 55643,N'RequestDate, SiteCode and Inventory Part are required for production LOT.',1;
    IF @LotType NOT IN('RAW','WIP','FG','PACK')
        THROW 55644,N'LotType must be RAW, WIP, FG or PACK.',1;
    SELECT @LayoutId=LayoutId
    FROM MES.ufn_FVN_LotNoLayout_Resolve(@SiteCode,@LotType,@RequestDate);
    IF @LayoutId IS NULL
        THROW 55647,N'No PUBLISHED internal LOT layout applies to this Site + LotType + production date.',1;

    IF EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId AND ValueSource IN('SHIFT_CODE','SHIFT_CODE_CHAR'))
       AND NULLIF(@ShiftCode,N'') IS NULL
        THROW 55645,N'The selected layout requires ShiftCode but the production order has no ShiftCode.',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId AND ValueSource='PRODUCTION_LINE_CODE')
       AND LEN(@LineCode)<>3
        THROW 55645,N'The selected layout requires a valid three-character production line code.',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId AND ValueSource IN('PRODUCTION_DEPARTMENT_CODE','MACHINE_CODE4'))
       AND LEN(@DepartmentCode)<>4
        THROW 55645,N'The selected layout requires a valid four-character department code.',1;

    IF EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId AND ValueSource='ITEM_ID5')
    BEGIN
        SELECT @ItemId5=LegacyItemId5
        FROM MES.FVN_ProductionLotItemCodeMap
        WHERE SiteCode=@SiteCode AND PartNo=@PartNo;
        IF @ItemId5 IS NULL
            THROW 55646,N'Historical ItemId5 is not configured for this Site + Inventory Part.',1;
    END;

    DECLARE @LayoutMode varchar(12),@MaxLotLength int,@SegmentCount int,@TotalLength int;
    SELECT @LayoutMode=LayoutMode,@MaxLotLength=MaxLotLength
    FROM MES.FVN_LotNoLayout WHERE LayoutId=@LayoutId;

    IF @LayoutMode<>'GENERATED'
        THROW 55648,N'The selected Site + LotType layout is EXTERNAL; preserve the source LOT instead of generating a new identity.',1;

    SELECT @SegmentCount=COUNT(*),@TotalLength=SUM(CONVERT(int,SegmentLength))
    FROM MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId;
    IF ISNULL(@SegmentCount,0)=0 OR ISNULL(@TotalLength,0)<=0
       OR @TotalLength>@MaxLotLength OR @TotalLength>120
        THROW 55649,N'Published LOT layout has an invalid segment count or total length.',1;

    IF (SELECT COUNT(*) FROM MES.FVN_LotNoLayoutSegment
        WHERE LayoutId=@LayoutId AND SegmentCode='GEAR')<>1
        THROW 55650,N'Published generated LOT layout must contain exactly one GEAR segment.',1;

    DECLARE @MachineCode4 char(4)=NULL,@PlantCode char(2)=NULL;
    IF EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment
              WHERE LayoutId=@LayoutId AND ValueSource='MACHINE_CODE4')
    BEGIN
        SELECT @MachineCode4=MachineCode4
        FROM MES.FVN_ProductionLotMachineCodeMap
        WHERE SiteCode=@SiteCode AND LotLineCode=@LineCode
          AND DepartmentCode=@DepartmentCode AND IsActive=1;
        IF @MachineCode4 IS NULL
            THROW 55651,N'No active MachineCode4 mapping exists for Site + LotLine + Department.',1;
    END;
    IF EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment
              WHERE LayoutId=@LayoutId AND ValueSource='SITE_PLANT_CODE')
    BEGIN
        SELECT @PlantCode=PlantCode
        FROM MES.FVN_SitePlantCode
        WHERE SiteCode=@SiteCode AND IsActive=1 AND PlantCode IS NOT NULL;
        IF @PlantCode IS NULL
            THROW 55652,N'Site has no configured two-character PlantCode. Configure it before publishing/using this LOT layout.',1;
    END;

    DECLARE @Built nvarchar(120)=N'',@SegmentCode varchar(30),@SegmentLength int,
            @ValueSource varchar(40),@SourceParameter nvarchar(100),@FormatCode varchar(20),
            @RawValue nvarchar(4000),@SegmentValue nvarchar(4000),@CharIndex int,
            @GearFound bit=0;

    DECLARE SegmentCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT SegmentCode,SegmentLength,ValueSource,SourceParameter,FormatCode
        FROM MES.FVN_LotNoLayoutSegment
        WHERE LayoutId=@LayoutId
        ORDER BY SequenceNo;
    OPEN SegmentCursor;
    FETCH NEXT FROM SegmentCursor INTO @SegmentCode,@SegmentLength,@ValueSource,@SourceParameter,@FormatCode;

    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @RawValue=NULL; SET @SegmentValue=NULL;
        IF @SegmentLength<=0 OR @SegmentLength>120
            THROW 55653,N'Generated LOT layout contains a zero/invalid fixed segment width.',1;

        IF @ValueSource='PRODUCTION_DATE'
        BEGIN
            IF @FormatCode='YYYYMMDD' SET @RawValue=CONVERT(varchar(8),@RequestDate,112);
            ELSE IF @FormatCode='YYMMDD' OR @FormatCode IS NULL SET @RawValue=CONVERT(varchar(6),@RequestDate,12);
            ELSE THROW 55654,N'Unsupported DATE segment FormatCode.',1;
        END
        ELSE IF @ValueSource='ITEM_ID5'
            SET @RawValue=@ItemId5;
        ELSE IF @ValueSource='SHIFT_CODE'
            SET @RawValue=@ShiftCode;
        ELSE IF @ValueSource='SHIFT_CODE_CHAR'
        BEGIN
            SET @CharIndex=TRY_CONVERT(int,REPLACE(ISNULL(@SourceParameter,N''),N'CHAR_INDEX=',N''));
            IF @CharIndex IS NULL OR @CharIndex<1 OR @CharIndex>LEN(@ShiftCode)
                THROW 55655,N'SHIFT_CODE_CHAR requires a valid CHAR_INDEX in SourceParameter.',1;
            SET @RawValue=SUBSTRING(@ShiftCode,@CharIndex,1);
        END
        ELSE IF @ValueSource='GEAR_CODE'
            SET @RawValue=@GearCodeInput;
        ELSE IF @ValueSource='PRODUCTION_LINE_CODE'
            SET @RawValue=@LineCode;
        ELSE IF @ValueSource='PRODUCTION_DEPARTMENT_CODE'
            SET @RawValue=@DepartmentCode;
        ELSE IF @ValueSource='MACHINE_CODE4'
            SET @RawValue=@MachineCode4;
        ELSE IF @ValueSource='SITE_PLANT_CODE'
            SET @RawValue=@PlantCode;
        ELSE IF @ValueSource='LOT_PURPOSE_CODE'
            SET @RawValue=@LotPurposeCode;
        ELSE IF @ValueSource='ORIGINAL_LOT'
            THROW 55656,N'ORIGINAL_LOT is an EXTERNAL source and cannot be used by the production LOT generator.',1;
        ELSE
            THROW 55657,N'Published LOT layout contains an unsupported ValueSource.',1;

        IF NULLIF(LTRIM(RTRIM(@RawValue)),N'') IS NULL
        BEGIN
            IF EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment
                      WHERE LayoutId=@LayoutId AND SegmentCode=@SegmentCode AND IsRequired=1)
                THROW 55658,N'A required LOT layout segment has no source value.',1;
            SET @RawValue=N'';
        END;

        IF @ValueSource='ITEM_ID5' AND @FormatCode='ZERO_PAD'
            SET @SegmentValue=RIGHT(REPLICATE(N'0',@SegmentLength)+@RawValue,@SegmentLength);
        ELSE
            SET @SegmentValue=@RawValue;

        IF LEN(@SegmentValue)<>@SegmentLength
            THROW 55659,N'A source value length does not match the published LOT layout segment width.',1;

        SET @Built=@Built+@SegmentValue;
        IF @SegmentCode='GEAR'
        BEGIN
            SET @GearCode=@SegmentValue;
            SET @GearFound=1;
        END;

        FETCH NEXT FROM SegmentCursor INTO @SegmentCode,@SegmentLength,@ValueSource,@SourceParameter,@FormatCode;
    END;
    CLOSE SegmentCursor;
    DEALLOCATE SegmentCursor;

    IF @GearFound=0 OR LEN(@Built)<>@TotalLength OR LEN(@Built)>@MaxLotLength OR LEN(@Built)>120
        THROW 55660,N'Generated LOT does not satisfy the published layout length/Gear contract.',1;

    SET @LotNo=@Built;
END;
GO

/* Upgrade the production LOT writer without changing its public inputs.
   The original transaction and idempotency checks are retained; only the LOT type,
   builder contract and persisted layout snapshot are changed. */
DECLARE @ProductionCreate nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionLot_Create',N'P'));
IF @ProductionCreate IS NULL THROW 55661,N'Cannot read MES.usp_FVN_ProductionLot_Create definition.',1;
IF CHARINDEX(N'@Lot nvarchar(120)',@ProductionCreate)=0
BEGIN
 IF CHARINDEX(N'@Lot char(20)',@ProductionCreate)=0
  OR CHARINDEX(N'@LotNo=@Lot OUTPUT',@ProductionCreate)=0
  THROW 55662,N'Production LOT writer source differs from the expected 20-character contract. Stop and review before patching.',1;

 SET @ProductionCreate=REPLACE(@ProductionCreate,N'@Lot char(20),@ItemId5 char(5),@MaterialLotId bigint',
 N'@Lot nvarchar(120),@ItemId5 char(5),@LotType varchar(12),@LayoutId bigint,@GearCode nvarchar(20),@MaterialLotId bigint');
SET @ProductionCreate=REPLACE(@ProductionCreate,
 N'EXEC MES.usp_FVN_BuildProductionLotNo @RequestDate=@ProdDate,@SiteCode=@Site,@PartNo=@Part,
    @ShiftCode=@Shift,@LineCode=@LotLine,@DepartmentCode=@LotDept,@LotNo=@Lot OUTPUT,@ItemId5=@ItemId5 OUTPUT;',
 N'SET @LotType=CASE WHEN @IsFinishedProduct=1 THEN ''FG'' ELSE ''WIP'' END;
   EXEC MES.usp_FVN_BuildProductionLotNo @RequestDate=@ProdDate,@SiteCode=@Site,@PartNo=@Part,
    @ShiftCode=@Shift,@LineCode=@LotLine,@DepartmentCode=@LotDept,@LotNo=@Lot OUTPUT,@ItemId5=@ItemId5 OUTPUT,
    @LotType=@LotType,@LayoutId=@LayoutId OUTPUT,@GearCode=@GearCode OUTPUT;');
SET @ProductionCreate=REPLACE(@ProductionCreate,
 N'INSERT MES.FVN_MaterialLot(SiteCode,PartNo,LotNo,LotType,ManufacturedDate,LotStatus,SourceSystem,SourceReference)
    VALUES(@Site,@Part,@Lot,CASE WHEN @IsFinishedProduct=1 THEN ''FG'' ELSE ''WIP'' END,
     @ProdDate,''AVAILABLE'',''MES'',N''PRODUCTION_ORDER:''+CONVERT(nvarchar(30),@ProductionOrderId));',
 N'INSERT MES.FVN_MaterialLot(SiteCode,PartNo,LotNo,LotType,ManufacturedDate,LotStatus,SourceSystem,SourceReference,LotLayoutId,GearCode)
    VALUES(@Site,@Part,@Lot,@LotType,@ProdDate,''AVAILABLE'',''MES'',N''PRODUCTION_ORDER:''+CONVERT(nvarchar(30),@ProductionOrderId),@LayoutId,@GearCode);');
SET @ProductionCreate=REPLACE(@ProductionCreate,
 N'ELSE IF NOT EXISTS(SELECT 1 FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId
      AND LotType=CASE WHEN @IsFinishedProduct=1 THEN ''FG'' ELSE ''WIP'' END)
    THROW 53423,''Existing canonical LOT has a conflicting LOT type.'',1;',
 N'ELSE IF NOT EXISTS(SELECT 1 FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId
      AND LotType=@LotType AND LotLayoutId=@LayoutId)
    THROW 55663,''Existing canonical LOT has a conflicting LotType or LayoutId.'',1;');
END;
IF CHARINDEX(N'@Lot nvarchar(120)',@ProductionCreate)=0
 OR CHARINDEX(N'@LayoutId=@LayoutId OUTPUT',@ProductionCreate)=0
 OR CHARINDEX(N'LotLayoutId,GearCode',@ProductionCreate)=0
 OR CHARINDEX(N'@LotType=@LotType',@ProductionCreate)=0
 THROW 55664,N'Production LOT writer patch did not replace all expected source fragments.',1;
SET @ProductionCreate=REPLACE(@ProductionCreate,N'CREATE PROCEDURE MES.usp_FVN_ProductionLot_Create',
 N'ALTER PROCEDURE MES.usp_FVN_ProductionLot_Create');
SET @ProductionCreate=REPLACE(@ProductionCreate,N'CREATE PROC MES.usp_FVN_ProductionLot_Create',
 N'ALTER PROCEDURE MES.usp_FVN_ProductionLot_Create');
EXEC sys.sp_executesql @ProductionCreate;
GO

/* Replace migration 162's fixed 20/13-character LOT key comparison.
   Pairing=LOT now compares the named DATE/ITEM/SHIFT/GEAR segments under each candidate
   MaterialLot's stored LayoutId. A short V1 key remains compatible; a future layout can
   move Gear without relying on the first 13 characters. */
DECLARE @ConfiguredScan nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P'));
IF @ConfiguredScan IS NULL THROW 55668,N'Cannot read MES.usp_FVN_Delivery_ScanAndAllocate definition.',1;
IF CHARINDEX(N'ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,@ParsedLotNo)',@ConfiguredScan)=0
BEGIN
 IF CHARINDEX(N'LEFT(l.LotNo,13)',@ConfiguredScan)=0
    OR CHARINDEX(N'LEFT(l.LotNo,20)',@ConfiguredScan)=0
  THROW 55669,N'Delivery scan procedure differs from migration 162 fixed LOT-key contract. Stop and review before patching.',1;

 SET @ConfiguredScan=REPLACE(@ConfiguredScan,
 N'AND (@ParsedLotNo IS NULL
                   OR (LEN(@ParsedLotNo)>=20 AND LEFT(l.LotNo,20)=LEFT(@ParsedLotNo,20))
                   OR (LEN(@ParsedLotNo)>=13 AND LEN(@ParsedLotNo)<20 AND LEFT(l.LotNo,13)=LEFT(@ParsedLotNo,13)))',
 N'AND
              (
                @ParsedLotNo IS NULL
                OR l.LotNo=@ParsedLotNo
                OR EXISTS
                (
                  SELECT 1
                  FROM MES.FVN_MaterialLot mlKey
                  WHERE mlKey.MaterialLotId=l.MaterialLotId
                    AND EXISTS(SELECT 1 FROM MES.FVN_LotNoLayoutSegment k
                               WHERE k.LayoutId=mlKey.LotLayoutId
                                 AND k.SegmentCode IN(''DATE'',''ITEM'',''SHIFT'',''GEAR''))
                    AND NOT EXISTS
                    (
                      SELECT 1
                      FROM MES.FVN_LotNoLayoutSegment k
                      OUTER APPLY
                      (
                        SELECT SegmentValue FROM MES.ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,@ParsedLotNo)
                        WHERE SegmentCode=k.SegmentCode
                      ) scanned
                      OUTER APPLY
                      (
                        SELECT SegmentValue FROM MES.ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,l.LotNo)
                        WHERE SegmentCode=k.SegmentCode
                      ) stored
                      WHERE k.LayoutId=mlKey.LotLayoutId
                        AND k.SegmentCode IN(''DATE'',''ITEM'',''SHIFT'',''GEAR'')
                        AND (scanned.SegmentValue IS NULL
                             OR LEN(scanned.SegmentValue)<>k.SegmentLength
                             OR ISNULL(scanned.SegmentValue,N'''')<>ISNULL(stored.SegmentValue,N''''))
                    )
                )
              )');
END;
IF CHARINDEX(N'ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,@ParsedLotNo)',@ConfiguredScan)=0
 THROW 55669,N'Delivery scan LOT-key migration did not replace the fixed-offset comparison.',1;
SET @ConfiguredScan=REPLACE(@ConfiguredScan,N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',
 N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate');
EXEC sys.sp_executesql @ConfiguredScan;
GO

/* Upgrade production carton/pallet label generation. The label suffix remains 8 digits,
   so LOT length is no longer assumed to be 20 and LabelNo can grow to 68 chars. */
DECLARE @LabelBuild nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOrder_LabelBuild',N'P'));
IF @LabelBuild IS NULL THROW 55665,N'Cannot read MES.usp_FVN_ProductionOrder_LabelBuild definition.',1;
IF CHARINDEX(N'DECLARE @Lot nvarchar(120)',@LabelBuild)=0
BEGIN
 IF CHARINDEX(N'DECLARE @Lot char(20)',@LabelBuild)=0
  OR CHARINDEX(N'@LabelNo varchar(28)',@LabelBuild)=0
  THROW 55666,N'Production label builder source differs from the expected 28-character contract. Stop and review.',1;

 SET @LabelBuild=REPLACE(@LabelBuild,N'DECLARE @Lot char(20), @ItemId5 char(5), @ShiftCode varchar(2) = CONVERT(varchar(2), LTRIM(RTRIM(@Shift)));',
 N'DECLARE @Lot nvarchar(120), @ItemId5 char(5), @LayoutId bigint, @GearCode nvarchar(20), @LotType varchar(12),
                @ShiftCode varchar(2) = CONVERT(varchar(2), LTRIM(RTRIM(@Shift)));
        SELECT @LotType=OutputLotType FROM MES.FVN_ProductionPartPolicy
         WHERE SiteCode=@Site AND PartNo=@Part AND IsActive=1;');
SET @LabelBuild=REPLACE(@LabelBuild,N'@LotNo = @Lot OUTPUT, @ItemId5 = @ItemId5 OUTPUT;',
 N'@LotNo = @Lot OUTPUT, @ItemId5 = @ItemId5 OUTPUT,
             @LotType=@LotType,@LayoutId=@LayoutId OUTPUT,@GearCode=@GearCode OUTPUT;');
SET @LabelBuild=REPLACE(@LabelBuild,N'@LabelNo varchar(28)',N'@LabelNo varchar(128)');
END;
IF CHARINDEX(N'DECLARE @Lot nvarchar(120)',@LabelBuild)=0
 OR CHARINDEX(N'@LotType=@LotType',@LabelBuild)=0
 OR CHARINDEX(N'@LabelNo varchar(128)',@LabelBuild)=0
 THROW 55667,N'Production label builder patch did not replace all expected source fragments.',1;
SET @LabelBuild=REPLACE(@LabelBuild,N'alter  PROCEDURE MES.usp_FVN_ProductionOrder_LabelBuild',
 N'ALTER PROCEDURE MES.usp_FVN_ProductionOrder_LabelBuild');
SET @LabelBuild=REPLACE(@LabelBuild,N'ALTER PROCEDURE MES.usp_FVN_ProductionOrder_LabelBuild',
 N'ALTER PROCEDURE MES.usp_FVN_ProductionOrder_LabelBuild');
EXEC sys.sp_executesql @LabelBuild;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='164')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('164',N'Dynamic production LOT renderer; WIP/FG canonical writer and carton/pallet label length cutover');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='164';
GO
