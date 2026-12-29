/* Rollback 434: trả lại định nghĩa đối tượng. KHÔNG đảo giao dịch kiểm kê / SlotLot đã ghi. Giữ bảng exception. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON; SET ANSI_WARNINGS ON; SET ANSI_PADDING ON; SET CONCAT_NULL_YIELDS_NULL ON;
GO
IF OBJECT_ID('tempdb..#FvnGuard') IS NOT NULL DROP PROCEDURE #FvnGuard;
GO
/* Fail-closed. Mặc định là server đích thật. Ở bản sao, đặt trước trong CÙNG session:
   EXEC sys.sp_set_session_context N'FVN_TARGET_IP',N'<ip bản sao>';
   EXEC sys.sp_set_session_context N'FVN_TARGET_PORT',<port>;
   EXEC sys.sp_set_session_context N'FVN_TARGET_DB',N'<tên DB bản sao>'; */
CREATE PROCEDURE #FvnGuard AS
BEGIN
    DECLARE @Ip nvarchar(48)=CONVERT(nvarchar(48),CONNECTIONPROPERTY('local_net_address')),
            @Port int=CONVERT(int,CONNECTIONPROPERTY('local_tcp_port')),
            @XIp nvarchar(48)=ISNULL(CONVERT(nvarchar(48),SESSION_CONTEXT(N'FVN_TARGET_IP')),N'192.168.200.14'),
            @XPort int=ISNULL(CONVERT(int,SESSION_CONTEXT(N'FVN_TARGET_PORT')),63650),
            @XDb sysname=ISNULL(CONVERT(sysname,SESSION_CONTEXT(N'FVN_TARGET_DB')),N'FVN_PCTP'),
            @Msg nvarchar(400);
    /* port > 32767 có thể trả về số âm (63650 -> -1886) */
    IF @Port<0 SET @Port=@Port+65536;
    IF @Ip IS NULL OR @Port IS NULL OR @Ip<>@XIp OR @Port<>@XPort OR DB_NAME()<>@XDb
    BEGIN
        SET @Msg=CONCAT(N'Sai đích: ip=',ISNULL(@Ip,N'NULL'),N', port=',ISNULL(CONVERT(nvarchar(12),@Port),N'NULL'),N', db=',DB_NAME(),N'. Kết nối bằng TCP.');
        THROW 68900,@Msg,1;
    END;
END;
GO
EXEC #FvnGuard;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='434' AND MigrationName=N'Stocktake slot reconcile, orphan lines, SlotLot fence') THROW 59660,N'434 (bản kiểm kê) chưa áp dụng.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WHERE Status IN('DRAFT','COUNTING','SUBMITTED','APPROVED','REJECTED'))
    THROW 59661,N'Còn đợt kiểm kê đang mở.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_FixLo3Backup WHERE MigrationVersion='434'
          AND (DefinitionAfter IS NULL OR ISNULL(OBJECT_DEFINITION(OBJECT_ID(ObjectName)),N'')<>DefinitionAfter))
    THROW 59662,N'Có đối tượng đã bị sửa sau 434. So sánh thủ công.',1;
BEGIN TRANSACTION;
DROP TRIGGER dbo.TR_FVN_SlotLot_StocktakeFreeze;
DECLARE @Def nvarchar(max),@P int,@Q int;
DECLARE c CURSOR LOCAL STATIC FOR SELECT DefinitionBefore FROM MES.FVN_FixLo3Backup WHERE MigrationVersion='434';
OPEN c; FETCH NEXT FROM c INTO @Def;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @P=CHARINDEX(N'CREATE',@Def);
    WHILE @P>0
    BEGIN
        SET @Q=@P+6;
        WHILE SUBSTRING(@Def,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
        IF SUBSTRING(@Def,@Q,4) IN(N'PROC',N'VIEW') BREAK;
        SET @P=CHARINDEX(N'CREATE',@Def,@P+6);
    END;
    IF @P>0 SET @Def=STUFF(@Def,@P,6,N'ALTER');  /* bản backup đã là ALTER thì giữ nguyên */
    EXEC sys.sp_executesql @Def;
    FETCH NEXT FROM c INTO @Def;
END;
CLOSE c; DEALLOCATE c;
DROP PROCEDURE MES.usp_FVN_Stocktake_AddOrphanLines;
DROP PROCEDURE MES.usp_FVN_Stocktake_ProjectSlotLot;
DROP PROCEDURE MES.usp_FVN_SlotLot_ProjectKey;
DROP FUNCTION MES.fn_FVN_Stocktake_ScopeSlots;
DROP TYPE MES.FVN_StocktakeImportSlot;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='434';
COMMIT TRANSACTION;
PRINT N'434 rollback OK';
GO
