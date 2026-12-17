/*
  035 - Explicitly approve ONE reviewed legacy-part -> IFS PartNo mapping.
  Edit all three input values. @Confirm=0 is preview; set to 1 only after review.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 65035,N'Run only in FVN_PCTP.',1;

DECLARE @SiteCode nvarchar(30)=N'VN2W';
DECLARE @LegacyPartCode nvarchar(100)=NULL; -- exact Bravo PART / B20Item.Code
DECLARE @TargetPartNo nvarchar(100)=NULL;    -- exact IFS PartNo confirmed by business
DECLARE @Confirm bit=0;                      -- 0=preview, 1=approve

IF @LegacyPartCode IS NULL OR @TargetPartNo IS NULL
    THROW 65036,N'Set @LegacyPartCode and @TargetPartNo explicitly.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_IfsInventoryPart WHERE SiteCode=@SiteCode AND PartNo=@TargetPartNo)
    THROW 65037,N'Target PartNo is not present in MES.FVN_IfsInventoryPart for this Site.',1;

SELECT * FROM SyncData.PartMap
WHERE SiteCode=@SiteCode AND LegacyPartCode=@LegacyPartCode;

IF @Confirm=1
BEGIN
    IF NOT EXISTS
    (
        SELECT 1 FROM SyncData.PartMap
        WHERE SiteCode=@SiteCode AND LegacyPartCode=@LegacyPartCode
          AND TargetPartNo=@TargetPartNo
    )
        THROW 65038,N'PartMap row does not exactly match the approved source/target pair. Edit mapping explicitly before approval.',1;

    UPDATE SyncData.PartMap
       SET Approved=1,ApprovedBy=ORIGINAL_LOGIN(),ApprovedAtUtc=SYSUTCDATETIME(),
           Note=CONCAT(COALESCE(Note,N''),N' | Approved explicitly by ',ORIGINAL_LOGIN(),N' at ',CONVERT(nvarchar(30),SYSUTCDATETIME(),126))
    WHERE SiteCode=@SiteCode AND LegacyPartCode=@LegacyPartCode AND TargetPartNo=@TargetPartNo;

    IF @@ROWCOUNT<>1 THROW 65039,N'Expected exactly one PartMap row to approve.',1;
END;

SELECT * FROM SyncData.PartMap
WHERE SiteCode=@SiteCode AND LegacyPartCode=@LegacyPartCode;
GO
