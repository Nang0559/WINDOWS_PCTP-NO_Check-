/* Doi soat TRUOC migration 200 (chi doc). Chay trong FVN_PCTP. NOT EXECUTED.
   Muc tieu: cot bang FVN_STOCKTP.SLNHAP phai bang SUM(PROD_RECEIPT/NHAP_TP) trong so cai. Dong lech = dieu can giai thich truoc khi doi nguon. */
SET NOCOUNT ON;
-- 1. LOT co MaterialLotId ma SLNHAP bang khac so cai
SELECT s.SiteCode, s.LOT, s.PART, s.SLNHAP AS TableSlNhap, CONVERT(int, ISNULL(r.Q,0)) AS LedgerSlNhap
FROM dbo.FVN_STOCKTP s
LEFT JOIN (SELECT SiteCode, PartNo, MaterialLotId, SUM(Quantity) Q
           FROM MES.FVN_InventoryTransaction
           WHERE MovementType='PROD_RECEIPT' AND ReferenceType='NHAP_TP'
           GROUP BY SiteCode, PartNo, MaterialLotId) r
  ON r.SiteCode=s.SiteCode AND r.PartNo=s.PART AND r.MaterialLotId=s.MaterialLotId
WHERE s.MaterialLotId IS NOT NULL AND ISNULL(s.SLNHAP,0) <> CONVERT(int, ISNULL(r.Q,0));
-- 2. Dong STOCKTP chua co MaterialLotId (view se giu so cot bang, khong doc so cai)
SELECT COUNT(*) AS StockTpRowsWithoutMaterialLot FROM dbo.FVN_STOCKTP WHERE MaterialLotId IS NULL;
-- 3. PROD_RECEIPT khong mang ReferenceType NHAP_TP (se KHONG tinh vao SLNHAP)
SELECT ReferenceType, COUNT(*) AS Txns, SUM(Quantity) AS Qty
FROM MES.FVN_InventoryTransaction WHERE MovementType='PROD_RECEIPT' AND ReferenceType<>'NHAP_TP' GROUP BY ReferenceType;
-- 4. Co nhap so cai nhung khong co dong STOCKTP
SELECT t.SiteCode, t.PartNo, t.MaterialLotId, SUM(t.Quantity) AS LedgerQty
FROM MES.FVN_InventoryTransaction t
WHERE t.MovementType='PROD_RECEIPT' AND t.ReferenceType='NHAP_TP'
  AND NOT EXISTS (SELECT 1 FROM dbo.FVN_STOCKTP s WHERE s.SiteCode=t.SiteCode AND s.PART=t.PartNo AND s.MaterialLotId=t.MaterialLotId)
GROUP BY t.SiteCode, t.PartNo, t.MaterialLotId;
