/*
 Migration 367: SQL Post chặn "lấy thùng nguyên để bù" trong chứng từ MERGE của kế hoạch LOT.
 Sau SPLIT, phần lấy là thùng lẻ độc lập nên guard cũ (SUM theo HU nguồn >= quy cách) không thấy nguồn gốc.
 Guard mới: MERGE có khóa LOTPLAN-<id>-MERGE-* mà hai HU nguồn cùng LOT, một HU là đầu ra của SPLIT LOTPLAN-<id>-SPLIT-*
 từ HU nguồn có số LOT đó >= quy cách => THROW 63966. Khác LOT, hoặc nguồn không do tách thùng nguyên, không bị ảnh hưởng.
 Vá có neo OBJECT_DEFINITION; không khớp thì dừng và không sửa gì. Cần 365 và 366. Chạy thử DB57 trước khi promote.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64700,N'Migration 367 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='367') RETURN;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='365')
   OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='366')
    THROW 64701,N'Cần chạy migrations 365 và 366 trước.',1;
BEGIN TRANSACTION;
DECLARE @d nvarchar(max), @a nvarchar(max), @b int, @h int;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post'));
IF @d IS NULL THROW 64702,N'Thiếu MES.usp_FVN_HandlingUnitOperation_Post.',1;
IF CHARINDEX(N'/*367-BEGIN*/',@d)>0 THROW 64703,N'Guard 367 đã có trong usp_FVN_HandlingUnitOperation_Post.',1;
SET @a=N'THROW 63965,N''Cùng LOT chỉ được gộp các thùng lẻ.'',1;';
SET @b=CHARINDEX(@a,@d);
IF @b=0 THROW 64704,N'Không khớp guard 63965 (migration 365) trong usp_FVN_HandlingUnitOperation_Post.',1;
IF CHARINDEX(N'DECLARE @Pack362',@d)=0 OR CHARINDEX(N'DECLARE @Pack362',@d)>@b THROW 64705,N'Không tìm thấy @Pack362 trước guard 63965.',1;
SET @d=STUFF(@d,@b+LEN(@a),0,N'
    /*367-BEGIN*/
    IF EXISTS(SELECT 1
              FROM MES.FVN_HandlingUnitOperation mo
              JOIN MES.FVN_HandlingUnitOperationLine s ON s.OperationId=mo.OperationId AND s.LineRole=''SOURCE''
              WHERE mo.OperationId=@OperationId AND mo.OperationType=''MERGE''
                AND mo.IdempotencyKey LIKE N''LOTPLAN-%-MERGE-%''
                AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine x
                           WHERE x.OperationId=s.OperationId AND x.LineRole=''SOURCE'' AND x.MaterialLotId=s.MaterialLotId AND x.HandlingUnitId<>s.HandlingUnitId)
                AND EXISTS(SELECT 1
                           FROM MES.FVN_HandlingUnitOperationLine so
                           JOIN MES.FVN_HandlingUnitOperation sp ON sp.OperationId=so.OperationId AND sp.OperationType=''SPLIT'' AND sp.OperationStatus=''POSTED''
                                AND sp.IdempotencyKey LIKE LEFT(mo.IdempotencyKey,CHARINDEX(N''-MERGE-'',mo.IdempotencyKey))+N''SPLIT-%''
                           JOIN MES.FVN_HandlingUnitOperationLine src ON src.OperationId=sp.OperationId AND src.LineRole=''SOURCE'' AND src.MaterialLotId=s.MaterialLotId
                           WHERE so.LineRole=''OUTPUT'' AND so.HandlingUnitId=s.HandlingUnitId AND so.MaterialLotId=s.MaterialLotId
                             AND src.Quantity>=@Pack362))
        THROW 63966,N''Cùng LOT không được lấy thùng nguyên để bù; chọn thùng lẻ khác của LOT này hoặc lấy phần thiếu từ LOT khác.'',1;
    /*367-END*/');
SET @h=PATINDEX(N'%CREATE%PROC%',LEFT(@d,400));
IF @h>0 SET @d=STUFF(@d,@h,6,N'ALTER');
EXEC sys.sp_executesql @d;
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('367',N'SQL Post guard: no whole-carton top-up for same-LOT merge in LOT plan');
COMMIT TRANSACTION;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='367';
GO
