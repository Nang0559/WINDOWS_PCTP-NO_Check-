/*
 Migration 271: PO nhiều mã hàng - tem của mã thứ 2 trở đi bị gắn MaterialLotId của mã đầu.

 Triệu chứng: PO có nhiều dòng (nhiều PartNo). Nhận hàng mã 1 thành công, mã 2 báo lỗi
 "Material lot does not match SiteCode and PartNo." (51107, MES.usp_FVN_PostStockMovement) / không có MaterialLot của mã.

 Nguyên nhân (221): MES.usp_FVN_ComponentPO_Release truyền CÙNG biến @MaterialLotId làm tham số OUTPUT
 cho MES.usp_FVN_ComponentLot_IssueTem ở mọi dòng của PO. Tham số OUTPUT trong T-SQL cũng nhận GIÁ TRỊ VÀO.
 Bên trong IssueTem:
     SELECT @MaterialLotId = MaterialLotId, @LotType = LotType FROM MES.FVN_MaterialLot WHERE Site/Part/LotNo
 Với mã mới chưa có MaterialLot, SELECT không trả dòng nào => biến GIỮ NGUYÊN giá trị của dòng trước
 => nhánh "IF @MaterialLotId IS NULL" (tạo MaterialLot) bị bỏ qua và tem của mã 2 được ghi
 MaterialLotId của mã 1. FK_MES_FVN_ComponentLot_MaterialLot chỉ kiểm tra MaterialLotId tồn tại (không kiểm tra PartNo)
 nên phát hành vẫn thành công; lỗi chỉ lộ ra khi nhận hàng.
 (Bản 032 có SET @MaterialLotId = NULL cuối mỗi vòng; 221 bỏ mất dòng này.)

 Sửa:
   1. Patch MES.usp_FVN_ComponentLot_IssueTem bằng thay thế văn bản chính xác một lần trên OBJECT_DEFINITION
      (cùng cách 234, để KHÔNG ghi đè thay đổi đánh số tem của 234): đặt @MaterialLotId = NULL ngay đầu thân thủ tục.
   2. Sửa dữ liệu: tem có MaterialLot khác Site/PartNo/LotNo của chính tem => gắn lại đúng MaterialLot (tìm hoặc tạo RAW).
      Chỉ sửa khi tem chưa nhận hàng; nếu có tem lệch đã có dòng nhận thì dừng và liệt kê (tồn kho đã bị ảnh hưởng).

 Không ghi FVN_InventoryTransaction / FVN_InventoryBalance. Chạy lại an toàn. SQL Server 2016 RTM.
 Cần: 221, 234.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 63100, 'Migration 271 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '234')
    THROW 63101, 'Migration 234 must be applied before 271.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_IssueTem', N'P') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentLot', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_MaterialLot', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentReceiptLine', N'U') IS NULL
    THROW 63102, 'Component LOT objects of migrations 032 / 221 / 234 are missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '271')
    THROW 63103, 'Migration 271 was already applied.', 1;
GO

/* ===================== 1. Patch IssueTem: reset the OUTPUT parameter on entry ===================== */
DECLARE @def nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentLot_IssueTem')), @new nvarchar(max), @p int, @n int;
DECLARE @from nvarchar(max) = N'DECLARE @LotType varchar(12);';
DECLARE @to   nvarchar(max) = N'DECLARE @LotType varchar(12); SET @MaterialLotId = NULL; /* 271: OUTPUT param carries the caller''s previous value; a zero-row SELECT would keep it */';
IF @def IS NULL THROW 63104, N'MES.usp_FVN_ComponentLot_IssueTem is missing.', 1;
IF CHARINDEX(@from, @def) > 0
BEGIN
    SET @n = (LEN(REPLACE(@def, @from, N'#')) - LEN(@def)) / (LEN(@from) - 1) * -1;
    IF @n <> 1 THROW 63105, N'MES.usp_FVN_ComponentLot_IssueTem: expected text must occur exactly once; definition changed, review manually.', 1;
    SET @new = REPLACE(@def, @from, @to);
    SET @p = CHARINDEX(N'PROCEDURE', @new);
    IF @p = 0 THROW 63106, N'MES.usp_FVN_ComponentLot_IssueTem: cannot locate PROCEDURE keyword.', 1;
    SET @new = N'ALTER ' + SUBSTRING(@new, @p, 2147483647);
    EXEC(@new);
END
ELSE IF CHARINDEX(N'SET @MaterialLotId = NULL; /* 271', @def) > 0
    PRINT N'MES.usp_FVN_ComponentLot_IssueTem: already in the target state.';
ELSE
    THROW 63107, N'MES.usp_FVN_ComponentLot_IssueTem: neither the original nor the patched text was found; review manually.', 1;
GO

/* ===================== 2. Repair tems linked to another part's MaterialLot ===================== */
BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'tempdb..#BadTem') IS NOT NULL DROP TABLE #BadTem;
    SELECT cl.ComponentLotId, cl.PurchaseOrderLineId, cl.SiteCode, cl.PartNo, cl.LotNo, cl.SupplierCode,
           cl.TemNo, cl.ReceivedQty, cl.MaterialLotId AS WrongMaterialLotId,
           ml.PartNo AS WrongLotPartNo, ml.LotNo AS WrongLotLotNo
      INTO #BadTem
      FROM MES.FVN_ComponentLot AS cl WITH (UPDLOCK, HOLDLOCK)
      JOIN MES.FVN_MaterialLot AS ml ON ml.MaterialLotId = cl.MaterialLotId
     WHERE ml.SiteCode <> cl.SiteCode OR ml.PartNo <> cl.PartNo OR ml.LotNo <> cl.LotNo;

    /* Evidence for the operator. */
    SELECT * FROM #BadTem ORDER BY PurchaseOrderLineId, TemNo;

    IF EXISTS (SELECT 1 FROM #BadTem b
                WHERE b.ReceivedQty <> 0
                   OR EXISTS (SELECT 1 FROM MES.FVN_ComponentReceiptLine r WHERE r.ComponentLotId = b.ComponentLotId))
        THROW 63108, N'Migration 271 refused: co tem lech MaterialLot DA CO nhan hang. Ton kho da bi anh huong - doi soat thu cong truoc (xem result set #BadTem).', 1;

    /* Find-or-create the correct RAW MaterialLot per (Site, Part, LotNo). */
    INSERT MES.FVN_MaterialLot (SiteCode, PartNo, LotNo, LotType, SupplierLotNo, SupplierCode, LotStatus, SourceSystem, SourceReference)
    SELECT g.SiteCode, g.PartNo, g.LotNo, 'RAW', g.LotNo, g.SupplierCode, 'BLOCKED', 'MES',
           N'COMPONENT_PO_LINE:' + CONVERT(nvarchar(30), g.PurchaseOrderLineId)
      FROM (SELECT SiteCode, PartNo, LotNo, MIN(SupplierCode) AS SupplierCode, MIN(PurchaseOrderLineId) AS PurchaseOrderLineId
              FROM #BadTem GROUP BY SiteCode, PartNo, LotNo) AS g
     WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_MaterialLot m
                        WHERE m.SiteCode = g.SiteCode AND m.PartNo = g.PartNo AND m.LotNo = g.LotNo);

    UPDATE cl
       SET MaterialLotId = m.MaterialLotId
      FROM MES.FVN_ComponentLot AS cl
      JOIN #BadTem AS b ON b.ComponentLotId = cl.ComponentLotId
      JOIN MES.FVN_MaterialLot AS m ON m.SiteCode = cl.SiteCode AND m.PartNo = cl.PartNo AND m.LotNo = cl.LotNo;

    IF EXISTS (SELECT 1 FROM MES.FVN_ComponentLot cl JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = cl.MaterialLotId
                WHERE ml.SiteCode <> cl.SiteCode OR ml.PartNo <> cl.PartNo OR ml.LotNo <> cl.LotNo)
        THROW 63109, N'Migration 271: sau khi sua van con tem lech MaterialLot; rollback.', 1;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '271')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('271', N'Component IssueTem resets MaterialLotId OUTPUT on entry; repair tems linked to another part''s MaterialLot');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '271';
GO
