/*
 Migration 307 (WP1a): make the single-LOT HU readers safe BEFORE the Phase 1 "one LOT per HU" rule is ever relaxed.
 Problem: six procedures pick the LOT and quantity of an HU with a scalar assignment
     SELECT @HuId=h.HandlingUnitId,@LotId=c.MaterialLotId,...,@PackedQty=c.PackedQty FROM HandlingUnit h JOIN HandlingUnitContent c ...
 On an HU with two content rows (multi-LOT) SQL Server keeps the LAST row silently, so only one LOT would be issued / consumed / received.
 Fix (fail closed, behaviour unchanged while every HU has one LOT): right after the "IF @HuId IS NULL THROW <code>" check add
     IF (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HuId)>1 THROW 60710,...
 Additionally the WIP-attribution sum in usp_FVN_HandlingUnit_WipOpeningBalance joins HandlingUnitContent once per content row,
 which would double the sum on a multi-LOT HU; the join is replaced by a DISTINCT HU list (same result for one-LOT HUs).
 Method: the live definition (OBJECT_DEFINITION) is read, changed in memory and re-issued with ALTER, as migration 192 does,
 because 192 already rewrote usp_FVN_ProductionMaterial_ConsumeHandlingUnit from its live text. Each change is verified:
 the anchor must occur exactly once, ANSI_NULLS / QUOTED_IDENTIFIER must be ON, and the guard must be present afterwards.
 Anything unexpected aborts and rolls back the whole migration. Re-running is blocked by the ledger row.
 Per-LOT posting for these procedures (the real multi-LOT support) is WP2; until then a multi-LOT HU is rejected, never mis-posted.
 SQL Server 2016, no CREATE OR ALTER. Not executed on SQL Server by the author.
 After applying run Diagnostics/307_POSTCHECK_READONLY.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60700,N'Migration 307 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300') THROW 60701,N'Cần migration 300.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='307') THROW 60702,N'Migration 307 đã được ghi nhận.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @T TABLE(Ord int IDENTITY(1,1) NOT NULL,ProcName nvarchar(200) NOT NULL,ThrowCode varchar(8) NOT NULL);
    INSERT @T(ProcName,ThrowCode) VALUES
        (N'MES.usp_FVN_ComponentIssue_PostHandlingUnit','58613'),
        (N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit','58621'),
        (N'MES.usp_FVN_HandlingUnit_WipOpeningBalance','58627'),
        (N'MES.usp_FVN_ComponentNgReturn_ReceiveWip','59823'),
        (N'MES.usp_FVN_ComponentReplacement_IssueHandlingUnit','59863'),
        (N'MES.usp_FVN_WhVoucher_PostCarton','61156');

    DECLARE @i int=1,@n int=(SELECT COUNT(*) FROM @T),@name nvarchar(200),@code varchar(8),@id int,@d nvarchar(max),
            @anchor nvarchar(40),@p int,@e int,@c int,@cnt int,@msg nvarchar(400),
            @guard nvarchar(500)=N'IF (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HuId)>1 THROW 60710,N''HU nhiều LOT: thủ tục này chưa ghi sổ theo từng LOT; dùng chứng từ HU.'',1;',
            @old nvarchar(200)=N'JOIN MES.FVN_HandlingUnitContent c2 ON c2.HandlingUnitId=e.HandlingUnitId',
            @new nvarchar(300)=N'JOIN (SELECT DISTINCT HandlingUnitId FROM MES.FVN_HandlingUnitContent) c2 ON c2.HandlingUnitId=e.HandlingUnitId';

    WHILE @i<=@n
    BEGIN
        SELECT @name=ProcName,@code=ThrowCode FROM @T WHERE Ord=@i;
        SET @id=OBJECT_ID(@name,N'P');
        IF @id IS NULL BEGIN SET @msg=N'Thiếu thủ tục: '+@name; THROW 60703,@msg,1; END;
        SET @d=OBJECT_DEFINITION(@id);
        IF @d IS NULL BEGIN SET @msg=N'Không đọc được định nghĩa (mã hóa?): '+@name; THROW 60703,@msg,1; END;
        IF CHARINDEX(N'THROW 60710',@d)>0 BEGIN SET @i=@i+1; CONTINUE; END;   /* already guarded */
        IF ISNULL(OBJECTPROPERTY(@id,N'ExecIsAnsiNullsOn'),0)<>1 OR ISNULL(OBJECTPROPERTY(@id,N'ExecIsQuotedIdentOn'),0)<>1
            BEGIN SET @msg=N'ANSI_NULLS / QUOTED_IDENTIFIER không bật trên: '+@name; THROW 60704,@msg,1; END;

        SET @anchor=N'THROW '+@code;
        SET @cnt=(LEN(@d+N'x')-1-(LEN(REPLACE(@d,@anchor,N'')+N'x')-1))/LEN(@anchor);
        IF @cnt<>1 BEGIN SET @msg=N'Neo "'+@anchor+N'" xuất hiện '+CONVERT(nvarchar(10),@cnt)+N' lần (cần đúng 1) trong: '+@name; THROW 60705,@msg,1; END;
        SET @p=CHARINDEX(@anchor,@d);
        IF CHARINDEX(N'@HuId IS NULL',SUBSTRING(@d,CASE WHEN @p>60 THEN @p-60 ELSE 1 END,60))=0
            BEGIN SET @msg=N'Neo không đứng sau "IF @HuId IS NULL" trong: '+@name; THROW 60706,@msg,1; END;
        SET @e=CHARINDEX(N';',@d,@p);
        IF @e=0 BEGIN SET @msg=N'Không tìm thấy dấu ; sau neo trong: '+@name; THROW 60706,@msg,1; END;
        SET @d=STUFF(@d,@e+1,0,NCHAR(13)+NCHAR(10)+@guard);

        SET @c=CHARINDEX(N'CREATE PROCEDURE',@d);
        IF @c=0 OR @c>200 BEGIN SET @msg=N'Không thấy "CREATE PROCEDURE" ở đầu định nghĩa: '+@name; THROW 60707,@msg,1; END;
        SET @d=STUFF(@d,@c,6,N'ALTER');
        SET @d=REPLACE(@d,@old,@new);

        EXEC sys.sp_executesql @d;

        IF CHARINDEX(N'THROW 60710',OBJECT_DEFINITION(@id))=0
            BEGIN SET @msg=N'Guard không có mặt sau khi ALTER: '+@name; THROW 60708,@msg,1; END;
        SET @i=@i+1;
    END;

    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('307',N'HU multi-LOT reader guards: fail closed on HUs with more than one LOT; no row multiplication in WIP attribution sum');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
