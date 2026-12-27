/* Chỉ đọc. Kiểm tra hai file từng bị trùng số (337, 354) đã thực sự chạy trên DB này chưa. */
SET NOCOUNT ON;
SELECT N'337A kế hoạch MANUAL' AS Migration,
       CASE WHEN OBJECT_ID(N'MES.usp_FVN_GenerateManualComponentDemand',N'P') IS NULL THEN N'CHƯA CHẠY' ELSE N'ĐÃ CHẠY' END AS Result
UNION ALL
SELECT N'354A TemNext sargable',
       CASE WHEN CHARINDEX(N'/* 354: lọc thô',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Tem_NextTemNo',N'P')),N''))>0
            THEN N'ĐÃ CHẠY' ELSE N'CHƯA CHẠY' END;
SELECT MigrationVersion, MigrationName, AppliedAtUtc
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion IN('218','218A','220','230','230A','337','337A','354','354A')
ORDER BY MigrationVersion;

/* Số gốc bị file còn lại (nay mang hậu tố) ghi mất: file dưới đây CHƯA chắc đã chạy, cần chạy tay một lần.
   Không có dòng nào = ổn. */
SELECT MigrationVersion, MigrationName,
       CASE MigrationVersion WHEN '218' THEN N'218_MES_FgFlowAllOrderSources.sql'
                             WHEN '337' THEN N'337_MES_ComponentPoTemListShowsPreIssuedTag.sql'
                             ELSE N'354_MES_RegisterMergedComponentQrPrefix.sql' END AS RunManually
FROM MES.FVN_SchemaMigration
WHERE (MigrationVersion='218' AND MigrationName LIKE N'Giao DB%')
   OR (MigrationVersion='337' AND MigrationName LIKE N'MANUAL%')
   OR (MigrationVersion='354' AND MigrationName LIKE N'Tem_NextTemNo%');
