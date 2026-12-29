/* 434 - Stocktake: đối chiếu SlotLot khi ghi sổ, drift/rebase/add-line theo Slot, dòng mồ côi, fence SlotLot, idempotency.
   CHƯA CHẠY trên SQL Server: chạy trên bản sao trước. Dừng nhập/xuất/kiểm kê khi chạy.
   sqlcmd -b -I -f 65001. Rollback: Rollback/434_ROLLBACK.sql */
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
IF OBJECT_ID('tempdb..#FvnBackup') IS NOT NULL DROP PROCEDURE #FvnBackup;
IF OBJECT_ID('tempdb..#FvnSeal') IS NOT NULL DROP PROCEDURE #FvnSeal;
GO
CREATE PROCEDURE #FvnReplace @Name nvarchar(400),@Old nvarchar(max),@New nvarchar(max),@N int,@Old2 nvarchar(max)=NULL,@New2 nvarchar(max)=NULL AS
BEGIN
    DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(@Name)),@P int,@Q int,@Msg nvarchar(2048);
    IF @Def IS NULL OR (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old,N'')))/DATALENGTH(@Old)<>@N
    BEGIN SET @Msg=LEFT(CONCAT(N'Anchor mismatch trong ',@Name,N': ',@Old),2000); THROW 68901,@Msg,1; END;
    SET @Def=REPLACE(@Def,@Old,@New);
    /* Cặp thay thế thứ hai: dùng khi hai chỗ phải đổi trong CÙNG một ALTER (mỗi chỗ đúng 1 lần). */
    IF @Old2 IS NOT NULL
    BEGIN
        IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old2,N'')))/DATALENGTH(@Old2)<>1
        BEGIN SET @Msg=LEFT(CONCAT(N'Anchor mismatch trong ',@Name,N': ',@Old2),2000); THROW 68901,@Msg,1; END;
        SET @Def=REPLACE(@Def,@Old2,@New2);
    END;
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
    DECLARE @Rc int,@Err int;
    EXEC @Rc=sys.sp_executesql @Def;
    SELECT @Err=@@ERROR;
    /* Lỗi biên dịch trong ALTER không tự dừng batch ngoài: phải tự chặn để rollback. */
    IF @Rc<>0 OR @Err<>0
    BEGIN SET @Msg=CONCAT(N'ALTER thất bại: ',@Name,N', lỗi ',@Err); THROW 68903,@Msg,1; END;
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
/* Một batch: lỗi ở đâu cũng rollback toàn bộ. */
EXEC #FvnGuard;
IF (SELECT COUNT(DISTINCT MigrationVersion) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('208','334','335B','425','427','431'))<>6
    THROW 59650,N'Cần đủ 208, 334, 335B, 425, 427, 431 trước 434.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='434' AND MigrationName<>N'Stocktake slot reconcile, orphan lines, SlotLot fence') THROW 59655,N'Số 434 đã dùng cho việc khác.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='434') THROW 59651,N'434 đã có trong ledger, không chạy lại.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WHERE Status IN('DRAFT','COUNTING','SUBMITTED','APPROVED','REJECTED'))
    THROW 59652,N'Còn đợt kiểm kê đang mở: ghi sổ hoặc huỷ trước khi chạy 434.',1;
IF CHARINDEX(N'ls.SlotId=b.SlotId',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Stocktake_Create')),N''))=0
    THROW 59653,N'usp_FVN_Stocktake_Create không còn bản sửa của 334 (bị 208 ghi đè?). Dừng để so sánh.',1;
IF CHARINDEX(N'PARTITION BY sm.SiteCode,sm.LocationNo ORDER BY sm.SlotId',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Stocktake_Rebase')),N''))=0
 OR CHARINDEX(N'PARTITION BY sm.SiteCode,sm.LocationNo ORDER BY sm.SlotId',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Stocktake_AddLine')),N''))=0
    THROW 59654,N'Rebase/AddLine khác bản 208. Dừng để so sánh.',1;
/* Type phải tạo NGOÀI transaction: tạo rồi dùng ngay trong cùng transaction dễ tự deadlock. */
IF TYPE_ID(N'MES.FVN_StocktakeImportSlot') IS NULL
 EXEC(N'CREATE TYPE MES.FVN_StocktakeImportSlot AS TABLE(RowNo int NOT NULL PRIMARY KEY,SlotId int NOT NULL);');
/* App chạy bằng role không phải owner: sao chép quyền của type import hiện có. */
DECLARE @g nvarchar(max)=N'';
SELECT @g=@g+N'GRANT EXECUTE ON TYPE::MES.FVN_StocktakeImportSlot TO '+QUOTENAME(USER_NAME(grantee_principal_id))+N';'
FROM sys.database_permissions WHERE class=6 AND major_id=TYPE_ID(N'MES.FVN_StocktakeCountImportRow') AND state IN('G','W');
IF @g<>N'' EXEC sys.sp_executesql @g;
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.FVN_FixLo3Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_FixLo3Backup(MigrationVersion varchar(10) NOT NULL,ObjectName nvarchar(400) NOT NULL,
        DefinitionBefore nvarchar(max) NOT NULL,DefinitionAfter nvarchar(max) NULL);
DELETE MES.FVN_FixLo3Backup WHERE MigrationVersion='434';
EXEC #FvnBackup '434',N'MES.usp_FVN_Stocktake_ApproveAndPost';
EXEC #FvnBackup '434',N'MES.usp_FVN_Stocktake_Create';
EXEC #FvnBackup '434',N'MES.usp_FVN_Stocktake_Rebase';
EXEC #FvnBackup '434',N'MES.usp_FVN_Stocktake_AddLine';
EXEC #FvnBackup '434',N'MES.usp_FVN_Stocktake_ConfirmMatch';
EXEC #FvnBackup '434',N'MES.usp_FVN_Stocktake_ImportCounts';
EXEC #FvnBackup '434',N'MES.usp_PostInventoryMovement';
EXEC #FvnBackup '434',N'MES.vw_FVN_StocktakeLineDrift';
IF OBJECT_ID(N'MES.FVN_StocktakeSlotLotException',N'U') IS NULL
 CREATE TABLE MES.FVN_StocktakeSlotLotException(ExceptionId bigint IDENTITY PRIMARY KEY,StocktakeId bigint NOT NULL,SiteCode nvarchar(30) NOT NULL,
  SlotId int NOT NULL,PartNo nvarchar(100) NOT NULL,MaterialLotId bigint NOT NULL,IsQuarantine bit NOT NULL,ResidualQty decimal(19,6) NOT NULL,
  CreatedAtUtc datetime2(3) NOT NULL DEFAULT(SYSUTCDATETIME()));
IF OBJECT_ID(N'MES.fn_FVN_Stocktake_ScopeSlots') IS NULL EXEC(N'CREATE FUNCTION MES.fn_FVN_Stocktake_ScopeSlots(@SiteCode nvarchar(30),@AreaCode varchar(8),@WarehouseId int) RETURNS TABLE AS RETURN(SELECT 1 AS X);');
EXEC(N'ALTER FUNCTION MES.fn_FVN_Stocktake_ScopeSlots(@SiteCode nvarchar(30),@AreaCode varchar(8),@WarehouseId int)
RETURNS TABLE
AS RETURN
(
 SELECT DISTINCT sm.SiteCode,sm.LocationNo,sm.SlotId
 FROM dbo.FVN_SlotMesLocation sm
 JOIN dbo.FVN_Slot s ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1
 JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
 JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
 LEFT JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1
 JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
 WHERE sm.SiteCode=@SiteCode AND sm.IsPrimary=1 AND sm.IsActive=1
   AND w.AreaCode=@AreaCode AND (@AreaCode=''FG'' OR a.AreaCode=@AreaCode)
   AND (@WarehouseId IS NULL OR w.WarehouseId=@WarehouseId)
);');
IF OBJECT_ID(N'MES.usp_FVN_SlotLot_ProjectKey') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_SlotLot_ProjectKey AS RETURN 0;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_SlotLot_ProjectKey
 @SiteCode nvarchar(30),@SlotId int,@PartNo nvarchar(100),@MaterialLotId bigint,@Quarantine bit,
 @MaxAdd decimal(19,6),@Tag nvarchar(100),@Residual decimal(19,6)=0 OUTPUT
AS
BEGIN
 SET NOCOUNT ON;
 IF @@TRANCOUNT=0 THROW 59600,N''ProjectKey phải chạy trong transaction của caller.'',1;
 DECLARE @LotNo nvarchar(120),@Target decimal(19,6),@Current decimal(19,6),@Trimmable decimal(19,6),@Diff decimal(19,6),@Rows int;
 SELECT @LotNo=LotNo FROM MES.FVN_MaterialLot WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@MaterialLotId;
 IF @LotNo IS NULL THROW 59601,N''MaterialLot không thuộc Site/PartNo.'',1;
 SELECT @Target=ISNULL(SUM(OnHandQty),0) FROM MES.FVN_InventoryBalance WITH(UPDLOCK,HOLDLOCK)
 WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@MaterialLotId AND SlotId=@SlotId
   AND CASE WHEN StockState=''QUARANTINE'' THEN 1 ELSE 0 END=@Quarantine;
 IF EXISTS(SELECT 1 FROM dbo.FVN_SlotLot WITH(UPDLOCK,HOLDLOCK) WHERE SiteCode=@SiteCode AND SlotId=@SlotId AND ItemCode=@PartNo
           AND LotNo=@LotNo AND MaterialLotId IS NULL AND Quantity>0)
  THROW 59610,N''SlotLot thiếu MaterialLotId: sửa định danh LOT trước khi đối chiếu.'',1;
 SELECT @Current=ISNULL(SUM(CONVERT(decimal(19,6),Quantity)),0),@Rows=COUNT(*)
 FROM dbo.FVN_SlotLot WITH(UPDLOCK,HOLDLOCK)
 WHERE SiteCode=@SiteCode AND SlotId=@SlotId AND ItemCode=@PartNo AND MaterialLotId=@MaterialLotId
   AND CASE WHEN PhieuStatus=3 THEN 1 ELSE 0 END=@Quarantine;
 IF @Current>@Target
 BEGIN
  SET @Diff=@Current-@Target;
  IF @Diff<>FLOOR(@Diff) THROW 59602,N''Chênh lệch lẻ không chiếu được vào FVN_SlotLot.'',1;
  /* Chỉ trừ dòng khả dụng (0) hoặc cách ly (3); dòng đang giữ phiếu không được đụng. */
  SELECT @Trimmable=ISNULL(SUM(CONVERT(decimal(19,6),Quantity)),0) FROM dbo.FVN_SlotLot
  WHERE SiteCode=@SiteCode AND SlotId=@SlotId AND ItemCode=@PartNo AND MaterialLotId=@MaterialLotId
    AND ISNULL(PhieuStatus,0)=CASE WHEN @Quarantine=1 THEN 3 ELSE 0 END AND Quantity>0;
  IF @Trimmable<@Diff THROW 59611,N''SlotLot dư nhưng phần dư đang gắn phiếu (PhieuStatus khác 0/3). Đóng phiếu rồi làm lại.'',1;
  DECLARE @T TABLE(SlotLotId int PRIMARY KEY,Qty decimal(19,6) NOT NULL,Cum decimal(19,6) NOT NULL);
  INSERT @T SELECT SlotLotId,Quantity,SUM(CONVERT(decimal(19,6),Quantity)) OVER(ORDER BY ImportDate,SlotLotId ROWS UNBOUNDED PRECEDING)
  FROM dbo.FVN_SlotLot WHERE SiteCode=@SiteCode AND SlotId=@SlotId AND ItemCode=@PartNo AND MaterialLotId=@MaterialLotId
    AND ISNULL(PhieuStatus,0)=CASE WHEN @Quarantine=1 THEN 3 ELSE 0 END AND Quantity>0;
  DELETE sl FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId WHERE t.Cum<=@Diff;
  UPDATE sl SET Quantity=t.Cum-@Diff FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId
  WHERE t.Cum>@Diff AND t.Cum-t.Qty<@Diff;
  SET @Current=@Target;
 END
 ELSE IF @Current<@Target AND @MaxAdd>0
 BEGIN
  SET @Diff=CASE WHEN @Target-@Current<@MaxAdd THEN @Target-@Current ELSE @MaxAdd END;
  IF @Diff<>FLOOR(@Diff)
  BEGIN
   IF @Rows>0 THROW 59602,N''Chênh lệch lẻ không chiếu được vào FVN_SlotLot.'',1;
  END
  ELSE
  BEGIN
   INSERT dbo.FVN_SlotLot(SiteCode,SlotId,ItemCode,LotNo,Quantity,ImportDate,CreatedDate,MaPhieu,MaterialLotId,PhieuStatus)
   VALUES(@SiteCode,@SlotId,@PartNo,@LotNo,@Diff,
    ISNULL((SELECT MIN(ImportDate) FROM dbo.FVN_SlotLot WHERE SiteCode=@SiteCode AND SlotId=@SlotId AND ItemCode=@PartNo AND MaterialLotId=@MaterialLotId),GETDATE()),
    GETDATE(),@Tag,@MaterialLotId,CASE WHEN @Quarantine=1 THEN 3 ELSE 0 END);
   SET @Current=@Current+@Diff;
  END
 END
 SET @Residual=@Target-@Current;
 /* Header Slot: cùng công thức SlotRepository.RefreshSlotHeader. */
 UPDATE s SET Quantity=ISNULL(x.Q,0),IsOccupied=CASE WHEN ISNULL(x.Q,0)>0 THEN 1 ELSE 0 END,
   ItemCode=CASE WHEN ISNULL(x.Q,0)>0 THEN l.ItemCode END,ImportDate=CASE WHEN ISNULL(x.Q,0)>0 THEN x.D END
 FROM dbo.FVN_Slot s
 OUTER APPLY(SELECT SUM(Quantity) Q,MAX(ImportDate) D FROM dbo.FVN_SlotLot WHERE SiteCode=s.SiteCode AND SlotId=s.SlotId AND PhieuStatus=0) x
 OUTER APPLY(SELECT TOP(1) ItemCode FROM dbo.FVN_SlotLot WHERE SiteCode=s.SiteCode AND SlotId=s.SlotId AND PhieuStatus=0 AND Quantity>0 ORDER BY ImportDate DESC,SlotLotId DESC) l
 WHERE s.SiteCode=@SiteCode AND s.SlotId=@SlotId;
END;');
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_ProjectSlotLot') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_ProjectSlotLot AS RETURN 0;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_Stocktake_ProjectSlotLot @StocktakeId bigint
AS
BEGIN
 SET NOCOUNT ON;
 IF @@TRANCOUNT=0 THROW 59600,N''ProjectSlotLot phải chạy trong transaction ghi sổ.'',1;
 DECLARE @Site nvarchar(30),@Slot int,@Part nvarchar(100),@Lot bigint,@Q bit,@Add decimal(19,6),@Res decimal(19,6),@Tag nvarchar(100);
 SET @Tag=N''KK#''+CONVERT(nvarchar(20),@StocktakeId);
 EXEC sys.sp_set_session_context N''FVN_STOCKTAKE_PROJECT'',1;
 BEGIN TRY
  DECLARE k CURSOR LOCAL STATIC FOR
   SELECT SiteCode,PostingSlotId,PartNo,MaterialLotId,CONVERT(bit,CASE WHEN StockState=''QUARANTINE'' THEN 1 ELSE 0 END),
          SUM(CASE WHEN VarianceQty>0 THEN VarianceQty ELSE 0 END)
   FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedQty IS NOT NULL AND PostingSlotId>0
   GROUP BY SiteCode,PostingSlotId,PartNo,MaterialLotId,CASE WHEN StockState=''QUARANTINE'' THEN 1 ELSE 0 END
   ORDER BY PostingSlotId,PartNo,MaterialLotId;
  OPEN k; FETCH NEXT FROM k INTO @Site,@Slot,@Part,@Lot,@Q,@Add;
  WHILE @@FETCH_STATUS=0
  BEGIN
   EXEC MES.usp_FVN_SlotLot_ProjectKey @Site,@Slot,@Part,@Lot,@Q,@Add,@Tag,@Res OUTPUT;
   IF @Res<>0
    INSERT MES.FVN_StocktakeSlotLotException(StocktakeId,SiteCode,SlotId,PartNo,MaterialLotId,IsQuarantine,ResidualQty)
    VALUES(@StocktakeId,@Site,@Slot,@Part,@Lot,@Q,@Res);
   FETCH NEXT FROM k INTO @Site,@Slot,@Part,@Lot,@Q,@Add;
  END;
  CLOSE k; DEALLOCATE k;
  EXEC sys.sp_set_session_context N''FVN_STOCKTAKE_PROJECT'',NULL;
 END TRY
 BEGIN CATCH
  EXEC sys.sp_set_session_context N''FVN_STOCKTAKE_PROJECT'',NULL;
  THROW;
 END CATCH
END;');
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_AddOrphanLines') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_AddOrphanLines AS RETURN 0;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_Stocktake_AddOrphanLines @StocktakeId bigint,@Added int=0 OUTPUT
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Site nvarchar(30),@Area varchar(8),@Wh int;
 SELECT @Site=SiteCode,@Area=AreaCode,@Wh=WarehouseId FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId;
 /* SlotLot còn hàng nhưng ledger không còn tồn: đưa vào phiếu đếm với Expected=0. */
 ;WITH o AS
 (
  SELECT sl.SiteCode,z.LocationNo,sl.SlotId,sl.ItemCode,sl.MaterialLotId,ml.LotNo,
         CASE WHEN sl.PhieuStatus=3 THEN 1 ELSE 0 END AS Q
  FROM dbo.FVN_SlotLot sl
  JOIN MES.fn_FVN_Stocktake_ScopeSlots(@Site,@Area,@Wh) z ON z.SiteCode=sl.SiteCode AND z.SlotId=sl.SlotId
  JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=sl.SiteCode AND ml.PartNo=sl.ItemCode AND ml.MaterialLotId=sl.MaterialLotId
  WHERE sl.Quantity>0
  GROUP BY sl.SiteCode,z.LocationNo,sl.SlotId,sl.ItemCode,sl.MaterialLotId,ml.LotNo,CASE WHEN sl.PhieuStatus=3 THEN 1 ELSE 0 END
 )
 INSERT MES.FVN_StocktakeLine(StocktakeId,SiteCode,LocationNo,PostingSlotId,PartNo,MaterialLotId,LotNo,StockState,ExpectedQty,ReservedQty)
 SELECT @StocktakeId,o.SiteCode,o.LocationNo,o.SlotId,o.ItemCode,o.MaterialLotId,o.LotNo,
        CASE WHEN o.Q=1 THEN ''QUARANTINE'' ELSE ISNULL(
          (SELECT TOP(1) b.StockState FROM MES.FVN_InventoryBalance b WHERE b.SiteCode=o.SiteCode AND b.SlotId=o.SlotId
             AND b.PartNo=o.ItemCode AND b.MaterialLotId=o.MaterialLotId AND b.StockState<>''QUARANTINE'' ORDER BY b.UpdatedAtUtc DESC),
          CASE @Area WHEN ''WIP'' THEN ''WIP'' WHEN ''FG'' THEN ''FG'' ELSE ''AVAILABLE'' END) END,
        0,0
 FROM o
 WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_InventoryBalance b WHERE b.SiteCode=o.SiteCode AND b.SlotId=o.SlotId AND b.PartNo=o.ItemCode
          AND b.MaterialLotId=o.MaterialLotId AND CASE WHEN b.StockState=''QUARANTINE'' THEN 1 ELSE 0 END=o.Q AND (b.OnHandQty<>0 OR b.ReservedQty<>0))
   AND NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine x WHERE x.StocktakeId=@StocktakeId AND x.PostingSlotId=o.SlotId AND x.PartNo=o.ItemCode
          AND x.MaterialLotId=o.MaterialLotId AND CASE WHEN x.StockState=''QUARANTINE'' THEN 1 ELSE 0 END=o.Q);
 SET @Added=@@ROWCOUNT;
END;');
EXEC(N'ALTER VIEW MES.vw_FVN_StocktakeLineDrift
AS
SELECT l.StocktakeId,l.StocktakeLineId,l.SiteCode,l.LocationNo,l.PartNo,l.MaterialLotId,l.LotNo,l.StockState,
 l.ExpectedQty,l.ReservedQty,
 ISNULL(cur.OnHandQty,0) AS CurrentOnHandQty,
 ISNULL(cur.ReservedQty,0) AS CurrentReservedQty,
 ISNULL(cur.OnHandQty,0)-l.ExpectedQty AS DriftQty
FROM MES.FVN_StocktakeLine l
OUTER APPLY
(
 SELECT SUM(b.OnHandQty) AS OnHandQty,SUM(b.ReservedQty) AS ReservedQty
 FROM MES.FVN_InventoryBalance b
 WHERE b.SiteCode=l.SiteCode AND b.LocationNo=l.LocationNo AND b.PartNo=l.PartNo
  AND b.MaterialLotId=l.MaterialLotId AND b.StockState=l.StockState AND b.SlotId=l.PostingSlotId
) cur
WHERE l.InventoryTransactionId IS NULL;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_Stocktake_Rebase
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000),@RebasedLineCount int=0 OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'''')));   -- so sánh four-eyes / người tạo / người đếm phải dùng giá trị đã trim
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,''WAREHOUSE.STOCK_ADJUST'',''EDIT'';
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'''') IS NULL THROW 58480,N''ActorCode là bắt buộc.'',1;
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'''') IS NULL THROW 58481,N''Lý do đồng bộ lại là bắt buộc.'',1;
 DECLARE @SiteCode nvarchar(30),@AreaCode varchar(8),@WarehouseId int,@Now datetime2(3)=SYSUTCDATETIME(),@Drifted int,@Added int;
 DECLARE @Drift TABLE(StocktakeLineId bigint NOT NULL PRIMARY KEY,PrevCountedQty decimal(19,6) NULL,NewOnHand decimal(19,6) NOT NULL,NewReserved decimal(19,6) NOT NULL);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @SiteCode=SiteCode,@AreaCode=AreaCode,@WarehouseId=WarehouseId
  FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status=''COUNTING'';
  IF @SiteCode IS NULL THROW 58482,N''Chỉ đồng bộ lại được đợt đang ở trạng thái COUNTING.'',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_InventoryBalance b JOIN MES.fn_FVN_Stocktake_ScopeSlots(@SiteCode,@AreaCode,@WarehouseId) z ON z.SiteCode=b.SiteCode AND z.LocationNo=b.LocationNo WHERE b.SlotId=0 AND b.OnHandQty<>0)
   THROW 59620,N''Còn tồn chưa phân bổ Slot trong phạm vi kiểm kê.'',1;

  INSERT @Drift(StocktakeLineId,PrevCountedQty,NewOnHand,NewReserved)
  SELECT d.StocktakeLineId,l.CountedQty,d.CurrentOnHandQty,d.CurrentReservedQty
  FROM MES.vw_FVN_StocktakeLineDrift d
  JOIN MES.FVN_StocktakeLine l ON l.StocktakeLineId=d.StocktakeLineId
  WHERE d.StocktakeId=@StocktakeId AND (d.DriftQty<>0 OR d.CurrentReservedQty<>d.ReservedQty);
  SET @Drifted=@@ROWCOUNT;

  UPDATE l SET ExpectedQty=x.NewOnHand,ReservedQty=x.NewReserved,CountedQty=NULL,CountedBy=NULL,CountedAtUtc=NULL
  FROM MES.FVN_StocktakeLine l JOIN @Drift x ON x.StocktakeLineId=l.StocktakeLineId;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,PreviousCountedQty,CountedQty,Reason)
  SELECT @StocktakeId,x.StocktakeLineId,''REBASED'',LTRIM(RTRIM(@ActorCode)),x.PrevCountedQty,NULL,@Reason FROM @Drift x;

  -- Stock that appeared in the counted locations after the snapshot.
  INSERT MES.FVN_StocktakeLine(StocktakeId,SiteCode,LocationNo,PostingSlotId,PartNo,MaterialLotId,LotNo,StockState,ExpectedQty,ReservedQty)
  SELECT @StocktakeId,b.SiteCode,b.LocationNo,b.SlotId,b.PartNo,b.MaterialLotId,ml.LotNo,b.StockState,b.OnHandQty,b.ReservedQty
  FROM MES.FVN_InventoryBalance b
  JOIN MES.fn_FVN_Stocktake_ScopeSlots(@SiteCode,@AreaCode,@WarehouseId) ls ON ls.SiteCode=b.SiteCode AND ls.LocationNo=b.LocationNo AND ls.SlotId=b.SlotId
  JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=b.SiteCode AND ml.PartNo=b.PartNo AND ml.MaterialLotId=b.MaterialLotId
  WHERE b.SiteCode=@SiteCode AND (b.OnHandQty<>0 OR b.ReservedQty<>0)
   AND NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine x WHERE x.StocktakeId=@StocktakeId AND x.LocationNo=b.LocationNo AND x.PostingSlotId=b.SlotId
                  AND x.PartNo=b.PartNo AND x.MaterialLotId=b.MaterialLotId AND x.StockState=b.StockState);
  SET @Added=@@ROWCOUNT;
  DECLARE @Orphans int=0;
  EXEC MES.usp_FVN_Stocktake_AddOrphanLines @StocktakeId,@Orphans OUTPUT;
  SET @Added=@Added+@Orphans;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,Reason)
  SELECT @StocktakeId,l.StocktakeLineId,''REBASED'',LTRIM(RTRIM(@ActorCode)),@Reason
  FROM MES.FVN_StocktakeLine l WHERE l.StocktakeId=@StocktakeId AND l.IsUnexpected=0 AND l.CreatedAtUtc>=@Now
   AND NOT EXISTS(SELECT 1 FROM @Drift x WHERE x.StocktakeLineId=l.StocktakeLineId);

  UPDATE MES.FVN_StocktakeHeader SET SnapshotAtUtc=@Now WHERE StocktakeId=@StocktakeId;
  SET @RebasedLineCount=ISNULL(@Drifted,0)+ISNULL(@Added,0);
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_Stocktake_AddLine
 @StocktakeId bigint,@LocationNo nvarchar(100),@PartNo nvarchar(100),@LotNo nvarchar(120),@StockState varchar(16),
 @CountedQty decimal(19,6),@ActorCode nvarchar(100),@Reason nvarchar(1000),@StocktakeLineId bigint=NULL OUTPUT,@SlotId int=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'''')));   -- so sánh four-eyes / người tạo / người đếm phải dùng giá trị đã trim
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,''WAREHOUSE.STOCK_ADJUST'',''EDIT'';
 SET @LocationNo=LTRIM(RTRIM(ISNULL(@LocationNo,N'''')));
 SET @PartNo=LTRIM(RTRIM(ISNULL(@PartNo,N'''')));
 SET @LotNo=LTRIM(RTRIM(ISNULL(@LotNo,N'''')));
 SET @StockState=UPPER(LTRIM(RTRIM(ISNULL(@StockState,''''))));
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'''') IS NULL THROW 58470,N''ActorCode là bắt buộc.'',1;
 IF @LocationNo=N'''' OR @PartNo=N'''' OR @LotNo=N'''' THROW 58471,N''Location, PartNo và LotNo là bắt buộc.'',1;
 IF @CountedQty IS NULL OR @CountedQty<0 THROW 58472,N''Số lượng kiểm đếm phải >= 0.'',1;
 IF @StockState NOT IN(''AVAILABLE'',''QUARANTINE'',''WIP'',''FG'',''BLOCKED'') THROW 58473,N''StockState không hợp lệ.'',1;
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'''') IS NULL THROW 58474,N''Dòng ngoài snapshot bắt buộc có lý do / ghi chú.'',1;
 DECLARE @SiteCode nvarchar(30),@AreaCode varchar(8),@WarehouseId int,@SlotCount int,@LotId bigint,@LotRows int,@OnHand decimal(19,6),@Reserved decimal(19,6);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @SiteCode=SiteCode,@AreaCode=AreaCode,@WarehouseId=WarehouseId
  FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status=''COUNTING'';
  IF @SiteCode IS NULL THROW 58475,N''Chỉ thêm dòng khi đợt ở trạng thái COUNTING.'',1;
  EXEC MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId,0;
  IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
   THROW 58476,N''PartNo không tồn tại trong IFS.FVN_InventoryPart của Site.'',1;
  SELECT @SlotCount=COUNT(*),@SlotId=ISNULL(@SlotId,MIN(SlotId))
  FROM MES.fn_FVN_Stocktake_ScopeSlots(@SiteCode,@AreaCode,@WarehouseId)
  WHERE LocationNo=@LocationNo AND (@SlotId IS NULL OR SlotId=@SlotId);
  IF @SlotCount=0 THROW 58478,N''Location/Slot không thuộc phạm vi Area/Kho của đợt kiểm kê.'',1;
  IF @SlotCount>1 THROW 59621,N''Location có nhiều Slot: nhập SlotId.'',1;
  SELECT @LotRows=COUNT(*),@LotId=MIN(MaterialLotId) FROM MES.FVN_MaterialLot WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND LotNo=@LotNo;
  IF @LotRows=0 THROW 58479,N''Lot chưa có trong MES (MaterialLot). Phải nhập/tạo lot trước khi ghi nhận hàng thừa.'',1;
  IF @LotRows>1 THROW 58483,N''LotNo trùng nhiều MaterialLot cho PartNo này; không thể tự chọn.'',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND LocationNo=@LocationNo AND PostingSlotId=@SlotId AND PartNo=@PartNo AND MaterialLotId=@LotId AND StockState=@StockState)
   THROW 58484,N''Dòng đã có trong đợt kiểm kê; dùng "Ghi số đếm" thay vì thêm dòng.'',1;
  SELECT @OnHand=ISNULL(SUM(OnHandQty),0),@Reserved=ISNULL(SUM(ReservedQty),0)
  FROM MES.FVN_InventoryBalance WHERE SiteCode=@SiteCode AND LocationNo=@LocationNo AND SlotId=@SlotId AND PartNo=@PartNo AND MaterialLotId=@LotId AND StockState=@StockState;
  IF @CountedQty<@Reserved THROW 58485,N''Số đếm thấp hơn lượng đã reserve hiện tại.'',1;
  INSERT MES.FVN_StocktakeLine(StocktakeId,SiteCode,LocationNo,PostingSlotId,PartNo,MaterialLotId,LotNo,StockState,ExpectedQty,ReservedQty,CountedQty,CountedBy,CountedAtUtc,IsUnexpected)
  VALUES(@StocktakeId,@SiteCode,@LocationNo,@SlotId,@PartNo,@LotId,@LotNo,@StockState,@OnHand,@Reserved,@CountedQty,LTRIM(RTRIM(@ActorCode)),SYSUTCDATETIME(),1);
  SET @StocktakeLineId=SCOPE_IDENTITY();
  INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,PreviousCountedQty,CountedQty,Reason)
  VALUES(@StocktakeId,@StocktakeLineId,''LINE_ADDED'',LTRIM(RTRIM(@ActorCode)),NULL,@CountedQty,@Reason);
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;');
EXEC #FvnReplace N'MES.usp_FVN_Stocktake_ApproveAndPost',N'EXEC MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId,1;',N'EXEC MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId,1;
  /* 434: khóa balance tới hết transaction (kể cả khi RequireFreeze=0) và kiểm Slot còn map đúng Location. */
  DECLARE @Lock434 int;
  SELECT @Lock434=COUNT(*) FROM MES.FVN_StocktakeLine l JOIN MES.FVN_InventoryBalance b WITH(UPDLOCK,HOLDLOCK)
    ON b.SiteCode=l.SiteCode AND b.PartNo=l.PartNo AND b.MaterialLotId=l.MaterialLotId AND b.LocationNo=l.LocationNo
   AND b.StockState=l.StockState AND b.SlotId=l.PostingSlotId
  WHERE l.StocktakeId=@StocktakeId;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine l WHERE l.StocktakeId=@StocktakeId AND l.VarianceQty<>0
    AND NOT EXISTS(SELECT 1 FROM dbo.FVN_SlotMesLocation m WHERE m.SiteCode=l.SiteCode AND m.SlotId=l.PostingSlotId
      AND m.LocationNo=l.LocationNo AND m.IsPrimary=1 AND m.IsActive=1))
   THROW 59622,N''Mapping Slot-Location đã đổi sau snapshot. Huỷ đợt và tạo lại.'',1;',1;
EXEC #FvnReplace N'MES.usp_FVN_Stocktake_ApproveAndPost',N'UPDATE MES.FVN_StocktakeHeader SET Status=''POSTED'',PostedAtUtc=SYSUTCDATETIME() WHERE StocktakeId=@StocktakeId;',N'EXEC MES.usp_FVN_Stocktake_ProjectSlotLot @StocktakeId;
  UPDATE MES.FVN_StocktakeHeader SET Status=''POSTED'',PostedAtUtc=SYSUTCDATETIME() WHERE StocktakeId=@StocktakeId;',1;
EXEC #FvnReplace N'MES.usp_FVN_Stocktake_Create',N'IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId)',N'EXEC MES.usp_FVN_Stocktake_AddOrphanLines @StocktakeId;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId)',1;
EXEC #FvnReplace N'MES.usp_FVN_Stocktake_ConfirmMatch',N'l.CountedQty IS NULL AND l.IsUnexpected=0 AND d.DriftQty=0',N'l.CountedQty IS NULL AND l.IsUnexpected=0 AND d.DriftQty=0 AND l.ExpectedQty<>0',1;
EXEC #FvnReplace N'MES.usp_FVN_Stocktake_ImportCounts',N'@ImportBatchId bigint=NULL OUTPUT',N'@ImportBatchId bigint=NULL OUTPUT,@Slots MES.FVN_StocktakeImportSlot READONLY',1;
EXEC #FvnReplace N'MES.usp_FVN_Stocktake_ImportCounts',N'CREATE TABLE #L(StocktakeLineId bigint NOT NULL PRIMARY KEY,',N'CREATE TABLE #L(PostingSlotId int NULL,StocktakeLineId bigint NOT NULL PRIMARY KEY,',1;
EXEC #FvnReplace N'MES.usp_FVN_Stocktake_ImportCounts',N'INSERT #L(StocktakeLineId,LocationNo,PartNo,LotNo,StockState)',N'INSERT #L(StocktakeLineId,LocationNo,PartNo,LotNo,StockState,PostingSlotId)',1,N'SELECT StocktakeLineId,LocationNo,PartNo,LotNo,StockState FROM MES.FVN_StocktakeLine',N'SELECT StocktakeLineId,LocationNo,PartNo,LotNo,StockState,PostingSlotId FROM MES.FVN_StocktakeLine';
EXEC #FvnReplace N'MES.usp_FVN_Stocktake_ImportCounts',N'AND (r.StockState IS NULL OR l.StockState=r.StockState)',N'AND (r.StockState IS NULL OR l.StockState=r.StockState) AND NOT EXISTS(SELECT 1 FROM @Slots s WHERE s.RowNo=r.RowNo AND s.SlotId<>l.PostingSlotId)',1;
EXEC #FvnReplace N'MES.usp_FVN_Stocktake_ImportCounts',N'thêm cột StockState để chọn dòng.',N'thêm cột StockState / SlotId để chọn dòng.',1;
EXEC #FvnReplace N'MES.usp_PostInventoryMovement',N'OR ISNULL(FromSlotId,0)<>ISNULL(@FromSlotId,0) OR ISNULL(ToSlotId,0)<>ISNULL(@ToSlotId,0)',N'OR ISNULL(FromSlotId,0)<>ISNULL(@FromSlotId,0) OR ISNULL(ToSlotId,0)<>ISNULL(@ToSlotId,0) OR ReferenceType<>@ReferenceType OR ISNULL(FromStockState,'''')<>CASE WHEN @FromLocationNo IS NULL THEN '''' ELSE @FromStockState END OR ISNULL(ToStockState,'''')<>CASE WHEN @ToLocationNo IS NULL THEN '''' ELSE @ToStockState END',1;
IF OBJECT_ID(N'dbo.TR_FVN_SlotLot_StocktakeFreeze') IS NULL EXEC(N'CREATE TRIGGER dbo.TR_FVN_SlotLot_StocktakeFreeze ON dbo.FVN_SlotLot AFTER INSERT AS RETURN;');
EXEC(N'ALTER TRIGGER dbo.TR_FVN_SlotLot_StocktakeFreeze ON dbo.FVN_SlotLot AFTER INSERT,UPDATE,DELETE
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeFreeze WHERE UnfrozenAtUtc IS NULL) RETURN;
 IF CONVERT(int,SESSION_CONTEXT(N''FVN_STOCKTAKE_PROJECT''))=1 RETURN;
 /* Chỉ chặn khi SỐ LƯỢNG theo Slot/Item/Lot đổi; in tem hoặc đổi trạng thái phiếu không bị chặn. */
 IF EXISTS
 (
  SELECT 1 FROM
  (
   SELECT SiteCode,SlotId,ItemCode,LotNo,SUM(Q) AS Q
   FROM (SELECT SiteCode,SlotId,ItemCode,LotNo,CONVERT(decimal(19,6),Quantity) AS Q FROM inserted
         UNION ALL SELECT SiteCode,SlotId,ItemCode,LotNo,-CONVERT(decimal(19,6),Quantity) FROM deleted) u
   GROUP BY SiteCode,SlotId,ItemCode,LotNo HAVING SUM(Q)<>0
  ) x
  JOIN MES.vw_FVN_StocktakeFrozenSlot z ON z.SiteCode=x.SiteCode AND z.SlotId=x.SlotId
 )
  THROW 59630,N''Slot đang đóng để kiểm kê: không được đổi số lượng SlotLot.'',1;
END;');
EXEC #FvnSeal '434';
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('434',N'Stocktake slot reconcile, orphan lines, SlotLot fence');
COMMIT TRANSACTION;
PRINT N'434 OK';
GO
