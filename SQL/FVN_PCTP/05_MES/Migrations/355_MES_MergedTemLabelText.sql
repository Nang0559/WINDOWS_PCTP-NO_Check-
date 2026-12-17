/* 355 - Dữ liệu chữ in cho TEM GHÉP.
   Yêu cầu: tem ghép phải nhận ra được trên nhãn: tiêu đề "TEM GHÉP", mã lô ghép (GH-...) và danh sách "LOT1: 300 | LOT2: 200".
   QR KHÔNG đổi và KHÔNG mang số lượng; số lượng từng LOT lấy từ MES.FVN_HandlingUnitContent.
   Thêm MES.ufn_FVN_HandlingUnitLabelMerge(@HandlingUnitId): trả đúng 1 dòng (MergedLotCode, LotCount, LotListText).
   LotListText chỉ có giá trị khi HU là tem ghép (có MergedLotCode hoặc từ 2 LOT trở lên); tem một LOT trả NULL.
   Không đổi view/thủ tục/dữ liệu hiện có. Cần 349 (MergedLotCode) và 311 (ufn_FVN_FgLotFifoKey). SQL Server 2016 RTM. Rollback: Rollback/355_ROLLBACK.sql. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65600,N'Migration 355 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='349') THROW 65601,N'Cần migration 349 trước 355.',1;
IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'MergedLotCode') IS NULL OR OBJECT_ID(N'MES.ufn_FVN_FgLotFifoKey') IS NULL
    THROW 65602,N'Thiếu cột MergedLotCode hoặc hàm ufn_FVN_FgLotFifoKey.',1;
GO
IF OBJECT_ID(N'MES.ufn_FVN_HandlingUnitLabelMerge',N'IF') IS NOT NULL DROP FUNCTION MES.ufn_FVN_HandlingUnitLabelMerge;
GO
CREATE FUNCTION MES.ufn_FVN_HandlingUnitLabelMerge(@HandlingUnitId bigint)
RETURNS TABLE
AS RETURN
(
    SELECT h.HandlingUnitId,
           h.MergedLotCode,
           ISNULL(x.LotCount,0) AS LotCount,
           CASE WHEN h.MergedLotCode IS NOT NULL OR ISNULL(x.LotCount,0)>1 THEN x.LotListText END AS LotListText
    FROM MES.FVN_HandlingUnit h
    OUTER APPLY
    (
        SELECT COUNT(*) AS LotCount,
               LEFT(STUFF((SELECT N' | '+ml.LotNo+N': '+CONVERT(nvarchar(20),CONVERT(bigint,c.PackedQty))
                           FROM MES.FVN_HandlingUnitContent c
                           JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
                           WHERE c.HandlingUnitId=h.HandlingUnitId AND c.PackedQty>0
                           ORDER BY MES.ufn_FVN_FgLotFifoKey(ml.LotNo),ml.LotNo
                           FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,3,N''),600) AS LotListText
        FROM MES.FVN_HandlingUnitContent c2
        WHERE c2.HandlingUnitId=h.HandlingUnitId AND c2.PackedQty>0
    ) x
    WHERE h.HandlingUnitId=@HandlingUnitId
);
GO
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT SELECT ON OBJECT::MES.ufn_FVN_HandlingUnitLabelMerge TO MES_Operator;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='355')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('355',N'Merged tem label text: MergedLotCode + LOT list per HU');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='355';
GO
