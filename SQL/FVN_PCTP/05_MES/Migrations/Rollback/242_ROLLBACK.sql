/* Rollback 242: back to ImportDate (confirm stock) and FifoAtUtc (session scan, FIFO_SP). Roll back the application first. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61730,N'Rollback 242 chỉ chạy trong FVN_PCTP.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Patch TABLE(Id int IDENTITY(1,1), ProcName nvarchar(200), OldText nvarchar(400), NewText nvarchar(400));
    INSERT @Patch(ProcName,OldText,NewText) VALUES
    (N'MES.usp_FVN_Delivery_ScanAndAllocate',
     N'ORDER BY MES.ufn_FVN_FgLotFifoKey(l.LotNo),l.LotNo,b.LocationNo',
     N'ORDER BY l.FifoAtUtc,l.LotNo,b.LocationNo'),
    (N'MES.usp_FVN_Delivery_ScanAndAllocate',
     N'DECLARE @FifoChosenAt nvarchar(40),',
     N'DECLARE @FifoChosenAt datetime2(3),'),
    (N'MES.usp_FVN_Delivery_ScanAndAllocate',
     N'SELECT @FifoChosenAt=MAX(MES.ufn_FVN_FgLotFifoKey(l.LotNo))',
     N'SELECT @FifoChosenAt=MAX(l.FifoAtUtc)'),
    (N'MES.usp_FVN_Delivery_ScanAndAllocate',
     N'MES.ufn_FVN_FgLotFifoKey(l2.LotNo)<@FifoChosenAt',
     N'l2.FifoAtUtc<@FifoChosenAt'),
    (N'MES.usp_FVN_Delivery_ScanAndAllocate',
     N'ORDER BY MES.ufn_FVN_FgLotFifoKey(l2.LotNo),l2.LotNo;',
     N'ORDER BY l2.FifoAtUtc,l2.LotNo;'),
    (N'dbo.usp_FVN_Delivery_ConfirmStockPlan',
     N'Age nvarchar(40) NOT NULL',
     N'Age datetime NOT NULL'),
    (N'dbo.usp_FVN_Delivery_ConfirmStockPlan',
     N'MIN(MES.ufn_FVN_FgLotFifoKey(sl.LotNo))',
     N'MIN(ISNULL(sl.ImportDate,''19000101''))'),
    (N'dbo.usp_FVN_Delivery_ConfirmStockPlan',
     N'(s.Age>o.Age)',
     N'(s.Age>o.Age OR (s.Age=o.Age AND s.LotNo>o.LotNo))');

    /* Update_Stock2405 has two published variants (migration 202 / SQL/Usp_Qrcode_Update_Stock2405.sql). */
    IF CHARINDEX(N'MES.ufn_FVN_FgLotFifoKey(ml.LotNo)',OBJECT_DEFINITION(OBJECT_ID(N'dbo.Usp_Qrcode_Update_Stock2405',N'P')))>0
        INSERT @Patch(ProcName,OldText,NewText) VALUES
    (N'dbo.Usp_Qrcode_Update_Stock2405',
     N'MES.ufn_FVN_FgLotFifoKey(ml.LotNo)',
     N'CASE WHEN r.FirstReceiptAtUtc IS NULL THEN 1 ELSE 0 END');
    ELSE
        INSERT @Patch(ProcName,OldText,NewText) VALUES
    (N'dbo.Usp_Qrcode_Update_Stock2405',
     N'MES.ufn_FVN_FgLotFifoKey(s.LOT) ASC,',
     N'lotFifo.FifoAtUtc ASC,');

    DECLARE @Proc nvarchar(200),@Def nvarchar(max),@Old nvarchar(400),@New nvarchar(400),@Id int,@At int,@Msg nvarchar(2048);
    DECLARE p CURSOR LOCAL STATIC FOR SELECT ProcName FROM @Patch GROUP BY ProcName ORDER BY MIN(Id);
    OPEN p;
    FETCH NEXT FROM p INTO @Proc;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
        IF @Def IS NULL
        BEGIN SET @Msg=CONCAT(N'Không đọc được định nghĩa ',@Proc,N'.'); THROW 61732,@Msg,1; END;
        IF CHARINDEX(N'ufn_FVN_FgLotFifoKey',@Def)>0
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
        IF CHARINDEX(N'ufn_FVN_FgLotFifoKey',OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P')))>0
        BEGIN SET @Msg=CONCAT(N'Post-check thất bại: ',@Proc,N'.'); THROW 61735,@Msg,1; END;
        FETCH NEXT FROM p INTO @Proc;
    END;
    CLOSE p; DEALLOCATE p;

    IF OBJECT_ID(N'MES.ufn_FVN_FgLotFifoKey',N'FN') IS NOT NULL DROP FUNCTION MES.ufn_FVN_FgLotFifoKey;
    DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='242';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
