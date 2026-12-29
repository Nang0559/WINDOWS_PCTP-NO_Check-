/* 92 - CHỈ ĐỌC. Chạy TRƯỚC và SAU 434; so sánh hai lần. Mục 1-7 rỗng là sạch. */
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
DECLARE @Site nvarchar(30)=N'VN2W';

PRINT N'0. Migration và marker';
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('208','334','335B','415','416','425','427','430','431','432','433','434') ORDER BY 1;
SELECT v.Obj,v.Marker,CASE WHEN CHARINDEX(v.Marker,ISNULL(OBJECT_DEFINITION(OBJECT_ID(v.Obj)),N''))>0 THEN 'OK' ELSE 'MISSING' END AS Result
FROM(VALUES(N'MES.usp_FVN_Stocktake_ApproveAndPost',N'usp_FVN_Stocktake_ProjectSlotLot'),(N'MES.usp_FVN_Stocktake_ApproveAndPost',N'IsSameActor'),
 (N'MES.usp_FVN_Stocktake_ApproveAndPost',N'/*427*/'),(N'MES.usp_FVN_Stocktake_Create',N'AddOrphanLines'),(N'MES.usp_FVN_Stocktake_Rebase',N'AddOrphanLines'),
 (N'MES.vw_FVN_StocktakeLineDrift',N'b.SlotId=l.PostingSlotId'),(N'MES.TR_FVN_InventoryTransaction_StocktakeFreeze',N'vw_FVN_StocktakeFrozenSlot'),
 (N'dbo.TR_FVN_SlotLot_StocktakeFreeze',N'59630'),(N'dbo.usp_FVN_SlotLot_TrimAfterDelivery',N'68454'),(N'dbo.usp_FVN_Slot_SaveLots',N'@Kept')) v(Obj,Marker);

PRINT N'1. Balance <> tổng Transaction (theo Slot/Location/State)';
;WITH t AS(
 SELECT PartNo,MaterialLotId,ToLocationNo AS Loc,ToStockState AS St,ISNULL(ToSlotId,0) AS SlotId,Quantity AS Q FROM MES.FVN_InventoryTransaction WHERE SiteCode=@Site AND ToLocationNo IS NOT NULL
 UNION ALL
 SELECT PartNo,MaterialLotId,FromLocationNo,FromStockState,ISNULL(FromSlotId,0),-Quantity FROM MES.FVN_InventoryTransaction WHERE SiteCode=@Site AND FromLocationNo IS NOT NULL
),s AS(SELECT PartNo,MaterialLotId,Loc,St,SlotId,SUM(Q) AS Q FROM t GROUP BY PartNo,MaterialLotId,Loc,St,SlotId),
b AS(SELECT PartNo,MaterialLotId,LocationNo AS Loc,StockState AS St,SlotId,OnHandQty AS Q FROM MES.FVN_InventoryBalance WHERE SiteCode=@Site)
SELECT ISNULL(b.PartNo,s.PartNo) AS PartNo,ISNULL(b.MaterialLotId,s.MaterialLotId) AS MaterialLotId,ISNULL(b.Loc,s.Loc) AS LocationNo,
 ISNULL(b.SlotId,s.SlotId) AS SlotId,ISNULL(b.St,s.St) AS StockState,ISNULL(b.Q,0) AS BalanceQty,ISNULL(s.Q,0) AS LedgerQty
FROM b FULL JOIN s ON s.PartNo=b.PartNo AND s.MaterialLotId=b.MaterialLotId AND s.Loc=b.Loc AND s.St=b.St AND s.SlotId=b.SlotId
WHERE ISNULL(b.Q,0)<>ISNULL(s.Q,0);

PRINT N'2. SlotLot <> Balance theo Slot (MesQty=0 là mồ côi; SlotQty=0 là thiếu SlotLot)';
;WITH s AS(SELECT SlotId,ItemCode AS PartNo,MaterialLotId,CASE WHEN PhieuStatus=3 THEN 1 ELSE 0 END AS Q,SUM(CONVERT(decimal(19,6),Quantity)) AS Qty
 FROM dbo.FVN_SlotLot WHERE SiteCode=@Site GROUP BY SlotId,ItemCode,MaterialLotId,CASE WHEN PhieuStatus=3 THEN 1 ELSE 0 END),
b AS(SELECT SlotId,PartNo,MaterialLotId,CASE WHEN StockState='QUARANTINE' THEN 1 ELSE 0 END AS Q,SUM(OnHandQty) AS Qty
 FROM MES.FVN_InventoryBalance WHERE SiteCode=@Site AND SlotId>0 GROUP BY SlotId,PartNo,MaterialLotId,CASE WHEN StockState='QUARANTINE' THEN 1 ELSE 0 END)
SELECT ISNULL(s.SlotId,b.SlotId) AS SlotId,ISNULL(s.PartNo,b.PartNo) AS PartNo,ISNULL(s.MaterialLotId,b.MaterialLotId) AS MaterialLotId,
 ISNULL(s.Q,b.Q) AS IsQuarantine,ISNULL(s.Qty,0) AS SlotQty,ISNULL(b.Qty,0) AS MesQty
FROM s FULL JOIN b ON b.SlotId=s.SlotId AND b.PartNo=s.PartNo AND b.MaterialLotId=s.MaterialLotId AND b.Q=s.Q
WHERE ISNULL(s.Qty,0)<>ISNULL(b.Qty,0) ORDER BY 1,2;

PRINT N'3. SlotLot thiếu / sai MaterialLotId';
SELECT sl.SlotLotId,sl.SlotId,sl.ItemCode,sl.LotNo,sl.MaterialLotId,sl.Quantity FROM dbo.FVN_SlotLot sl
LEFT JOIN MES.FVN_MaterialLot m ON m.SiteCode=sl.SiteCode AND m.PartNo=sl.ItemCode AND m.MaterialLotId=sl.MaterialLotId
WHERE sl.SiteCode=@Site AND sl.Quantity>0 AND m.MaterialLotId IS NULL;

PRINT N'4. Tồn chưa phân bổ Slot';
SELECT PartNo,MaterialLotId,LocationNo,StockState,OnHandQty,ReservedQty FROM MES.FVN_InventoryBalance WHERE SiteCode=@Site AND SlotId=0 AND OnHandQty<>0;

PRINT N'5. Balance âm / reserve vượt tồn';
SELECT * FROM MES.FVN_InventoryBalance WHERE SiteCode=@Site AND (OnHandQty<0 OR ReservedQty<0 OR ReservedQty>OnHandQty);

PRINT N'6. Freeze còn treo ở đợt đã đóng';
SELECT f.StocktakeId,h.Status,f.FrozenAtUtc,f.FrozenBy FROM MES.FVN_StocktakeFreeze f JOIN MES.FVN_StocktakeHeader h ON h.StocktakeId=f.StocktakeId
WHERE f.UnfrozenAtUtc IS NULL AND h.Status IN('POSTED','CANCELLED');

PRINT N'7. Đợt POSTED có chênh lệch nhưng thiếu transaction';
SELECT l.StocktakeId,l.StocktakeLineId,l.VarianceQty FROM MES.FVN_StocktakeLine l JOIN MES.FVN_StocktakeHeader h ON h.StocktakeId=l.StocktakeId
WHERE h.Status='POSTED' AND l.VarianceQty<>0 AND l.InventoryTransactionId IS NULL;

PRINT N'8. Ngoại lệ SlotLot sau ghi sổ';
IF OBJECT_ID(N'MES.FVN_StocktakeSlotLotException') IS NOT NULL EXEC(N'SELECT * FROM MES.FVN_StocktakeSlotLotException ORDER BY ExceptionId DESC;');

PRINT N'9. Baseline MaterialLotId 656 / Slot 209';
SELECT 'BAL' AS Src,SlotId,PartNo,LocationNo,StockState,OnHandQty,ReservedQty FROM MES.FVN_InventoryBalance WHERE SiteCode=@Site AND MaterialLotId=656;
SELECT 'SLOTLOT' AS Src,SlotLotId,SlotId,ItemCode,LotNo,Quantity,PhieuStatus,MaPhieu,ImportDate FROM dbo.FVN_SlotLot WHERE SiteCode=@Site AND MaterialLotId=656;
SELECT 'TXN' AS Src,InventoryTransactionId,TransactionAtUtc,MovementType,Quantity,FromSlotId,ToSlotId,ReferenceType,ReferenceNo,ActorCode
FROM MES.FVN_InventoryTransaction WHERE SiteCode=@Site AND MaterialLotId=656 ORDER BY InventoryTransactionId;
GO
