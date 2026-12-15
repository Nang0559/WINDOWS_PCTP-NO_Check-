/*
 Diagnostic 211 (CHI DOC, khong sua gi): kiem tra phu thuoc cua ung dung PCTP vao kien truc cu tren FVN_PCTP.
 Chay tren DB 14 (va 57 sau khi dung xong). SQL Server 2016. NOT EXECUTED: viet tu doc code.
   R1  11 proc ma C# goi: co ton tai khong, co nhac STOCKTP/FVN_STOCKTP khong (G01/G02 cua 209 chi bat chuoi FVN_STOCKTP).
   R2  Moi proc/view/function trong DB nhac ten tran STOCKTP (di qua synonym, se vo sau 210).
   R3  Synonym tren schema dbo va bang vat ly tro toi.
   R4  Ten FVN_ that cua LUUDOCQRCODE / TMPPHIEUGIAOHANG / DOCQRCODE / IFSPHIEUGIAOHANG (app van dung ten tran).
   R5  COL_LENGTH 'Note' qua synonym va qua bang vat ly (kiem chung COL_LENGTH khong di qua synonym).
*/
SET NOCOUNT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59800, 'Run this diagnostic in FVN_PCTP only.', 1;

/* R1 */
SELECT n.ProcName,
       CASE WHEN o.object_id IS NULL THEN 'MISSING' ELSE 'EXISTS' END AS Status,
       CASE WHEN m.definition LIKE N'%FVN[_]STOCKTP%' THEN 1 ELSE 0 END AS RefsFvnStockTp,
       CASE WHEN m.definition LIKE N'%STOCKTP%' AND m.definition NOT LIKE N'%FVN[_]STOCKTP%' THEN 1 ELSE 0 END AS RefsBareStockTp
FROM (VALUES
  (N'Usp_Qrcode_LOAD_PHIEU_DOCQR2405'), (N'Usp_Qrcode_Take_Lot2405'), (N'Usp_Qrcode_Take_LotYMVN2405'),
  (N'Usp_Qrcode_Take_LotYMVN'), (N'Usp_Qrcode_gheplot'), (N'Usp_BarCodeView_ThongKe_Tmp5'),
  (N'Usp_BarCodeView_ThongKe_Tmp5_YMVN'), (N'Usp_BarCodeView_Ghep_YMVN'), (N'Usp_QrCode_GhepLotYM1'),
  (N'Usp_QrCode_GhepLotYM2'), (N'Usp_GhepLotPrintYM1'), (N'sp_GetCurrentStockStatus')
) AS n(ProcName)
LEFT JOIN sys.objects o ON o.name = n.ProcName AND o.type = 'P'
LEFT JOIN sys.sql_modules m ON m.object_id = o.object_id
ORDER BY Status DESC, n.ProcName;

/* R2 */
SELECT SCHEMA_NAME(o.schema_id) + N'.' + o.name AS ObjectName, o.type_desc
FROM sys.sql_modules m
JOIN sys.objects o ON o.object_id = m.object_id
WHERE m.definition LIKE N'%STOCKTP%'
  AND OBJECT_NAME(m.object_id) NOT LIKE N'%LegacyRetire%'
  AND o.name NOT IN (N'vFVN_STOCKTP', N'TR_FVN_STOCKTP_NoQuantityWrite', N'usp_FVN_MaterialLotId_Backfill',
                     N'usp_FVN_LegacyInventory_RetirementGate')
ORDER BY o.type_desc, ObjectName;

/* R3 */
SELECT SCHEMA_NAME(s.schema_id) + N'.' + s.name AS SynonymName, s.base_object_name
FROM sys.synonyms s ORDER BY s.name;

/* R4 */
SELECT t.name AS PhysicalTable
FROM sys.tables t
WHERE t.name IN (N'FVN_LUUDOCQRCODE', N'FVN_TMPPHIEUGIAOHANG', N'FVN_DOCQRCODE', N'FVN_IFSPHIEUGIAOHANG',
                 N'FVN_LUUPHIEUGIAOHANG', N'FVN_SlotLot', N'FVN_Slot', N'FVN_Rack', N'FVN_Warehouse', N'FVN_StockHistory');

/* R5 */
SELECT COL_LENGTH(N'dbo.LUUPHIEUGIAOHANG',     'Note') AS ViaSynonym,
       COL_LENGTH(N'dbo.FVN_LUUPHIEUGIAOHANG', 'Note') AS ViaPhysical;
