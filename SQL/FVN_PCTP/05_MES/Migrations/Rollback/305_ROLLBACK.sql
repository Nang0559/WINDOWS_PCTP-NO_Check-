/* Rollback 305: bỏ thủ tục/trigger ghép thủ công. Giữ nguyên cột nullable và chứng từ đã ghi (không xóa dữ liệu). */
IF DB_NAME()<>N'FVN_PCTP' THROW 62619,N'Chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_FgLotCombine WHERE DeliverySessionId IS NULL AND Status='OPEN')
    THROW 62618,N'Còn phiếu ghép thủ công OPEN: hủy trước khi rollback.',1;
DROP TRIGGER MES.tr_FVN_DeliveryAllocation_FgManualCombineIssue;
DROP PROCEDURE MES.usp_FVN_FgManualCombine_List;
DROP PROCEDURE MES.usp_FVN_FgManualCombine;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='305';
