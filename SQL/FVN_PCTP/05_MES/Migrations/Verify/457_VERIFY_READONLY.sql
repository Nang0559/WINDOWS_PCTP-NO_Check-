/* CHỈ ĐỌC. Đặt @Lot = ProductionLotId đang test (0 = chỉ kiểm khóa nền).
   Chạy bằng LOGIN CỦA ỨNG DỤNG để dòng PERM có ý nghĩa. */
SET NOCOUNT ON;
DECLARE @Lot bigint = 0;
DECLARE @Tol decimal(9,4) = ISNULL((SELECT NumericValue FROM MES.FVN_ProductionGuardPolicy
                                    WHERE PolicyKey='CONSUME_TOLERANCE_PCT'),0);

;WITH Line AS (
  SELECT m.ProductionOrderMaterialId, m.ProductionOrderId, m.ComponentPartNo, m.OperationNo, m.IsBackflush, m.RequiredQty,
    ISNULL((SELECT SUM(t.Quantity) FROM MES.FVN_MaterialExecutionEvent e
            JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId=e.InventoryTransactionId
            WHERE e.ProductionOrderMaterialId=m.ProductionOrderMaterialId AND e.EventType='CONSUME'),0) AS SoCai,
    ISNULL((SELECT SUM(g.ConsumedQty) FROM MES.FVN_MaterialExecutionEvent e
            JOIN MES.FVN_FinishedLotGenealogy g ON g.MaterialExecutionEventId=e.MaterialExecutionEventId
            WHERE e.ProductionOrderMaterialId=m.ProductionOrderMaterialId AND e.EventType='CONSUME'),0) AS Genealogy
  FROM MES.FVN_ProductionOrderMaterial m
),
LotRow AS (
  SELECT l.ProductionLotId, l.MaterialLotId, l.ProductionOrderId
  FROM MES.FVN_ProductionLot l WHERE l.ProductionLotId=@Lot
)
SELECT '1_GUARD' AS Nhom, N'Consume SP có 61302 + đọc policy' AS Muc,
  CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume')) LIKE N'%61302%'
        AND OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume')) LIKE N'%G217Policy%'
       THEN N'OK' ELSE N'THIẾU' END AS KetQua, CONCAT(N'Dung sai % = ',@Tol) AS ChiTiet
UNION ALL SELECT '1_GUARD', N'Complete SP gọi ConsumeScan_Assert (446)',
  CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete')) LIKE N'%M446%' THEN N'OK' ELSE N'THIẾU' END, NULL
UNION ALL SELECT '1_GUARD', N'Trigger cho tiêu hao một phần (455)',
  CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle')) LIKE N'%M455A%'
        AND OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle')) LIKE N'%M455B%' THEN N'OK' ELSE N'THIẾU' END, NULL
UNION ALL SELECT '2_PERM', v.n,
  CASE WHEN HAS_PERMS_BY_NAME(v.n,'OBJECT','SELECT')=1 THEN N'OK' ELSE N'KHÔNG CÓ SELECT' END, SUSER_SNAME()
  FROM (VALUES(N'MES.FVN_ProductionLot'),(N'MES.FVN_ProductionOrderMaterial'),(N'MES.FVN_MaterialExecutionEvent'),
              (N'MES.FVN_InventoryTransaction'),(N'MES.FVN_ProductionGuardPolicy')) v(n)
UNION ALL SELECT '3_DATA_CU', CONCAT(N'Lệnh ',ProductionOrderId,N' / ',ComponentPartNo), N'ĐÃ VƯỢT TRẦN (chỉ báo, không sửa)',
  CONCAT(N'Định mức ',RequiredQty,N'; đã ghi ',SoCai)
  FROM Line WHERE SoCai>RequiredQty*(1+@Tol/100.0)
UNION ALL SELECT '4_LECH', CONCAT(N'Lệnh ',ProductionOrderId,N' / ',ComponentPartNo), N'Sổ cái khác genealogy',
  CONCAT(N'Sổ cái ',SoCai,N'; genealogy ',Genealogy)
  FROM Line WHERE SoCai<>Genealogy
UNION ALL SELECT '5_LOT', CONCAT(x.ComponentPartNo,N' (CĐ ',x.OperationNo,N')'),
  CASE WHEN x.IsBackflush=1 THEN N'BACKFLUSH' ELSE N'THEO DÕI' END,
  CONCAT(N'Định mức lệnh ',x.RequiredQty,N'; đã ghi lệnh ',x.SoCai,
         N'; còn được ghi ',CONVERT(decimal(19,6),x.RequiredQty*(1+@Tol/100.0)-x.SoCai),
         N'; đã ghi cho LOT này ',ISNULL((SELECT SUM(g.ConsumedQty) FROM MES.FVN_MaterialExecutionEvent e
            JOIN MES.FVN_FinishedLotGenealogy g ON g.MaterialExecutionEventId=e.MaterialExecutionEventId
            WHERE e.ProductionOrderMaterialId=x.ProductionOrderMaterialId AND e.EventType='CONSUME'
              AND g.FinishedLotId=l.MaterialLotId),0))
  FROM LotRow l JOIN Line x ON x.ProductionOrderId=l.ProductionOrderId
UNION ALL SELECT '6_POLICY', CONCAT(N'Site ',SiteCode,N' / ',ISNULL(PartNo,N'(mặc định)')),
  CASE WHEN RequireScan=1 THEN N'BẮT BUỘC' ELSE N'KHÔNG BẮT BUỘC' END, UpdatedBy
  FROM MES.FVN_ConsumeScanPolicy
UNION ALL SELECT '7_BYPASS', CONCAT(N'CĐ ',OperationNo,N', SL ',InputQty), ApprovedBy, CONCAT(Reason,N' | ',ShortageText)
  FROM MES.FVN_ConsumeBypassLog WHERE ProductionLotId=@Lot
ORDER BY 1,2;
