/* OPS_PREFLIGHT_WIP_FG_READONLY - CHỈ ĐỌC. Chạy TRƯỚC khi bật FVNWIP / FVNFG bằng OPS_ENABLE_NEW_TEM_PREFIX.sql.
   Không đổi dữ liệu, không ghi sổ. Kết quả: các bảng PASS/FAIL; chỉ bật khi mọi dòng bắt buộc = PASS.
   Trả lời 3 câu: (1) 348..356 đã chạy chưa (đặc biệt 353 cho FG); (2) trạng thái công tắc từng loại; (3) còn reader/writer nào chưa đọc được tiền tố mới. */
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 65700,N'Chỉ chạy trong FVN_PCTP.',1;

SELECT N'1. Migration' AS Section, v.V AS Version,
       CASE WHEN m.MigrationVersion IS NULL THEN N'FAIL - chưa chạy' ELSE N'PASS' END AS Result,
       CASE v.V WHEN '353' THEN N'BẮT BUỘC cho FG (QR tem thùng sản xuất)' WHEN '355' THEN N'nhãn TEM GHÉP FG' WHEN '356' THEN N'nhãn TEM GHÉP linh kiện' ELSE N'bắt buộc' END AS Note
FROM (VALUES('348'),('349'),('350'),('351'),('352'),('353'),('354'),('355'),('356')) v(V)
LEFT JOIN MES.FVN_SchemaMigration m ON m.MigrationVersion=v.V
ORDER BY v.V;

SELECT N'2. Công tắc tiền tố' AS Section, Kind, Prefix, IsLegacy, IsEmitted,
       CASE WHEN Kind='COMPONENT' AND IsLegacy=0 AND IsEmitted=0 THEN N'FAIL - WIP/FG chỉ bật sau COMPONENT'
            ELSE N'INFO' END AS Result
FROM dbo.FVN_QrPrefix ORDER BY Kind,IsLegacy;

SELECT N'3. FVN2| không bị cấp lại' AS Section,
       CASE WHEN EXISTS(SELECT 1 FROM dbo.FVN_QrPrefix WHERE Prefix=N'FVN2|' AND Kind<>'PALLET_PROCESS') THEN N'FAIL' ELSE N'PASS' END AS Result;

SELECT N'4. Reader còn hard-code FVN-HU: chưa vá' AS Section, s.name+N'.'+o.name AS ModuleName, N'FAIL' AS Result
FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id JOIN sys.schemas s ON s.schema_id=o.schema_id
WHERE m.definition LIKE N'%FVN-HU:%' AND m.definition NOT LIKE N'%/* 351 */%' AND m.definition NOT LIKE N'%/* 352 */%'
  AND m.definition NOT LIKE N'%FVNFG|%'
  AND o.name NOT IN(N'usp_FVN_HandlingUnitOperation_CreateOutput',N'usp_FVN_ComponentLot_SyncTemHandlingUnit',N'usp_FVN_HandlingUnit_AllocateQr',
                    N'usp_FVN_HandlingUnit_Create',N'usp_FVN_ComponentTem_Split',N'usp_FVN_FgHU_SplitMulti',
                    N'usp_FVN_ComponentHU_Split',N'usp_FVN_ComponentHU_Merge',N'usp_FVN_ComponentHU_SplitMulti',N'usp_FVN_FgManualCombine');

SELECT N'5. Module chứa tiền tố mới nhưng thiếu dấu vá' AS Section, N'usp_FVN_ComponentHU_LabelData' AS ModuleName,
       CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_LabelData',N'P')) LIKE N'%/* 356 */%' THEN N'PASS' ELSE N'FAIL - cần 356' END AS Result;

SELECT N'6. Cờ HU' AS Section, FlagCode, FlagValue,
       CASE WHEN FlagCode='MULTILOT_HU_MODE' AND FlagValue NOT IN('ALLOW','ALLOW_FG') THEN N'INFO - ghép khác LOT chưa mở' ELSE N'INFO' END AS Note
FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode IN('MULTILOT_HU_MODE','LEGACY_HU_TRANSFORM_MODE');

SELECT N'7. Phase 1' AS Section, PhaseStatus FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1;

SELECT N'8. Trùng mã lô ghép với LotNo thật' AS Section, COUNT(*) AS Conflicts,
       CASE WHEN COUNT(*)=0 THEN N'PASS' ELSE N'FAIL' END AS Result
FROM MES.FVN_MergedLot g JOIN MES.FVN_MaterialLot ml ON ml.LotNo=g.MergedLotCode;

SELECT N'9. HU trùng (lô, STT) cùng loại tem' AS Section, COUNT(*) AS Duplicates,
       CASE WHEN COUNT(*)=0 THEN N'PASS' ELSE N'FAIL' END AS Result
FROM (SELECT QrPayload FROM MES.FVN_HandlingUnit WHERE QrPayload IS NOT NULL GROUP BY QrPayload HAVING COUNT(*)>1) d;
GO
