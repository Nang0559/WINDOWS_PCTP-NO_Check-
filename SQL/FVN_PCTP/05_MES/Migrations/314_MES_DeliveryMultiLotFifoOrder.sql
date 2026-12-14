/*
 Migration 314 - WP5: enforce PO_PART fields and reserve sealed multi-LOT HU contents in canonical FG FIFO order.
 Prerequisites: 312 (multi-LOT HU delivery scan), 313 (FG-only ALLOW_FG guards), 311 (FG LOT FIFO key).
 SQL Server 2016 RTM compatible; no CREATE OR ALTER.
 Safety:
   - Does not change quantities, stock, allocations, claims, feature flags, or Phase 1 state.
   - Adds a fail-closed SQL guard: multi-LOT HU scans require Pairing=PO_PART with ParsedPartNo and ParsedOrderNo.
   - Changes the deterministic order in which the existing HU LOT quantities are reserved.
   - Each LOT keeps its own exact PackedQty; no quantity is moved between LOTs.
   - Exact original and applied definitions of both procedures are backed up; rollback refuses to overwrite later edits.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 63100,N'Migration 314 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='312')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='313')
 THROW 63101,N'Cần migration 312 và 313 trước 314.',1;
IF OBJECT_ID(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_Delivery_FgCombinePicks',N'P') IS NULL
 OR OBJECT_ID(N'MES.ufn_FVN_FgLotFifoKey',N'FN') IS NULL
 THROW 63102,N'Thiếu thủ tục quét HU nhiều LOT hoặc hàm khóa FIFO FG.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='314')
 THROW 63103,N'Migration 314 đã được ghi nhận; không chạy lại.',1;
BEGIN TRY
 BEGIN TRANSACTION;

 IF OBJECT_ID(N'MES.FVN_DeliveryMultiLotFifoBackup',N'U') IS NOT NULL
    THROW 63104,N'Bảng backup 314 đã tồn tại; cần rà soát thủ công.',1;

 DECLARE @Definition nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'P')),
         @PickDefinition nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_FgCombinePicks',N'P'));
 DECLARE @OriginalDefinition nvarchar(max)=@Definition,
         @OriginalPickDefinition nvarchar(max)=@PickDefinition;
 DECLARE @PairGuardAnchor nvarchar(200)=N'SET NOCOUNT ON; SET XACT_ABORT ON;',
         @PairGuardReplacement nvarchar(1000)=N'SET NOCOUNT ON; SET XACT_ABORT ON;
    IF UPPER(LTRIM(RTRIM(ISNULL(@Pairing,''''))))<>''PO_PART''
        THROW 62524,N''HU nhiều LOT chỉ hỗ trợ Pairing=PO_PART; Pairing=LOT phải tách HU riêng từng LOT.'',1;
    IF NULLIF(LTRIM(RTRIM(@ParsedPartNo)),N'''') IS NULL OR NULLIF(LTRIM(RTRIM(@ParsedOrderNo)),N'''') IS NULL
        THROW 62525,N''Tem khách PO_PART phải cung cấp PartNo và OrderNo.'',1;',
         @Anchor nvarchar(500)=N'DECLARE lotc CURSOR LOCAL FAST_FORWARD FOR SELECT MaterialLotId,PackedQty FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@Hu ORDER BY MaterialLotId;',
         @Replacement nvarchar(1000)=N'DECLARE lotc CURSOR LOCAL FAST_FORWARD FOR
                SELECT c.MaterialLotId,c.PackedQty
                FROM MES.FVN_HandlingUnitContent c
                INNER JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
                WHERE c.HandlingUnitId=@Hu
                ORDER BY MES.ufn_FVN_FgLotFifoKey(ml.LotNo),ml.LotNo,c.MaterialLotId;',
         @PickAnchor nvarchar(500)=N'DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT l.LineId,l.MaterialLotId,l.FreeQty FROM #Lot l JOIN #Target t ON t.LineId=l.LineId
        WHERE l.FreeQty>0 AND l.MaterialLotId>0 ORDER BY l.LineId,l.LotNo;',
         @PickReplacement nvarchar(1000)=N'DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT l.LineId,l.MaterialLotId,l.FreeQty FROM #Lot l JOIN #Target t ON t.LineId=l.LineId
        WHERE l.FreeQty>0 AND l.MaterialLotId>0
        ORDER BY l.LineId,MES.ufn_FVN_FgLotFifoKey(l.LotNo),l.LotNo,l.MaterialLotId;';
 IF @Definition IS NULL OR @PickDefinition IS NULL THROW 63105,N'Không đọc được định nghĩa thủ tục quét HU nhiều LOT hoặc kế hoạch chọn thùng.',1;
 IF CHARINDEX(N'/* 314 */',@Definition)>0 OR CHARINDEX(N'/* 314 */',@PickDefinition)>0
    THROW 63106,N'Một trong hai thủ tục WP5 đã được vá 314.',1;
 IF (DATALENGTH(@Definition)-DATALENGTH(REPLACE(@Definition,@PairGuardAnchor,N'')))/DATALENGTH(@PairGuardAnchor)<>1
    THROW 63107,N'Không tìm thấy đúng một điểm neo Pairing guard trong thủ tục quét HU nhiều LOT.',1;
 IF (DATALENGTH(@Definition)-DATALENGTH(REPLACE(@Definition,@Anchor,N'')))/DATALENGTH(@Anchor)<>1
    THROW 63111,N'Không tìm thấy đúng một điểm neo LOT cursor trong thủ tục quét HU nhiều LOT.',1;
 IF (DATALENGTH(@PickDefinition)-DATALENGTH(REPLACE(@PickDefinition,@PickAnchor,N'')))/DATALENGTH(@PickAnchor)<>1
    THROW 63112,N'Không tìm thấy đúng một điểm neo FIFO cursor trong kế hoạch chọn thùng.',1;
 SET @Definition=REPLACE(@Definition,@PairGuardAnchor,@PairGuardReplacement);

 SET @PickDefinition=REPLACE(@PickDefinition,@PickAnchor,@PickReplacement+N' /* 314 */');
 IF CHARINDEX(N'/* 314 */',@PickDefinition)=0 THROW 63113,N'Không chèn được thứ tự FIFO vào kế hoạch chọn thùng.',1;

 CREATE TABLE MES.FVN_DeliveryMultiLotFifoBackup
 (
   ObjectName sysname NOT NULL CONSTRAINT PK_FVN_DeliveryMultiLotFifoBackup PRIMARY KEY,
   Definition nvarchar(max) NOT NULL,
   AppliedDefinition nvarchar(max) NULL,
   CapturedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DeliveryMultiLotFifoBackup_At DEFAULT SYSUTCDATETIME()
 );
 INSERT MES.FVN_DeliveryMultiLotFifoBackup(ObjectName,Definition)
 VALUES(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',@OriginalDefinition),
       (N'MES.usp_FVN_Delivery_FgCombinePicks',@OriginalPickDefinition);

 SET @Definition=REPLACE(@Definition,@Anchor,@Replacement+N' /* 314 */');
 IF CHARINDEX(N'/* 314 */',@Definition)=0 THROW 63108,N'Không chèn được thứ tự FIFO vào thủ tục quét HU nhiều LOT.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@Definition)>0
    SET @Definition=STUFF(@Definition,CHARINDEX(N'CREATE PROCEDURE',@Definition),6,N'ALTER');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@Definition)=0
    THROW 63109,N'Không xác định được CREATE/ALTER PROCEDURE để vá.',1;
 EXEC sys.sp_executesql @Definition;
 IF CHARINDEX(N'CREATE PROCEDURE',@PickDefinition)>0
    SET @PickDefinition=STUFF(@PickDefinition,CHARINDEX(N'CREATE PROCEDURE',@PickDefinition),6,N'ALTER');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@PickDefinition)=0
    THROW 63114,N'Không xác định được CREATE/ALTER PROCEDURE của kế hoạch chọn thùng.',1;
 EXEC sys.sp_executesql @PickDefinition;
 UPDATE MES.FVN_DeliveryMultiLotFifoBackup
    SET AppliedDefinition=CASE ObjectName
        WHEN N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit' THEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'P'))
        WHEN N'MES.usp_FVN_Delivery_FgCombinePicks' THEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_FgCombinePicks',N'P')) END;
 IF (SELECT COUNT(*) FROM MES.FVN_DeliveryMultiLotFifoBackup WHERE AppliedDefinition IS NOT NULL)<>2
    THROW 63110,N'Không lưu được định nghĩa đã áp dụng của cả hai thủ tục WP5.',1;

 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('314',N'WP5 delivery: reserve multi-LOT HU contents in canonical FG FIFO order');
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration WHERE MigrationVersion='314';
SELECT ObjectName,LEN(Definition) AS BackupDefinitionLength
FROM MES.FVN_DeliveryMultiLotFifoBackup;
GO
