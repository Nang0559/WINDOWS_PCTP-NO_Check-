/* Kiểm tra sau migration 270 — chạy trên bản sao. Thay @Site, @Part, @Lot (MaterialLotId). */
DECLARE @Site nvarchar(30)=N'<SITE>', @Part nvarchar(100)=N'<PART>', @Lot bigint=0;

/* 1. Delivery plan đã lọc FG (phải > 0 cho cả hai nơi dùng FVN_SlotLot). */
SELECT CHARINDEX(N'fia.AreaCode',OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_Delivery_ConfirmStockPlan'))) AS FgFilterPosition,
       (LEN(OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_Delivery_ConfirmStockPlan')))
        -LEN(REPLACE(OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_Delivery_ConfirmStockPlan')),N'fia.AreaCode',N'')))/LEN(N'fia.AreaCode') AS FgFilterCount_ShouldBe_2;

/* 2. Sổ cái theo Location và trạng thái (tồn đang chuyển phải nằm ở Location PART, trạng thái BLOCKED). */
SELECT b.LocationNo,b.StockState,SUM(b.OnHandQty) AS OnHandQty
FROM MES.FVN_InventoryBalance b
WHERE b.SiteCode=@Site AND b.PartNo=@Part AND b.MaterialLotId=@Lot
GROUP BY b.LocationNo,b.StockState ORDER BY b.LocationNo,b.StockState;

/* 3. FVN_SlotLot theo slot (tổng mỗi Location phải bằng tổng sổ cái của Location đó ở mọi trạng thái). */
SELECT sl.SlotId,m.LocationNo,SUM(sl.Quantity) AS SlotLotQty
FROM dbo.FVN_SlotLot sl
JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=sl.SiteCode AND ml.PartNo=sl.ItemCode AND ml.LotNo=sl.LotNo AND ml.MaterialLotId=@Lot
LEFT JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode=sl.SiteCode AND m.SlotId=sl.SlotId AND m.IsPrimary=1 AND m.IsActive=1
WHERE sl.SiteCode=@Site AND sl.ItemCode=@Part
GROUP BY sl.SlotId,m.LocationNo ORDER BY sl.SlotId;

/* 4. Dòng xuất còn chờ nhận / đã nhận. */
SELECT IssueLineId,RequestId,Quantity,ReceivedQty,ReturnedQty,ReceiveStatus
FROM MES.FVN_CustomerOrderPartRequestIssueLine WHERE SiteCode=@Site AND PartNo=@Part AND MaterialLotId=@Lot;
