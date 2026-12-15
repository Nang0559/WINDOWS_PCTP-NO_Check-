/* Rollback 241: component FIFO back to the receipt timestamp (FifoAtUtc). */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61720,N'Rollback 241 chỉ chạy trong FVN_PCTP.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Patch TABLE(Id int IDENTITY(1,1), ProcName nvarchar(200), OldText nvarchar(400), NewText nvarchar(600));
    INSERT @Patch(ProcName,OldText,NewText) VALUES
    (N'MES.usp_FVN_ComponentHU_ListIssueCandidates',
     N'lotFifo.FifoAtUtc,b.LotNo,b.MaterialLotId',
     N'MES.ufn_FVN_ComponentLotFifoDate(b.LotNo,lotFifo.FifoAtUtc),b.LotNo,b.MaterialLotId'),
    (N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',
     N'fifo.FifoAtUtc<@CandidateFifoAtUtc',
     N'MES.ufn_FVN_ComponentLotFifoDate(fifo.LotNo,fifo.FifoAtUtc)<MES.ufn_FVN_ComponentLotFifoDate(@CandidateLotNo,@CandidateFifoAtUtc)'),
    (N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',
     N'fifo.FifoAtUtc=@CandidateFifoAtUtc',
     N'MES.ufn_FVN_ComponentLotFifoDate(fifo.LotNo,fifo.FifoAtUtc)=MES.ufn_FVN_ComponentLotFifoDate(@CandidateLotNo,@CandidateFifoAtUtc)'),
    (N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit',
     N'fifo.FifoAtUtc<@CandidateFifoAtUtc',
     N'MES.ufn_FVN_ComponentLotFifoDate(fifo.LotNo,fifo.FifoAtUtc)<MES.ufn_FVN_ComponentLotFifoDate(@CandidateLotNo,@CandidateFifoAtUtc)'),
    (N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit',
     N'fifo.FifoAtUtc=@CandidateFifoAtUtc',
     N'MES.ufn_FVN_ComponentLotFifoDate(fifo.LotNo,fifo.FifoAtUtc)=MES.ufn_FVN_ComponentLotFifoDate(@CandidateLotNo,@CandidateFifoAtUtc)'),
    (N'MES.usp_FVN_WhVoucher_PostCarton',
     N'fifo.FifoAtUtc < @CandFifo',
     N'MES.ufn_FVN_ComponentLotFifoDate(fifo.LotNo,fifo.FifoAtUtc) < MES.ufn_FVN_ComponentLotFifoDate(@CandLotNo,@CandFifo)'),
    (N'MES.usp_FVN_WhVoucher_PostCarton',
     N'fifo.FifoAtUtc = @CandFifo',
     N'MES.ufn_FVN_ComponentLotFifoDate(fifo.LotNo,fifo.FifoAtUtc) = MES.ufn_FVN_ComponentLotFifoDate(@CandLotNo,@CandFifo)');

    DECLARE @Proc nvarchar(200),@Def nvarchar(max),@Old nvarchar(600),@New nvarchar(600),@Id int,@At int,@Msg nvarchar(2048);
    DECLARE p CURSOR LOCAL STATIC FOR SELECT ProcName FROM @Patch GROUP BY ProcName ORDER BY MIN(Id);
    OPEN p;
    FETCH NEXT FROM p INTO @Proc;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
        IF @Def IS NULL
        BEGIN SET @Msg=CONCAT(N'Không đọc được định nghĩa ',@Proc,N'.'); THROW 61722,@Msg,1; END;
        IF CHARINDEX(N'ufn_FVN_ComponentLotFifoDate',@Def)>0
        BEGIN
            SET @Id=0;
            WHILE 1=1
            BEGIN
                SELECT TOP(1) @Id=Id,@Old=NewText,@New=OldText FROM @Patch WHERE ProcName=@Proc AND Id>@Id ORDER BY Id;
                IF @@ROWCOUNT=0 BREAK;
                IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old,N'')))/DATALENGTH(@Old)<>1
                BEGIN SET @Msg=CONCAT(@Proc,N' không có đúng 1 đoạn "',@Old,N'". Dừng để tránh sửa nhầm.'); THROW 61723,@Msg,1; END;
                SET @Def=REPLACE(@Def,@Old,@New);
            END;
            SET @At=CHARINDEX(N'CREATE',@Def);
            IF @At=0 BEGIN SET @Msg=CONCAT(N'Không tìm thấy CREATE trong ',@Proc,N'.'); THROW 61724,@Msg,1; END;
            SET @Def=STUFF(@Def,@At,6,N'ALTER');
            EXEC sys.sp_executesql @Def;
        END;
        IF CHARINDEX(N'ufn_FVN_ComponentLotFifoDate',OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P')))>0
        BEGIN SET @Msg=CONCAT(N'Post-check thất bại: ',@Proc,N'.'); THROW 61725,@Msg,1; END;
        FETCH NEXT FROM p INTO @Proc;
    END;
    CLOSE p; DEALLOCATE p;

    IF OBJECT_ID(N'MES.ufn_FVN_ComponentLotFifoDate',N'FN') IS NOT NULL DROP FUNCTION MES.ufn_FVN_ComponentLotFifoDate;
    DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='241';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
