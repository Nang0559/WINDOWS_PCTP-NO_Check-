/*
 Migration 242: finished-goods "Cập nhật kho" and MES delivery session use the same FIFO key as TakeLot (239) and the
 scan-time validator: LOT date (6 chars), shift (character 12: 0<1<2<3), LOT key (20 or 13 chars).
 Prerequisites: 202, 239, 240, 241.
 Before: ConfirmStockPlan aged a LOT by SlotLot.ImportDate; session scan / named-LOT gate / FIFO_SP by receipt time (FifoAtUtc).
 Patched in place (exact single-occurrence replacement, all or nothing):
   usp_FVN_Delivery_ConfirmStockPlan    FIFO_EXCEPTION. LOTs with the same key have the same age.
   usp_FVN_Delivery_ScanAndAllocate     allocation order for QR without LOT + 240 gate for QR with LOT
   Usp_Qrcode_Update_Stock2405          FIFO_SP LOT choice (still the oldest LOT that ALONE covers the quantity)
 Not changed: which parts are enforced; slot order INSIDE one LOT (still ImportDate); component FIFO (241); stock data.
 THROW 61730-61735. SQL Server 2016 compatible. Re-runnable. Rollback: Rollback/242_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61730,N'Migration 242 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('202','239','240','241'))<>4
    THROW 61731,N'Phải có migration 202, 239, 240 và 241 trước migration 242.',1;
GO
IF OBJECT_ID(N'MES.ufn_FVN_FgLotFifoKey',N'FN') IS NULL
    EXEC(N'CREATE FUNCTION MES.ufn_FVN_FgLotFifoKey() RETURNS nvarchar(40) AS BEGIN RETURN NULL; END;');
GO
/* Sortable key; same order as migration 239 (LotDate, ShiftRank, LotKey). */
ALTER FUNCTION MES.ufn_FVN_FgLotFifoKey(@LotNo nvarchar(400))
RETURNS nvarchar(40)
AS
BEGIN
    DECLARE @Key nvarchar(20)=CASE WHEN LEN(LTRIM(RTRIM(@LotNo)))>=20 THEN LEFT(LTRIM(RTRIM(@LotNo)),20)
                                   ELSE LEFT(LTRIM(RTRIM(@LotNo)),13) END;
    RETURN LEFT(@Key,6)
         + CASE SUBSTRING(@Key,12,1) WHEN N'0' THEN N'0' WHEN N'1' THEN N'1' WHEN N'2' THEN N'2' WHEN N'3' THEN N'3' ELSE N'9' END
         + @Key;
END;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Patch TABLE(Id int IDENTITY(1,1), ProcName nvarchar(200), OldText nvarchar(400), NewText nvarchar(400));
    INSERT @Patch(ProcName,OldText,NewText) VALUES
    (N'MES.usp_FVN_Delivery_ScanAndAllocate',
     N'ORDER BY l.FifoAtUtc,l.LotNo,b.LocationNo',
     N'ORDER BY MES.ufn_FVN_FgLotFifoKey(l.LotNo),l.LotNo,b.LocationNo'),
    (N'MES.usp_FVN_Delivery_ScanAndAllocate',
     N'DECLARE @FifoChosenAt datetime2(3),',
     N'DECLARE @FifoChosenAt nvarchar(40),'),
    (N'MES.usp_FVN_Delivery_ScanAndAllocate',
     N'SELECT @FifoChosenAt=MAX(l.FifoAtUtc)',
     N'SELECT @FifoChosenAt=MAX(MES.ufn_FVN_FgLotFifoKey(l.LotNo))'),
    (N'MES.usp_FVN_Delivery_ScanAndAllocate',
     N'l2.FifoAtUtc<@FifoChosenAt',
     N'MES.ufn_FVN_FgLotFifoKey(l2.LotNo)<@FifoChosenAt'),
    (N'MES.usp_FVN_Delivery_ScanAndAllocate',
     N'ORDER BY l2.FifoAtUtc,l2.LotNo;',
     N'ORDER BY MES.ufn_FVN_FgLotFifoKey(l2.LotNo),l2.LotNo;'),
    (N'dbo.usp_FVN_Delivery_ConfirmStockPlan',
     N'Age datetime NOT NULL',
     N'Age nvarchar(40) NOT NULL'),
    (N'dbo.usp_FVN_Delivery_ConfirmStockPlan',
     N'MIN(ISNULL(sl.ImportDate,''19000101''))',
     N'MIN(MES.ufn_FVN_FgLotFifoKey(sl.LotNo))'),
    (N'dbo.usp_FVN_Delivery_ConfirmStockPlan',
     N'(s.Age>o.Age OR (s.Age=o.Age AND s.LotNo>o.LotNo))',
     N'(s.Age>o.Age)');

    /* Update_Stock2405: the live text may be the 202 variant, the SQL/Usp_Qrcode_Update_Stock2405.sql variant, or a hand-edited copy.
       Pick the one candidate fragment that occurs EXACTLY once. If none does, skip only this procedure (print a warning and
       the diagnostic hint) instead of aborting the whole migration: the other three procedures are still patched and the
       FIFO_SP LOT choice can be fixed afterwards by deploying SQL/Usp_Qrcode_Update_Stock2405.sql (already contains the key). */
    DECLARE @Live nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.Usp_Qrcode_Update_Stock2405',N'P'));
    DECLARE @Cand TABLE(Id int IDENTITY(1,1),OldText nvarchar(400),NewText nvarchar(400));
    INSERT @Cand(OldText,NewText) VALUES
    (N'CASE WHEN r.FirstReceiptAtUtc IS NULL THEN 1 ELSE 0 END',N'MES.ufn_FVN_FgLotFifoKey(ml.LotNo)'),
    (N'ORDER BY lotFifo.FifoAtUtc ASC,',N'ORDER BY MES.ufn_FVN_FgLotFifoKey(s.LOT) ASC,'),
    (N'lotFifo.FifoAtUtc ASC,',N'MES.ufn_FVN_FgLotFifoKey(s.LOT) ASC,'),
    (N'lotFifo.FifoAtUtc ASC ,',N'MES.ufn_FVN_FgLotFifoKey(s.LOT) ASC ,'),
    (N'lotFifo.FifoAtUtc,',N'MES.ufn_FVN_FgLotFifoKey(s.LOT),');
    DECLARE @CandOld nvarchar(400),@CandNew nvarchar(400);
    IF @Live IS NULL
        PRINT N'CẢNH BÁO 242: không có dbo.Usp_Qrcode_Update_Stock2405; bỏ qua bước này.';
    ELSE IF CHARINDEX(N'ufn_FVN_FgLotFifoKey',@Live)>0
        PRINT N'242: Usp_Qrcode_Update_Stock2405 đã dùng ufn_FVN_FgLotFifoKey; không cần vá.';
    ELSE
    BEGIN
        SELECT TOP(1) @CandOld=OldText,@CandNew=NewText FROM @Cand
        WHERE (DATALENGTH(@Live)-DATALENGTH(REPLACE(@Live,OldText,N'')))/DATALENGTH(OldText)=1
        ORDER BY Id;
        IF @CandOld IS NOT NULL
            INSERT @Patch(ProcName,OldText,NewText) VALUES(N'dbo.Usp_Qrcode_Update_Stock2405',@CandOld,@CandNew);
        ELSE
            PRINT N'CẢNH BÁO 242: KHÔNG vá Usp_Qrcode_Update_Stock2405 (không có đoạn FIFO nào xuất hiện đúng 1 lần). '
                + N'Chạy SQL/FVN_PCTP/05_MES/Diagnostics/242_Diagnose_Update_Stock2405.sql rồi deploy SQL/Usp_Qrcode_Update_Stock2405.sql.';
    END;

    DECLARE @Proc nvarchar(200),@Def nvarchar(max),@Old nvarchar(400),@New nvarchar(400),@Id int,@At int,@Msg nvarchar(2048);
    DECLARE p CURSOR LOCAL STATIC FOR SELECT ProcName FROM @Patch GROUP BY ProcName ORDER BY MIN(Id);
    OPEN p;
    FETCH NEXT FROM p INTO @Proc;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
        IF @Def IS NULL
        BEGIN SET @Msg=CONCAT(N'Không đọc được định nghĩa ',@Proc,N'.'); THROW 61732,@Msg,1; END;
        IF CHARINDEX(N'ufn_FVN_FgLotFifoKey',@Def)=0
        BEGIN
            SET @Id=0;
            WHILE 1=1
            BEGIN
                SELECT TOP(1) @Id=Id,@Old=OldText,@New=NewText FROM @Patch WHERE ProcName=@Proc AND Id>@Id ORDER BY Id;
                IF @@ROWCOUNT=0 BREAK;
                IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old,N'')))/DATALENGTH(@Old)<>1
                BEGIN SET @Msg=CONCAT(@Proc,N' không có đúng 1 đoạn "',@Old,N'". Dừng để tránh sửa nhầm.'); THROW 61733,@Msg,1; END;
                SET @Def=REPLACE(@Def,@Old,@New);
            END;
            SET @At=CHARINDEX(N'CREATE',@Def);
            IF @At>0 AND SUBSTRING(@Def,@At,40) LIKE N'CREATE%PROC%' SET @Def=STUFF(@Def,@At,6,N'ALTER');
            ELSE BEGIN SET @Msg=CONCAT(N'Không chuyển được ',@Proc,N' sang ALTER.'); THROW 61734,@Msg,1; END;
            EXEC sys.sp_executesql @Def;
        END;
        IF CHARINDEX(N'ufn_FVN_FgLotFifoKey',OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P')))=0
        BEGIN SET @Msg=CONCAT(N'Post-check thất bại: ',@Proc,N'.'); THROW 61735,@Msg,1; END;
        FETCH NEXT FROM p INTO @Proc;
    END;
    CLOSE p; DEALLOCATE p;

    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='242')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('242',N'Finished-goods FIFO key = LOT date/shift in confirm stock, update stock and session scan');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='242';
GO
