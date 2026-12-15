/*
 Migration 316 - hoàn thiện sổ reader HU nhiều LOT cho cổng ALLOW_FG (không bật chế độ nào, không đổi dữ liệu nghiệp vụ).
  1. Đăng ký 6 thủ tục thành phẩm đang đọc / ghi HU nhưng chưa có trong sổ (phạm vi FG, REVIEW):
     usp_FVN_FgHU_Get, usp_FVN_FgHU_LabelData (311), usp_FVN_FgCombine_Pick, usp_FVN_FgCombine_Targets (312),
     usp_FVN_Delivery_ScanAndAllocate, usp_FVN_Delivery_ScanMultiLotHandlingUnit (312/314).
     Trước đây cổng ALLOW_FG chỉ kiểm các dòng đã đăng ký nên không chặn vì chúng.
  2. Hạ usp_FVN_HandlingUnitOperation_Post từ MULTILOT_READY về REVIEW: bằng chứng cũ chỉ là đọc code 302, chưa có kiểm thử trên DB.
  3. Chứng cứ cấu trúc cho 3 reader nhập kho sản xuất + Phase1Activate: HU là thùng sản xuất (FVN_ProductionOutputCarton) không bao giờ được
     nhiều LOT (hai trigger mới, bất kể chế độ) -> các reader này chỉ đọc HU qua FVN_ProductionOutputCarton nên NOT_USED.
 Cần 313. THROW 61600-61619. SQL Server 2016 RTM, không CREATE OR ALTER. Chưa chạy thử trên SQL Server. Rollback: Rollback/316_ROLLBACK.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61600,N'Migration 316 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='313') THROW 61601,N'Cần migration 313 trước 316.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='316') THROW 61602,N'Migration 316 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotReader',N'U') IS NULL OR COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotReader',N'ReaderScope') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_MultiLotReaderSet',N'P') IS NULL OR OBJECT_ID(N'MES.FVN_ProductionOutputCarton',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U') IS NULL
    THROW 61603,N'Thiếu đối tượng nền của 313 (sổ reader có ReaderScope, ReaderSet, bảng thùng sản xuất).',1;
IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputCarton ct JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=ct.HandlingUnitId
          GROUP BY ct.HandlingUnitId HAVING COUNT(DISTINCT c.HandlingUnitContentId)>1)
    THROW 61604,N'Đã có thùng sản xuất nhiều LOT; xử lý dữ liệu trước khi áp trigger 316.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;

    INSERT MES.FVN_HandlingUnitMultiLotReader(ReaderName,ReaderGroup,Status,Evidence,UpdatedBy,ReaderScope)
    SELECT v.ReaderName,'B','REVIEW',NULL,N'MIGRATION-316','FG'
    FROM (VALUES
        (N'MES.usp_FVN_FgHU_Get'),(N'MES.usp_FVN_FgHU_LabelData'),
        (N'MES.usp_FVN_FgCombine_Pick'),(N'MES.usp_FVN_FgCombine_Targets'),
        (N'MES.usp_FVN_Delivery_ScanAndAllocate'),(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit')
    ) v(ReaderName)
    WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotReader r WHERE r.ReaderName=v.ReaderName);

    IF OBJECT_ID(N'MES.tr_FVN_ProdOutCarton_NoMultiLot',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_ProdOutCarton_NoMultiLot;
    EXEC(N'CREATE TRIGGER MES.tr_FVN_ProdOutCarton_NoMultiLot ON MES.FVN_ProductionOutputCarton AFTER INSERT,UPDATE AS
    BEGIN
        SET NOCOUNT ON;
        IF EXISTS(SELECT 1 FROM inserted i JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=i.HandlingUnitId
                  GROUP BY i.HandlingUnitId HAVING COUNT(DISTINCT c.HandlingUnitContentId)>1)
            THROW 61610,N''HU nhiều LOT không được là thùng sản xuất (FVN_ProductionOutputCarton).'',1;
    END;');

    IF OBJECT_ID(N'MES.tr_FVN_HUContent_NoMultiLotProdCarton',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_HUContent_NoMultiLotProdCarton;
    EXEC(N'CREATE TRIGGER MES.tr_FVN_HUContent_NoMultiLotProdCarton ON MES.FVN_HandlingUnitContent AFTER INSERT,UPDATE AS
    BEGIN
        SET NOCOUNT ON;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent c
                  JOIN (SELECT DISTINCT HandlingUnitId FROM inserted) i ON i.HandlingUnitId=c.HandlingUnitId
                  JOIN MES.FVN_ProductionOutputCarton ct ON ct.HandlingUnitId=c.HandlingUnitId
                  GROUP BY c.HandlingUnitId HAVING COUNT(DISTINCT c.HandlingUnitContentId)>1)
            THROW 61611,N''Thùng sản xuất (FVN_ProductionOutputCarton) không được có nhiều dòng LOT.'',1;
    END;');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
IF OBJECT_ID(N'MES.tr_FVN_ProdOutCarton_NoMultiLot',N'TR') IS NULL OR OBJECT_ID(N'MES.tr_FVN_HUContent_NoMultiLotProdCarton',N'TR') IS NULL
    THROW 61605,N'Phần trigger của 316 chưa áp dụng.',1;
EXEC MES.usp_FVN_HandlingUnit_MultiLotReaderSet N'MES.usp_FVN_HandlingUnitOperation_Post','REVIEW',N'Hạ từ READY (316): bằng chứng cũ chỉ là đọc code 302. Cần kiểm thử tích hợp trên DB (ghi sổ SPLIT/MERGE nhiều LOT, gọi lại cùng khóa, hai người cùng ghi sổ) rồi chấm lại READY.',N'MIGRATION-316';
EXEC MES.usp_FVN_HandlingUnit_MultiLotReaderSet N'MES.vw_FVN_ProductionOutputPackagePrint','NOT_USED',N'CẤU TRÚC (316): view đọc HU chỉ qua FVN_ProductionOutputCarton; HU nhiều LOT không thể là thùng sản xuất (trigger tr_FVN_ProdOutCarton_NoMultiLot 61610, tr_FVN_HUContent_NoMultiLotProdCarton 61611).',N'MIGRATION-316';
EXEC MES.usp_FVN_HandlingUnit_MultiLotReaderSet N'MES.vw_FVN_ProductionOutputReceiptStatus','NOT_USED',N'CẤU TRÚC (316): view đọc HU chỉ qua FVN_ProductionOutputCarton; HU nhiều LOT không thể là thùng sản xuất (trigger tr_FVN_ProdOutCarton_NoMultiLot 61610, tr_FVN_HUContent_NoMultiLotProdCarton 61611).',N'MIGRATION-316';
EXEC MES.usp_FVN_HandlingUnit_MultiLotReaderSet N'MES.usp_FVN_ProductionOutput_ReceiptClaim','NOT_USED',N'CẤU TRÚC (316): thủ tục đọc HU chỉ qua FVN_ProductionOutputCarton; HU nhiều LOT không thể là thùng sản xuất (trigger tr_FVN_ProdOutCarton_NoMultiLot 61610, tr_FVN_HUContent_NoMultiLotProdCarton 61611).',N'MIGRATION-316';
EXEC MES.usp_FVN_HandlingUnit_MultiLotReaderSet N'MES.usp_FVN_HandlingUnit_Phase1Activate','NOT_USED',N'CẤU TRÚC (316): bật HU nhiều LOT cần Phase 1 ACTIVE; Phase1Activate thoát sớm khi đã ACTIVE (không đọc nội dung HU); trước ACTIVE nó đã chặn HU nhiều LOT (60083).',N'MIGRATION-316';
GO
IF (SELECT COUNT(*) FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderName IN
        (N'MES.usp_FVN_FgHU_Get',N'MES.usp_FVN_FgHU_LabelData',N'MES.usp_FVN_FgCombine_Pick',N'MES.usp_FVN_FgCombine_Targets',
         N'MES.usp_FVN_Delivery_ScanAndAllocate',N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit'))<>6
   OR (SELECT COUNT(*) FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderName=N'MES.usp_FVN_HandlingUnitOperation_Post' AND Status='REVIEW')<>1
   OR (SELECT COUNT(*) FROM MES.FVN_HandlingUnitMultiLotReader WHERE Status='NOT_USED' AND UpdatedBy=N'MIGRATION-316')<>4
    THROW 61606,N'Sổ reader chưa đúng sau 316; không ghi nhận migration. Sửa lỗi ở các batch trên rồi chạy lại cả file.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='316')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('316',N'Sổ reader HU nhiều LOT: thêm 6 thủ tục FG, hạ Post về REVIEW, chứng cứ cấu trúc cho thùng sản xuất');
GO
SELECT ReaderScope,Status,COUNT_BIG(*) AS ReaderCount FROM MES.FVN_HandlingUnitMultiLotReader GROUP BY ReaderScope,Status ORDER BY ReaderScope,Status;
GO
