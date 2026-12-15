/* Rollback 290. Từ chối nếu đã có thùng FG tách thật hoặc chứng từ ghép (dữ liệu truy vết). Procedure quét giao đã vá: chạy lại 240 để khôi phục. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61960,N'Chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_FgLotCombine) THROW 61961,N'Đã có chứng từ ghép FG; không rollback để không mất truy vết.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMerge m JOIN MES.FVN_HandlingUnitSplitMergeLine l ON l.SplitMergeId=m.SplitMergeId
          JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=l.HandlingUnitId JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId AND ml.LotType='FG')
    THROW 61962,N'Đã có thùng FG tách thật; không rollback để không làm sai SL thùng.',1;
GO
DROP TRIGGER IF EXISTS MES.tr_FVN_DeliveryAllocation_FgLotCombineIssue;
DROP PROCEDURE IF EXISTS MES.usp_FVN_Delivery_RecordFgLotCombine;
DROP PROCEDURE IF EXISTS MES.usp_FVN_FgLotCombine_Void;
DROP PROCEDURE IF EXISTS MES.usp_FVN_FgHU_LabelData;
DROP PROCEDURE IF EXISTS MES.usp_FVN_FgHU_Get;
DROP PROCEDURE IF EXISTS MES.usp_FVN_FgHU_SplitMulti;
DROP VIEW IF EXISTS MES.vw_FVN_FgCartonBalance;
DROP TABLE IF EXISTS MES.FVN_FgLotCombineLine;
DROP TABLE IF EXISTS MES.FVN_FgLotCombine;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='290';
GO
