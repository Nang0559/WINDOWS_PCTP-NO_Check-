/* Rollback 415 (bản thay thế, H-01). */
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
IF OBJECT_ID('tempdb..#FvnReplace') IS NOT NULL DROP PROCEDURE #FvnReplace;
IF OBJECT_ID('tempdb..#FvnExpect') IS NOT NULL DROP PROCEDURE #FvnExpect;
IF OBJECT_ID('tempdb..#FvnBackup') IS NOT NULL DROP PROCEDURE #FvnBackup;
IF OBJECT_ID('tempdb..#FvnSeal') IS NOT NULL DROP PROCEDURE #FvnSeal;
GO
/* Thay đoạn text, số lần khớp phải đúng @N */
CREATE PROCEDURE #FvnReplace @Name nvarchar(400),@Old nvarchar(max),@New nvarchar(max),@N int AS
BEGIN
    DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(@Name)),@P int,@Q int,@Msg nvarchar(2048);
    IF @Def IS NULL OR (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old,N'')))/DATALENGTH(@Old)<>@N
    BEGIN SET @Msg=LEFT(CONCAT(N'Anchor mismatch trong ',@Name,N': ',@Old),2000); THROW 68901,@Msg,1; END;
    SET @Def=REPLACE(@Def,@Old,@New);
    SET @P=CHARINDEX(N'CREATE',@Def);
    WHILE @P>0
    BEGIN
        SET @Q=@P+6;
        WHILE SUBSTRING(@Def,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
        IF SUBSTRING(@Def,@Q,4)=N'PROC' OR SUBSTRING(@Def,@Q,7)=N'TRIGGER' OR SUBSTRING(@Def,@Q,4)=N'VIEW' BREAK;
        SET @P=CHARINDEX(N'CREATE',@Def,@P+6);
    END;
    IF @P=0 THROW 68902,N'Không tìm thấy header CREATE.',1;
    SET @Def=STUFF(@Def,@P,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END;
GO
/* Định nghĩa đang chạy phải trùng bản mong đợi (bỏ qua khoảng trắng và CREATE/ALTER) */
CREATE PROCEDURE #FvnExpect @Name nvarchar(400),@Expected nvarchar(max) AS
BEGIN
    DECLARE @D nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(@Name)),@E nvarchar(max)=@Expected,@K sysname=OBJECT_NAME(OBJECT_ID(@Name)),@Msg nvarchar(2048);
    SET @D=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@D,CHAR(13),N''),CHAR(10),N''),CHAR(9),N''),N' ',N''),N'CREATE',N''),N'ALTER',N''); SET @E=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@E,CHAR(13),N''),CHAR(10),N''),CHAR(9),N''),N' ',N''),N'CREATE',N''),N'ALTER',N'');
    SET @D=SUBSTRING(@D,NULLIF(CHARINDEX(@K,@D),0),2147483647); SET @E=SUBSTRING(@E,NULLIF(CHARINDEX(@K,@E),0),2147483647);
    IF @D IS NULL OR @E IS NULL OR DATALENGTH(@D)<>DATALENGTH(@E) OR @D<>@E
    BEGIN SET @Msg=CONCAT(N'Định nghĩa ',@Name,N' khác bản mong đợi (đã bị sửa sau đó, ví dụ 426?). Dừng, so sánh thủ công.'); THROW 68903,@Msg,1; END;
END;
GO
CREATE PROCEDURE #FvnBackup @Ver varchar(10),@Name nvarchar(400) AS
BEGIN
    IF OBJECT_DEFINITION(OBJECT_ID(@Name)) IS NULL THROW 68904,N'Thiếu đối tượng cần backup.',1;
    INSERT MES.FVN_FixLo3Backup(MigrationVersion,ObjectName,DefinitionBefore)
    VALUES(@Ver,@Name,OBJECT_DEFINITION(OBJECT_ID(@Name)));
END;
GO
CREATE PROCEDURE #FvnSeal @Ver varchar(10) AS
    UPDATE MES.FVN_FixLo3Backup SET DefinitionAfter=OBJECT_DEFINITION(OBJECT_ID(ObjectName)) WHERE MigrationVersion=@Ver;
GO
EXEC #FvnGuard;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='415') THROW 68315,N'415 không có trong ledger (đã rollback?).',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('416','430','431','432','433'))
    THROW 68314,N'Còn 416 hoặc migration sau đó: rollback theo thứ tự ngược trước.',1;
EXEC #FvnExpect N'dbo.usp_FVN_SlotLot_TrimAfterDelivery',N'ALTER PROCEDURE dbo.usp_FVN_SlotLot_TrimAfterDelivery @DeliverySessionId uniqueidentifier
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
END;';
BEGIN TRANSACTION;
/* giữ khóa để không ai apply 416 xen giữa */
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WITH(UPDLOCK,HOLDLOCK) WHERE MigrationVersion IN('416','430','431','432','433'))
    THROW 68314,N'Còn 416 hoặc migration sau đó: rollback theo thứ tự ngược trước.',1;
DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm',N'P')),
        @Call nvarchar(200)=N'EXEC dbo.usp_FVN_SlotLot_TrimAfterDelivery @DeliverySessionId=@DeliverySessionId;',@P int,@Q int;
IF CHARINDEX(@Call,@Def)>0
BEGIN
    SET @Def=REPLACE(@Def,@Call,N'');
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
IF OBJECT_ID(N'dbo.usp_FVN_SlotLot_TrimAfterDelivery',N'P') IS NOT NULL
    DROP PROCEDURE dbo.usp_FVN_SlotLot_TrimAfterDelivery;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='415';
COMMIT TRANSACTION;
GO
