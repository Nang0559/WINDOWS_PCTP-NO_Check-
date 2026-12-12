/*
 Repair: re-apply the in-place procedure patches of migration 270 after the migration chain re-ran 264/266/268/269.
 Why: those migrations ALTER PROCEDURE unconditionally (only their ledger INSERT is guarded). Running them again
 (e.g. Run-MigrationChain.ps1 -FromVersion 260) puts the pre-270 text of usp_FVN_CustomerOrderPartRequest_Issue /
 _Issue_Receive / _Issue_Return back (goods in transit at the FG Location, no FVN_SlotLot projection).
 Symptom: CorqLedgerSmokeTest_Rollback.sql shows BLOCKED at the FG Location after an issue.
 The patch block below is the one from migration 270 (step 2): each procedure that already carries its marker is skipped,
 every OldText must occur exactly once (THROW 63021 otherwise), and a post-check THROWs 63023. It does NOT touch the ledger table.
 It does not run migration 270 step 3 (re-homing of goods already in transit): this script stops (THROW 64100)
 when a line is still in transit, because that goods may sit at the FG Location (old posting) or at PART (new posting)
 and needs a manual decision.
 After this script run, in this order:  272_...sql, 273_...sql (both re-runnable: they patch the import / issue / queue
 procedures that migration 262 / 265 re-created), then CorqProcedurePatchStatus.sql (all rows must be OK).
 Not executed on SQL Server by the author.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64101,N'Chi chay trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='270')
    THROW 64102,N'Migration 270 chua duoc ap dung; chay migration 270 thay vi script nay.',1;
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPart_MoveSlotProjection',N'P') IS NULL
    THROW 64103,N'Thieu MES.usp_FVN_CustomerOrderPart_MoveSlotProjection (tao boi migration 270).',1;
IF EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartRequestIssueLine WHERE ReceiveStatus IN('PENDING','PARTIAL'))
    THROW 64100,N'Con dong xuat dang chuyen (PENDING/PARTIAL). Xu ly thu cong truoc (nhan het hoac tra het), roi chay lai.',1;
GO
/* 2. Patch the live procedure texts. Every OldText must occur exactly once; a procedure that already carries its Marker is skipped. */
BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Patch TABLE(Id int IDENTITY(1,1) PRIMARY KEY,ProcName nvarchar(200) NOT NULL,Marker nvarchar(200) NOT NULL,
                      OldText nvarchar(1000) NOT NULL,NewText nvarchar(max) NOT NULL);
 INSERT @Patch(ProcName,Marker,OldText,NewText) VALUES
 /* Issue: goods in transit stay at the PART Location (BLOCKED) instead of moving to the FG Location. */
 (N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'@ToSlotId=@FromSlotId',
  N'@ToSlotId=@DestSlot,',
  N'@ToSlotId=@FromSlotId,'),
 (N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'@ToSlotId=@FromSlotId',
  N'Hàng đang chuyển (BLOCKED tại slot FG); kho FG phải xác nhận nhận thì mới thành tồn khả dụng.',
  N'Hàng đang chuyển (BLOCKED tại kho 20-PART nguồn); kho FG xác nhận nhận thì mới chuyển sang FG và thành tồn khả dụng.'),
 /* Receive: PART(BLOCKED) -> FG(AVAILABLE) and project both slots. */
 (N'MES.usp_FVN_CustomerOrderPartIssue_Receive',N'MoveSlotProjection',
  N'@Lot bigint,@Slot int,',
  N'@Lot bigint,@Slot int,@PartSlot int,'),
 (N'MES.usp_FVN_CustomerOrderPartIssue_Receive',N'MoveSlotProjection',
  N'SELECT @RequestId=RequestId,@Site=SiteCode,@Part=PartNo,@Lot=MaterialLotId,@Slot=DestinationSlotId,',
  N'SELECT @RequestId=RequestId,@Site=SiteCode,@Part=PartNo,@Lot=MaterialLotId,@Slot=DestinationSlotId,@PartSlot=FromSlotId,'),
 (N'MES.usp_FVN_CustomerOrderPartIssue_Receive',N'MoveSlotProjection',
  N'@FromSlotId=@Slot,@ToSlotId=@Slot,',
  N'@FromSlotId=@PartSlot,@ToSlotId=@Slot,'),
 (N'MES.usp_FVN_CustomerOrderPartIssue_Receive',N'MoveSlotProjection',
  N'INSERT MES.FVN_CustomerOrderPartReceiveLine',
  N'EXEC MES.usp_FVN_CustomerOrderPart_MoveSlotProjection @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@Lot,@FromSlotId=@PartSlot,@ToSlotId=@Slot,@Quantity=@ReceivedQty; INSERT MES.FVN_CustomerOrderPartReceiveLine'),
 /* Return: PART(BLOCKED) -> PART(AVAILABLE), same Location. */
 (N'MES.usp_FVN_CustomerOrderPartIssue_Return',N'@FromSlotId=@PartSlot,@ToSlotId=@PartSlot',
  N'@FromSlotId=@FgSlot,@ToSlotId=@PartSlot,',
  N'@FromSlotId=@PartSlot,@ToSlotId=@PartSlot,'),
 /* Delivery plan: FG slots only (restores migration 132 lost in 239). Aliases fs/fr/fw/fa/fia avoid clashes. */
 (N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'fia.AreaCode',
  N'JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=l.PartNo AND sl.LotNo=n.LotNo AND sl.Quantity>0',
  N'JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=l.PartNo AND sl.LotNo=n.LotNo AND sl.Quantity>0 JOIN dbo.FVN_Slot fs ON fs.SiteCode=sl.SiteCode AND fs.SlotId=sl.SlotId AND fs.IsActive=1 JOIN dbo.FVN_Rack fr ON fr.SiteCode=fs.SiteCode AND fr.RackId=fs.RackId AND fr.IsActive=1 JOIN dbo.FVN_Warehouse fw ON fw.SiteCode=fr.SiteCode AND fw.WarehouseId=fr.WarehouseId AND fw.IsActive=1 AND fw.AreaCode=''FG'' JOIN dbo.FVN_Area fa ON fa.SiteCode=fw.SiteCode AND fa.AreaCode=fw.AreaCode AND fa.IsActive=1 AND fa.AreaCode=''FG'' JOIN dbo.FVN_InventoryAreaSlot fia ON fia.SiteCode=fs.SiteCode AND fia.SlotId=fs.SlotId AND fia.IsActive=1 AND fia.AreaCode=fw.AreaCode'),
 (N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'fia.AreaCode',
  N'JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=p.PartNo AND sl.Quantity>0',
  N'JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=p.PartNo AND sl.Quantity>0 JOIN dbo.FVN_Slot fs ON fs.SiteCode=sl.SiteCode AND fs.SlotId=sl.SlotId AND fs.IsActive=1 JOIN dbo.FVN_Rack fr ON fr.SiteCode=fs.SiteCode AND fr.RackId=fs.RackId AND fr.IsActive=1 JOIN dbo.FVN_Warehouse fw ON fw.SiteCode=fr.SiteCode AND fw.WarehouseId=fr.WarehouseId AND fw.IsActive=1 AND fw.AreaCode=''FG'' JOIN dbo.FVN_Area fa ON fa.SiteCode=fw.SiteCode AND fa.AreaCode=fw.AreaCode AND fa.IsActive=1 AND fa.AreaCode=''FG'' JOIN dbo.FVN_InventoryAreaSlot fia ON fia.SiteCode=fs.SiteCode AND fia.SlotId=fs.SlotId AND fia.IsActive=1 AND fia.AreaCode=fw.AreaCode');

 DECLARE @Proc nvarchar(200),@Marker nvarchar(200),@Def nvarchar(max),@Old nvarchar(1000),@New nvarchar(max),
         @Id int,@AtA int,@AtC int,@Msg nvarchar(2048),@Ws nvarchar(10)=N'[ '+NCHAR(9)+NCHAR(13)+NCHAR(10)+N']';
 DECLARE p CURSOR LOCAL STATIC FOR SELECT ProcName,MAX(Marker) FROM @Patch GROUP BY ProcName ORDER BY MIN(Id);
 OPEN p;
 FETCH NEXT FROM p INTO @Proc,@Marker;
 WHILE @@FETCH_STATUS=0
 BEGIN
  SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
  IF @Def IS NULL
  BEGIN SET @Msg=CONCAT(N'Không đọc được định nghĩa ',@Proc,N'.'); THROW 63020,@Msg,1; END;
  IF CHARINDEX(@Marker COLLATE Latin1_General_100_BIN2,@Def COLLATE Latin1_General_100_BIN2)=0
  BEGIN
   SET @Id=0;
   WHILE 1=1
   BEGIN
    SELECT TOP (1) @Id=Id,@Old=OldText,@New=NewText FROM @Patch WHERE ProcName=@Proc AND Id>@Id ORDER BY Id;
    IF @@ROWCOUNT=0 BREAK;
    IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Old COLLATE Latin1_General_100_BIN2,N'')))/DATALENGTH(@Old)<>1
    BEGIN SET @Msg=CONCAT(@Proc,N' không có đúng 1 đoạn "',@Old,N'". Dừng để tránh sửa nhầm.'); THROW 63021,@Msg,1; END;
    SET @Def=REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Old COLLATE Latin1_General_100_BIN2,@New);
   END;
   /* OBJECT_DEFINITION returns the text of the last CREATE or ALTER; turn the header into ALTER. */
   SET @AtA=PATINDEX(N'%ALTER'+@Ws+N'%PROC%',@Def);
   SET @AtC=PATINDEX(N'%CREATE'+@Ws+N'%PROC%',@Def);
   IF @AtA>0 AND (@AtC=0 OR @AtA<@AtC) SET @AtC=0;
   ELSE IF @AtC>0 SET @Def=STUFF(@Def,@AtC,6,N'ALTER');
   ELSE BEGIN SET @Msg=CONCAT(N'Không nhận ra đầu CREATE/ALTER của ',@Proc,N'.'); THROW 63022,@Msg,1; END;
   EXEC sys.sp_executesql @Def;
  END;
  IF CHARINDEX(@Marker COLLATE Latin1_General_100_BIN2,OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P')) COLLATE Latin1_General_100_BIN2)=0
  BEGIN SET @Msg=CONCAT(N'Post-check thất bại: ',@Proc,N'.'); THROW 63023,@Msg,1; END;
  FETCH NEXT FROM p INTO @Proc,@Marker;
 END;
 CLOSE p; DEALLOCATE p;
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF CURSOR_STATUS('local','p')>=0 BEGIN CLOSE p; DEALLOCATE p; END;
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
SELECT p.name AS ProcedureName, p.modify_date AS ModifiedAt,
       CASE WHEN p.name='usp_FVN_CustomerOrderPartRequest_Issue' THEN CHARINDEX(N'@ToSlotId=@FromSlotId',m.definition)
            WHEN p.name='usp_FVN_CustomerOrderPartIssue_Receive' THEN CHARINDEX(N'MoveSlotProjection',m.definition)
            WHEN p.name='usp_FVN_CustomerOrderPartIssue_Return' THEN CHARINDEX(N'@FromSlotId=@PartSlot,@ToSlotId=@PartSlot',m.definition) END AS MarkerPosition
FROM sys.procedures p JOIN sys.sql_modules m ON m.object_id=p.object_id
WHERE SCHEMA_NAME(p.schema_id)=N'MES'
  AND p.name IN(N'usp_FVN_CustomerOrderPartRequest_Issue',N'usp_FVN_CustomerOrderPartIssue_Receive',N'usp_FVN_CustomerOrderPartIssue_Return')
ORDER BY p.name;
GO
