/*
 Migration 167: repair the LOT layout reader/preview contract left incomplete by migration 163/165.
 Root cause: MES.FVN_LotNoLayoutSegment has FormatCode, but
 MES.ufn_FVN_LotNo_ReadSegments did not project it. Migration 165 Preview selects it.
 SQL Server 2016 RTM compatible. Does not change LOT data or layout definitions.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 55720,N'Migration 167 is for FVN_PCTP only.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='163')
    THROW 55721,N'Migration 163 must be applied first.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='166')
    THROW 55722,N'Migration 166 must be applied and verified first.',1;
IF OBJECT_ID(N'MES.FVN_LotNoLayoutSegment',N'U') IS NULL
    THROW 55723,N'MES.FVN_LotNoLayoutSegment does not exist.',1;
IF COL_LENGTH(N'MES.FVN_LotNoLayoutSegment',N'FormatCode') IS NULL
    THROW 55724,N'MES.FVN_LotNoLayoutSegment.FormatCode is missing; inspect the base layout migration.',1;
IF OBJECT_ID(N'MES.ufn_FVN_LotNo_ReadSegments',N'IF') IS NULL
    THROW 55725,N'MES.ufn_FVN_LotNo_ReadSegments does not exist.',1;
GO

/* Keep the existing inline TVF contract and add the persisted FormatCode projection.
   ALTER (not DROP) preserves dependencies from delivery scan and the stable reader. */
ALTER FUNCTION MES.ufn_FVN_LotNo_ReadSegments
(
    @LayoutId bigint,
    @LotNo nvarchar(120)
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        s.LayoutId,
        s.SequenceNo,
        s.SegmentCode,
        s.ValueSource,
        s.SourceParameter,
        s.FormatCode,
        CASE
            WHEN l.LayoutMode='EXTERNAL' THEN 1
            ELSE CONVERT(int,
                1 + SUM(s.SegmentLength) OVER
                    (PARTITION BY s.LayoutId ORDER BY s.SequenceNo
                     ROWS UNBOUNDED PRECEDING) - s.SegmentLength)
        END AS StartPosition,
        s.SegmentLength,
        CASE
            WHEN l.LayoutMode='EXTERNAL' THEN @LotNo
            WHEN s.SegmentLength>0 THEN SUBSTRING
            (
                @LotNo,
                CONVERT(int,
                    1 + SUM(s.SegmentLength) OVER
                        (PARTITION BY s.LayoutId ORDER BY s.SequenceNo
                         ROWS UNBOUNDED PRECEDING) - s.SegmentLength),
                s.SegmentLength
            )
            ELSE N''
        END AS SegmentValue
    FROM MES.FVN_LotNoLayoutSegment AS s
    INNER JOIN MES.FVN_LotNoLayout AS l
        ON l.LayoutId=s.LayoutId
    WHERE s.LayoutId=@LayoutId
      AND @LotNo IS NOT NULL
);
GO

/* Recreate Preview so SQL Server compiles it against the repaired TVF metadata. */
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Preview',N'P') IS NOT NULL
    DROP PROCEDURE MES.usp_FVN_LotNoLayout_Preview;
GO
CREATE PROCEDURE MES.usp_FVN_LotNoLayout_Preview
    @SiteCode nvarchar(30),
    @LayoutId bigint,
    @SampleLotNo nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;

    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    IF @SiteCode=N'' OR @LayoutId IS NULL
        THROW 55726,N'SiteCode and LayoutId are required.',1;

    IF NOT EXISTS
    (
        SELECT 1
        FROM MES.FVN_LotNoLayout
        WHERE LayoutId=@LayoutId
          AND SiteCode=@SiteCode
    )
        THROW 55727,N'Layout does not belong to the selected Site.',1;

    SELECT
        l.LayoutId,
        l.SiteCode,
        l.LotType,
        l.VersionNo,
        l.LayoutMode,
        l.LayoutStatus,
        l.MaxLotLength,
        LEN(@SampleLotNo) AS SampleLength,
        CASE
            WHEN l.LayoutMode='EXTERNAL' THEN 'OPAQUE'
            WHEN LEN(@SampleLotNo)=SUM(CONVERT(int,s.SegmentLength)) THEN 'MATCH'
            ELSE 'LENGTH_MISMATCH'
        END AS PreviewStatus
    FROM MES.FVN_LotNoLayout AS l
    INNER JOIN MES.FVN_LotNoLayoutSegment AS s
        ON s.LayoutId=l.LayoutId
    WHERE l.LayoutId=@LayoutId
    GROUP BY
        l.LayoutId,l.SiteCode,l.LotType,l.VersionNo,l.LayoutMode,
        l.LayoutStatus,l.MaxLotLength;

    SELECT
        r.SequenceNo,
        r.SegmentCode,
        r.SegmentLength,
        r.ValueSource,
        r.SourceParameter,
        r.FormatCode,
        r.StartPosition,
        r.SegmentValue
    FROM MES.ufn_FVN_LotNo_ReadSegments(@LayoutId,@SampleLotNo) AS r
    ORDER BY r.SequenceNo;
END;
GO

/* Compile-time and metadata postconditions before recording the migration. */
IF COL_LENGTH(N'MES.FVN_LotNoLayoutSegment',N'FormatCode') IS NULL
    THROW 55728,N'Postcondition failed: segment FormatCode column is missing.',1;
IF OBJECT_ID(N'MES.ufn_FVN_LotNo_ReadSegments',N'IF') IS NULL
    THROW 55729,N'Postcondition failed: segment reader is missing.',1;
IF NOT EXISTS
(
    SELECT 1
    FROM sys.columns
    WHERE object_id=OBJECT_ID(N'MES.ufn_FVN_LotNo_ReadSegments')
      AND name=N'FormatCode'
)
    THROW 55730,N'Postcondition failed: segment reader does not expose FormatCode.',1;
IF OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Preview',N'P') IS NULL
    THROW 55731,N'Postcondition failed: Preview procedure is missing.',1;
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Preview',N'P')) IS NULL
    THROW 55732,N'Postcondition failed: Preview definition is not readable.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='167')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('167',N'Repair LOT layout segment reader FormatCode projection and Preview procedure');
GO

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion IN('163','164','165','166','167')
ORDER BY TRY_CONVERT(int,MigrationVersion);

SELECT
    OBJECT_SCHEMA_NAME(object_id) AS SchemaName,
    name AS ObjectName,
    type_desc AS ObjectType,
    modify_date
FROM sys.objects
WHERE object_id IN
(
    OBJECT_ID(N'MES.ufn_FVN_LotNo_ReadSegments'),
    OBJECT_ID(N'MES.usp_FVN_LotNoLayout_Preview')
);
GO
