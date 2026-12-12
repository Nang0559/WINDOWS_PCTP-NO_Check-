/*
 Migration 241: component (PART / WIP) FIFO uses the same key as finished-goods delivery (239): the DATE IN THE LOT CODE.
 Prerequisites: 237, 240.
 Before: components were ordered / checked by FifoAtUtc (first receipt into stock), finished goods by the LOT date.
 After : key = (LOT date, LotNo, MaterialLotId).
         LOT date = first 6 characters yyMMdd of the LOT (component LOT = yyMMdd + SupplierId5 + ItemId5, migration 221).
         A LOT that does not start with a valid yyMMdd falls back to the receipt date (FifoAtUtc + 7h, Vietnam).
         No shift rank: character 12 of a component LOT belongs to ItemId5, not to a shift.
 Patched in place (exact single-occurrence text replacement, all or nothing):
   usp_FVN_ComponentHU_ListIssueCandidates      order of cartons (so also the automatic LOT combine and manual FVNG combine)
   usp_FVN_ComponentIssue_PostHandlingUnit      PART -> WIP guard (58618)
   usp_FVN_ProductionMaterial_ConsumeHandlingUnit   WIP consumption guard (58638)
   usp_FVN_WhVoucher_PostCarton                 direct warehouse issue guard (61165)
 Not changed: WHETHER FIFO is enforced (236/237 rules), finished-goods delivery, vw_FVN_InventoryLotBalance, stock data.
 THROW 61720-61726. SQL Server 2016 compatible. Re-runnable. Rollback: Rollback/241_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61720,N'Migration 241 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='237')
   OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='240')
    THROW 61721,N'Phải có migration 237 và 240 trước migration 241.',1;
GO
IF OBJECT_ID(N'MES.ufn_FVN_ComponentLotFifoDate',N'FN') IS NULL
    EXEC(N'CREATE FUNCTION MES.ufn_FVN_ComponentLotFifoDate() RETURNS date AS BEGIN RETURN NULL; END;');
GO
ALTER FUNCTION MES.ufn_FVN_ComponentLotFifoDate(@LotNo nvarchar(120), @FifoAtUtc datetime2(3))
RETURNS date
AS
BEGIN
    RETURN COALESCE(
        CASE WHEN LEFT(@LotNo,6) LIKE N'[0-9][0-9][0-9][0-9][0-9][0-9]' THEN TRY_CONVERT(date,LEFT(@LotNo,6),12) END,
        CONVERT(date,DATEADD(HOUR,7,@FifoAtUtc)));
END;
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

    DECLARE @Proc nvarchar(200),@Def nvarchar(max),@Old nvarchar(400),@New nvarchar(600),@Id int,@At int,@Msg nvarchar(2048);
    DECLARE p CURSOR LOCAL STATIC FOR SELECT ProcName FROM @Patch GROUP BY ProcName ORDER BY MIN(Id);
    OPEN p;
    FETCH NEXT FROM p INTO @Proc;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
        IF @Def IS NULL
        BEGIN SET @Msg=CONCAT(N'Không đọc được định nghĩa ',@Proc,N'.'); THROW 61722,@Msg,1; END;
        IF CHARINDEX(N'ufn_FVN_ComponentLotFifoDate',@Def)=0
        BEGIN
            SET @Id=0;
            WHILE 1=1
            BEGIN
                SELECT TOP(1) @Id=Id,@Old=OldText,@New=NewText FROM @Patch WHERE ProcName=@Proc AND Id>@Id ORDER BY Id;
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
        IF CHARINDEX(N'ufn_FVN_ComponentLotFifoDate',OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P')))=0
        BEGIN SET @Msg=CONCAT(N'Post-check thất bại: ',@Proc,N'.'); THROW 61725,@Msg,1; END;
        FETCH NEXT FROM p INTO @Proc;
    END;
    CLOSE p; DEALLOCATE p;

    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='241')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('241',N'Component FIFO key = LOT date (same as finished-goods delivery)');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='241';
GO
