/*
  036 - Explicitly approve ONE reviewed legacy LOT -> canonical FG LOT mapping.
  The PartMap for the same legacy part must already be approved.
  Edit all four input values. @Confirm=0 is preview; set to 1 only after review.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 65045,N'Run only in FVN_PCTP.',1;

DECLARE @SiteCode nvarchar(30)=N'VN2W';
DECLARE @LegacyPartCode nvarchar(100)=NULL;
DECLARE @LegacyLotNo nvarchar(200)=NULL;
DECLARE @TargetLotNo nvarchar(200)=NULL; -- normally FVNFG|<exact legacy LOT>
DECLARE @Confirm bit=0;                  -- 0=preview, 1=approve

IF @LegacyPartCode IS NULL OR @LegacyLotNo IS NULL OR @TargetLotNo IS NULL
    THROW 65046,N'Set @LegacyPartCode, @LegacyLotNo and @TargetLotNo explicitly.',1;
IF LEN(@TargetLotNo)>120 OR LEFT(@TargetLotNo,6)<>N'FVNFG|'
    THROW 65047,N'TargetLotNo must use FVNFG| prefix and fit the 120-character MES LOT limit.',1;
IF NOT EXISTS
(
    SELECT 1 FROM SyncData.PartMap
    WHERE SiteCode=@SiteCode AND LegacyPartCode=@LegacyPartCode AND Approved=1
)
    THROW 65048,N'Approve the exact PartMap first.',1;

SELECT * FROM SyncData.LotMap
WHERE SiteCode=@SiteCode AND LegacyPartCode=@LegacyPartCode AND LegacyLotNo=@LegacyLotNo;

IF @Confirm=1
BEGIN
    IF NOT EXISTS
    (
        SELECT 1 FROM SyncData.LotMap l
        JOIN SyncData.PartMap p ON p.SiteCode=l.SiteCode
          AND p.LegacyPartCode=l.LegacyPartCode AND p.TargetPartNo=l.TargetPartNo
        WHERE l.SiteCode=@SiteCode AND l.LegacyPartCode=@LegacyPartCode
          AND l.LegacyLotNo=@LegacyLotNo AND l.TargetLotNo=@TargetLotNo
          AND p.Approved=1 AND l.MappingStatus='READY'
    )
        THROW 65049,N'LOT map must be READY and match the approved PartMap and exact target LOT.',1;

    UPDATE SyncData.LotMap
       SET Approved=1,ApprovedBy=ORIGINAL_LOGIN(),ApprovedAtUtc=SYSUTCDATETIME()
    WHERE SiteCode=@SiteCode AND LegacyPartCode=@LegacyPartCode
      AND LegacyLotNo=@LegacyLotNo AND TargetLotNo=@TargetLotNo
      AND MappingStatus='READY';

    IF @@ROWCOUNT<>1 THROW 65050,N'Expected exactly one LotMap row to approve.',1;
END;

SELECT * FROM SyncData.LotMap
WHERE SiteCode=@SiteCode AND LegacyPartCode=@LegacyPartCode AND LegacyLotNo=@LegacyLotNo;
GO
