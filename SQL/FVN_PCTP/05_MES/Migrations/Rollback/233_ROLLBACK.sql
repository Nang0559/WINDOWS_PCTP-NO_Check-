/*
 Rollback 233: gỡ GHÉP LOT THỦ CÔNG (tem FVNG) và TÁCH TEM NHIỀU PHẦN của linh kiện.

 - Không đụng tới dữ liệu tách thùng đã POSTED (MES.FVN_HandlingUnitSplitMerge*, thùng con, event SPLIT_OUT/SPLIT_IN):
   đó là lineage chuẩn của migration 226 và tồn kho đang dựa trên nó.
 - Bảng tem ghép chỉ là chứng từ giữ chỗ (không ghi tồn): mặc định KHÔNG xóa nếu còn tem OPEN,
   để không làm mất tem đã in đang chờ quét. Đặt @Force = 1 để xóa bất kể.
 Chạy trong FVN_PCTP.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
-- THROW chỉ dừng một batch; NOEXEC ON chặn mọi batch phía sau (không DROP gì) khi điều kiện không đạt.
IF DB_NAME() <> N'FVN_PCTP'
BEGIN
    RAISERROR(N'Rollback 233 may run only in FVN_PCTP.', 16, 1);
    SET NOEXEC ON;
END;
GO
DECLARE @Force bit = 0;
IF @Force = 0
   AND OBJECT_ID(N'MES.FVN_ComponentLotCombine', N'U') IS NOT NULL
   AND EXISTS (SELECT 1 FROM MES.FVN_ComponentLotCombine WHERE Status = 'OPEN')
BEGIN
    RAISERROR(N'Còn tem ghép LOT linh kiện OPEN. Hủy (usp_FVN_ComponentLotCombine_Void) hoặc đặt @Force = 1.', 16, 1);
    SET NOEXEC ON;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentHU_LabelData', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentHU_LabelData;
IF OBJECT_ID(N'MES.usp_FVN_ComponentHU_SplitMulti', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentHU_SplitMulti;
IF OBJECT_ID(N'MES.usp_FVN_ComponentLotCombine_MarkIssued', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLotCombine_MarkIssued;
IF OBJECT_ID(N'MES.usp_FVN_ComponentLotCombine_Void', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLotCombine_Void;
IF OBJECT_ID(N'MES.usp_FVN_ComponentLotCombine_Create', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLotCombine_Create;
IF OBJECT_ID(N'MES.usp_FVN_ComponentLotCombine_Get', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLotCombine_Get;
GO
IF OBJECT_ID(N'MES.tr_FVN_ComponentLotCombineLine_Immutable', N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_ComponentLotCombineLine_Immutable;
GO
IF OBJECT_ID(N'MES.FVN_ComponentLotCombineLine', N'U') IS NOT NULL DROP TABLE MES.FVN_ComponentLotCombineLine;
IF OBJECT_ID(N'MES.FVN_ComponentLotCombine', N'U') IS NOT NULL DROP TABLE MES.FVN_ComponentLotCombine;
GO
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '233';
GO
SELECT CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '233')
            THEN N'233 VẪN CÒN' ELSE N'Đã rollback 233' END AS Result;
GO
SET NOEXEC OFF;
GO
