/* Rollback 257: chỉ khi chưa có phiếu hủy và chưa dùng kiểu tem khác FULL. Cột mới được giữ lại. */
SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58810,N'Chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDistribution WHERE Status='CANCELLED')
   OR EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDistributionLine WHERE LabelMode<>'FULL')
    THROW 58811,N'Đã có dữ liệu dùng tính năng 257; không rollback.',1;
DROP PROCEDURE MES.usp_FVN_ProductionOutputDistribution_SaveWithLabels;
DROP PROCEDURE MES.usp_FVN_ProductionOutputDistribution_Cancel;
DROP PROCEDURE MES.usp_FVN_ProductionOutput_ResolveScan;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='257';
GO
