/* 415 (bản thay thế, H-01): guard đích + không ghi đè 416/430, một batch. */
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
/* H-01: không bao giờ ghi đè bản trim của 416/430 */
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('416','430'))
   OR CHARINDEX(N'FromSlotId',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_SlotLot_TrimAfterDelivery')),N''))>0
    THROW 68312,N'Đã có 416/430: không được chạy lại 415.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='415') THROW 68313,N'415 đã chạy.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='413A') THROW 68301,N'Cần migration 413A.',1;
BEGIN TRANSACTION;
IF OBJECT_ID(N'dbo.usp_FVN_SlotLot_TrimAfterDelivery',N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.usp_FVN_SlotLot_TrimAfterDelivery AS RETURN 0;');
EXEC(N'ALTER PROCEDURE dbo.usp_FVN_SlotLot_TrimAfterDelivery @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT=0 THROW 68302,N''Must run inside the confirm transaction.'',1;
    DECLARE @T TABLE(SlotLotId int PRIMARY KEY,Qty decimal(19,6),Cum decimal(19,6),Excess decimal(19,6));
    ;WITH k AS
    (
        SELECT DISTINCT SiteCode,PartNo,MaterialLotId,LocationNo FROM MES.FVN_DeliveryAllocation
        WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus=''POSTED''
    ), s AS
    (
        SELECT sl.SlotLotId,CONVERT(decimal(19,6),sl.Quantity) AS Qty,
               SUM(CONVERT(decimal(19,6),sl.Quantity)) OVER(PARTITION BY k.SiteCode,k.PartNo,k.MaterialLotId,k.LocationNo
                   ORDER BY sl.ImportDate,sl.SlotLotId ROWS UNBOUNDED PRECEDING) AS Cum,
               SUM(CONVERT(decimal(19,6),sl.Quantity)) OVER(PARTITION BY k.SiteCode,k.PartNo,k.MaterialLotId,k.LocationNo)
               -ISNULL((SELECT SUM(b.OnHandQty) FROM MES.FVN_InventoryBalance b WHERE b.SiteCode=k.SiteCode
                   AND b.PartNo=k.PartNo AND b.MaterialLotId=k.MaterialLotId AND b.LocationNo=k.LocationNo),0) AS Excess
        FROM k
        JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode=k.SiteCode AND m.LocationNo=k.LocationNo
             AND m.IsPrimary=1 AND m.IsActive=1
        JOIN dbo.FVN_SlotLot sl WITH(UPDLOCK,HOLDLOCK) ON sl.SiteCode=m.SiteCode AND sl.SlotId=m.SlotId
             AND sl.ItemCode=k.PartNo AND sl.MaterialLotId=k.MaterialLotId
    )
    INSERT @T SELECT SlotLotId,Qty,Cum,Excess FROM s WHERE Excess>0 AND Cum-Qty<Excess;

    IF EXISTS(SELECT 1 FROM @T WHERE Excess<>FLOOR(Excess))
        THROW 68303,N''QTY_MISMATCH: fractional quantity cannot be projected to FVN_SlotLot.'',1;

    DELETE sl FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId WHERE t.Cum<=t.Excess;
    UPDATE sl SET Quantity=t.Cum-t.Excess FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId
    WHERE t.Cum>t.Excess;
END;');
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P')),
        @Anchor nvarchar(200)=N'THROW 58446,N''Delivery session state changed before final confirmation.'',1;',@P int,@Q int;
IF @Def IS NULL THROW 68304,N'MES.usp_FVN_Delivery_Confirm is missing.',1;
IF CHARINDEX(N'usp_FVN_SlotLot_TrimAfterDelivery',@Def)=0
BEGIN
    SET @P=CHARINDEX(@Anchor,@Def);
    IF @P=0 THROW 68305,N'Delivery_Confirm anchor not found.',1;
    SET @Def=STUFF(@Def,@P+LEN(@Anchor),0,N'
        EXEC dbo.usp_FVN_SlotLot_TrimAfterDelivery @DeliverySessionId=@DeliverySessionId;');
    SET @P=CHARINDEX(N'CREATE',@Def);
    WHILE @P>0
    BEGIN
        SET @Q=@P+6;
        WHILE SUBSTRING(@Def,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
        IF SUBSTRING(@Def,@Q,4)=N'PROC' BREAK;
        SET @P=CHARINDEX(N'CREATE',@Def,@P+6);
    END;
    IF @P>0 SET @Def=STUFF(@Def,@P,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END;
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('415',N'SlotLot projection after session confirm');
COMMIT TRANSACTION;
GO
