/*
 Migration 172: bound layout-aware delivery LOT scan keys.
 SQL Server 2016 RTM / compatibility level 130.

 Keeps the migration-166 compatibility contract:
   - GENERATED LOT may be scanned by a complete leading segment key (including GEAR),
     or by the full LOT.
   - A printed carton/pallet label may append exactly Counter(4)+Quantity(4), digits only.
   - EXTERNAL LOT is opaque and must match exactly, including exact stored length.

 Rejects arbitrary trailing characters, partial segments, and malformed stored GENERATED LOTs.
 Does not change QR parsing, FIFO order, reservations, Handling Unit claims, or existing LOT data.
 Requires migrations 169, 170 and 171.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

IF DB_NAME()<>N'FVN_PCTP'
    THROW 58540,N'Migration 172 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58541,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='169')
    THROW 58542,N'Phải có migration 169 trước migration 172.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='166')
    THROW 58554,N'Phải có migration 166 (bộ lọc LOT theo layout) trước migration 172.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='170')
    THROW 58543,N'Phải chạy migration 170 trước migration 172.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='171')
    THROW 58544,N'Phải chạy migration 171 trước migration 172.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='172')
    THROW 58545,N'Migration 172 đã được ghi nhận. Không chạy lại.',1;
IF OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P') IS NULL
    THROW 58546,N'Thiếu MES.usp_FVN_Delivery_ScanAndAllocate.',1;
IF OBJECT_ID(N'MES.FVN_LotNoLayoutSegment',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_LotNoLayout',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NULL
    THROW 58547,N'Thiếu bảng LOT layout hoặc MaterialLot.',1;
GO

DECLARE
    @Definition nvarchar(max),
    @ExactNeedle nvarchar(100)=N'OR l.LotNo=@ParsedLotNo',
    @LayoutNeedle nvarchar(100)=N'AND mlKey.LotLayoutId IS NOT NULL',
    @LengthNeedle nvarchar(100)=N'LEN(@ParsedLotNo)',
    @ExactReplacement nvarchar(max),
    @LayoutReplacement nvarchar(max),
    @ExactCount int,
    @LayoutCount int,
    @LengthCount int;

SET @Definition=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P'));
IF @Definition IS NULL
    THROW 58548,N'Không đọc được định nghĩa Delivery_ScanAndAllocate.',1;

IF CHARINDEX(N'ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,@ParsedLotNo)',@Definition)=0
    THROW 58549,N'Delivery scan chưa có bộ lọc LOT theo layout của migration 166. Không tự động ghi đè procedure khác phiên bản.',1;

SET @ExactCount=(DATALENGTH(@Definition)-DATALENGTH(REPLACE(@Definition,@ExactNeedle,N'')))/DATALENGTH(@ExactNeedle);
SET @LayoutCount=(DATALENGTH(@Definition)-DATALENGTH(REPLACE(@Definition,@LayoutNeedle,N'')))/DATALENGTH(@LayoutNeedle);
SET @LengthCount=(DATALENGTH(@Definition)-DATALENGTH(REPLACE(@Definition,@LengthNeedle,N'')))/DATALENGTH(@LengthNeedle);

IF @ExactCount<>1 OR @LayoutCount<>1 OR @LengthCount<>3
    THROW 58550,N'Không khớp chính xác các anchor của migration 166 (direct match / layout / 3 vị trí LEN). Dừng để tránh sửa nhầm procedure.',1;

/* EXTERNAL is opaque: exact value AND exact nvarchar length. Generated LOTs are checked by segments below. */
SET @ExactReplacement=N'OR
                (
                    DATALENGTH(l.LotNo)=DATALENGTH(@ParsedLotNo)
                    AND l.LotNo=@ParsedLotNo
                    AND EXISTS
                    (
                        SELECT 1
                        FROM MES.FVN_MaterialLot mlExact
                        INNER JOIN MES.FVN_LotNoLayout layoutExact
                            ON layoutExact.LayoutId=mlExact.LotLayoutId
                        WHERE mlExact.MaterialLotId=l.MaterialLotId
                          AND layoutExact.LayoutMode=''EXTERNAL''
                    )
                )';
SET @Definition=REPLACE(@Definition,@ExactNeedle,@ExactReplacement);

/* GENERATED:
   - stored LOT must equal the layout's complete width;
   - scanned value may be a complete segment prefix (legacy 13/20 key behavior);
   - or full LOT + exactly 8 numeric label suffix characters.
   Existing GEAR-presence and segment-boundary checks remain in force. */
SET @LayoutReplacement=N'AND mlKey.LotLayoutId IS NOT NULL
                     AND EXISTS
                     (
                         SELECT 1
                         FROM MES.FVN_LotNoLayout layoutKey
                         WHERE layoutKey.LayoutId=mlKey.LotLayoutId
                           AND layoutKey.LayoutMode=''GENERATED''
                     )
                     AND DATALENGTH(l.LotNo)/2 =
                     (
                         SELECT SUM(CONVERT(int,sExpected.SegmentLength))
                         FROM MES.FVN_LotNoLayoutSegment sExpected
                         WHERE sExpected.LayoutId=mlKey.LotLayoutId
                     )
                     AND
                     (
                         DATALENGTH(@ParsedLotNo)/2 <=
                         (
                             SELECT SUM(CONVERT(int,sExpected.SegmentLength))
                             FROM MES.FVN_LotNoLayoutSegment sExpected
                             WHERE sExpected.LayoutId=mlKey.LotLayoutId
                         )
                         OR
                         (
                             DATALENGTH(@ParsedLotNo)/2 =
                             (
                                 SELECT SUM(CONVERT(int,sExpected.SegmentLength))
                                 FROM MES.FVN_LotNoLayoutSegment sExpected
                                 WHERE sExpected.LayoutId=mlKey.LotLayoutId
                             ) + 8
                             AND SUBSTRING
                             (
                                 @ParsedLotNo,
                                 (
                                     SELECT SUM(CONVERT(int,sExpected.SegmentLength))
                                     FROM MES.FVN_LotNoLayoutSegment sExpected
                                     WHERE sExpected.LayoutId=mlKey.LotLayoutId
                                 ) + 1,
                                 8
                             ) NOT LIKE N''%[^0-9]%''
                         )
                     )';
SET @Definition=REPLACE(@Definition,@LayoutNeedle,@LayoutReplacement);

/* LEN ignores trailing spaces. Use the actual nvarchar character count for all prefix boundaries. */
SET @Definition=REPLACE(@Definition,@LengthNeedle,N'(DATALENGTH(@ParsedLotNo)/2)');

IF CHARINDEX(N'OR l.LotNo=@ParsedLotNo',@Definition)>0
   OR CHARINDEX(N'LEN(@ParsedLotNo)',@Definition)>0
   OR CHARINDEX(N'layoutExact.LayoutMode=''EXTERNAL''',@Definition)=0
   OR CHARINDEX(N'DATALENGTH(l.LotNo)=DATALENGTH(@ParsedLotNo)',@Definition)=0
   OR CHARINDEX(N'layoutKey.LayoutMode=''GENERATED''',@Definition)=0
   OR CHARINDEX(N'DATALENGTH(@ParsedLotNo)/2',@Definition)=0
   OR CHARINDEX(N'NOT LIKE N''%[^0-9]%''',@Definition)=0
    THROW 58551,N'Không dựng được bộ lọc LOT có giới hạn độ dài/suffix mong đợi.',1;

IF CHARINDEX(N'CREATE PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',@Definition)>0
    SET @Definition=REPLACE(@Definition,
        N'CREATE PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',
        N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate');
IF CHARINDEX(N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',@Definition)=0
    THROW 58552,N'Không chuẩn hóa được header ALTER PROCEDURE.',1;

BEGIN TRY
    BEGIN TRANSACTION;

    EXEC sys.sp_executesql @Definition;

    SET @Definition=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P'));
    IF @Definition IS NULL
       OR CHARINDEX(N'layoutExact.LayoutMode=''EXTERNAL''',@Definition)=0
       OR CHARINDEX(N'layoutKey.LayoutMode=''GENERATED''',@Definition)=0
       OR CHARINDEX(N'DATALENGTH(l.LotNo)/2',@Definition)=0
       OR CHARINDEX(N'DATALENGTH(@ParsedLotNo)/2',@Definition)=0
       OR CHARINDEX(N'NOT LIKE N''%[^0-9]%''',@Definition)=0
       OR CHARINDEX(N'LEN(@ParsedLotNo)',@Definition)>0
        THROW 58553,N'Post-check migration 172 thất bại; không ghi ledger.',1;

    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('172',N'Bound dynamic delivery LOT scan key: exact EXTERNAL, complete GENERATED segment prefixes, exact numeric label suffix');

    COMMIT TRANSACTION;

    SELECT MigrationVersion,MigrationName
    FROM MES.FVN_SchemaMigration
    WHERE MigrationVersion='172';
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
