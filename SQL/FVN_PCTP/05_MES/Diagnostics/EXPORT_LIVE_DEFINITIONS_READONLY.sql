/* EXPORT_LIVE_DEFINITIONS_READONLY - CHỈ ĐỌC. Chạy trong FVN_PCTP trên DB thật (sau 378, trước 379).
   Mục đích: định nghĩa THẬT của module SQL khác với bản chữ trong file migration, vì hơn 100 migration vá định nghĩa bằng
   OBJECT_DEFINITION+REPLACE (350, 352, 353, 370, 377...). Viết lại module từ bản chữ cũ có thể làm mất logic đã vá.
   Kết quả: 1 result set, mỗi module chia thành các đoạn 4000 ký tự (ChunkNo tăng dần) để lưu CSV/Results-to-File không bị cắt.
   Phạm vi = module (proc/function/view/trigger) KHÔNG nằm trong danh sách xóa của 379 mà (a) nhắc tới đối tượng sẽ bị xóa, hoặc
   (b) còn literal QR cũ (FVN-HU:, FVN1|, FVNFG|, FVNWIP|, FVN2|, FVNG|), hoặc (c) nằm trong danh sách viết lại của docs/LABEL_STANDARD_SQL_AUDIT.md §3.
   Không ghi, không tạo bảng; dùng bảng tạm. */
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 66800,N'Chỉ chạy trong FVN_PCTP.',1;
CREATE TABLE #Drop(Bare sysname NOT NULL PRIMARY KEY);
INSERT #Drop(Bare) VALUES
        (N'FVN_ComponentLotCombine'),
        (N'FVN_ComponentLotCombineLine'),
        (N'FVN_DeliveryGhepLotPrintTmp'),
        (N'FVN_FgLotCombine'),
        (N'FVN_FgLotCombineLine'),
        (N'FVN_MergedLot'),
        (N'FVN_MergedLotSeq'),
        (N'FVN_QrPrefix'),
        (N'FVN_QrPrefixChangeLog'),
        (N'tr_FVN_ComponentLotCombineLine_Immutable'),
        (N'tr_FVN_ComponentLotCombine_LegacyGuard'),
        (N'tr_FVN_ComponentLotCombine_Retired'),
        (N'tr_FVN_DeliveryAllocation_FgLotCombineIssue'),
        (N'tr_FVN_DeliveryAllocation_FgManualCombineIssue'),
        (N'tr_FVN_FgLotCombine_LegacyGuard'),
        (N'tr_FVN_HandlingUnitMaterialEvent_CombineHold'),
        (N'tr_FVN_HuFeatureFlag_LegacyModeLocked'),
        (N'tr_FVN_HuSplitMerge_LegacyGuard'),
        (N'tr_FVN_MaterialLot_NoMergedPrefix'),
        (N'tr_FVN_MergedLot_NoRealLotClash'),
        (N'trg_FVN_FgLotCombineLine_LotPlanHold'),
        (N'ufn_FVN_BuildTemQr'),
        (N'ufn_FVN_HandlingUnitLabelMerge'),
        (N'ufn_FVN_QrKind'),
        (N'usp_FVN_ComponentHU_LabelData'),
        (N'usp_FVN_ComponentHU_Merge'),
        (N'usp_FVN_ComponentHU_Split'),
        (N'usp_FVN_ComponentHU_SplitMulti'),
        (N'usp_FVN_ComponentLotCombine_Create'),
        (N'usp_FVN_ComponentLotCombine_Get'),
        (N'usp_FVN_ComponentLotCombine_MarkIssued'),
        (N'usp_FVN_ComponentLotCombine_Void'),
        (N'usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit'),
        (N'usp_FVN_ComponentLot_IssueTem'),
        (N'usp_FVN_ComponentLot_NextTemNo'),
        (N'usp_FVN_ComponentLot_SyncTemHandlingUnit'),
        (N'usp_FVN_ComponentTem_Split'),
        (N'usp_FVN_Delivery_FgCombinePicks'),
        (N'usp_FVN_Delivery_FgCombinePlan'),
        (N'usp_FVN_Delivery_RecordFgLotCombine'),
        (N'usp_FVN_Delivery_StageGhepLotPrint'),
        (N'usp_FVN_FgCombine_Pick'),
        (N'usp_FVN_FgCombine_Targets'),
        (N'usp_FVN_FgHU_SplitMulti'),
        (N'usp_FVN_FgLotCombine_CartonQrs'),
        (N'usp_FVN_FgLotCombine_MarkPrinted'),
        (N'usp_FVN_FgLotCombine_ReleaseSession'),
        (N'usp_FVN_FgLotCombine_SetPrintQr'),
        (N'usp_FVN_FgLotCombine_Void'),
        (N'usp_FVN_FgManualCombine'),
        (N'usp_FVN_FgManualCombine_List'),
        (N'usp_FVN_HandlingUnit_AllocateQr'),
        (N'usp_FVN_HandlingUnit_ReclassifyLegacy'),
        (N'usp_FVN_HandlingUnit_SetLegacyTransformMode'),
        (N'usp_FVN_LabelPrint_RegisterLegacyComponentCombine'),
        (N'usp_FVN_MergedLot_Issue'),
        (N'usp_FVN_QrPrefix_SetEmit'),
        (N'usp_FVN_Report_MergeLotLabel'),
        (N'usp_FVN_Report_SplitLotLabel'),
        (N'usp_FVN_Tem_NextTemNo'),
        (N'vw_FVN_FgLotRegister'),
        (N'vw_FVN_HandlingUnitLegacyEvidence'),
        (N'vw_FVN_LotTemLedger');
CREATE TABLE #Explicit(Bare sysname NOT NULL PRIMARY KEY);
INSERT #Explicit(Bare) VALUES
        (N'usp_FVN_Delivery_MergeLot'),(N'usp_FVN_Delivery_TakeLotAndMerge'),(N'usp_FVN_Delivery_RecordHuMerge'),
        (N'usp_FVN_ProductionOutput_PackageBuild'),(N'usp_FVN_Delivery_ScanAndAllocate'),(N'usp_FVN_Delivery_ScanMultiLotHandlingUnit'),
        (N'usp_FVN_HandlingUnit_Phase1Activate'),(N'usp_FVN_HandlingUnit_ResolveQr'),(N'usp_FVN_ProductionLabel_Prepare'),
        (N'usp_FVN_ComponentPallet_Lots');
CREATE TABLE #Hit(ObjectId int NOT NULL PRIMARY KEY,Why nvarchar(400) NOT NULL);
INSERT #Hit(ObjectId,Why)
SELECT o.object_id,
       LEFT(CONCAT(CASE WHEN e.Bare IS NOT NULL THEN N'EXPLICIT; ' ELSE N'' END,
                   CASE WHEN dp.Refs IS NOT NULL THEN N'REFS: '+dp.Refs+N'; ' ELSE N'' END,
                   CASE WHEN m.definition LIKE N'%FVN-HU:%' OR m.definition LIKE N'%FVN1|%' OR m.definition LIKE N'%FVNFG|%'
                          OR m.definition LIKE N'%FVNWIP|%' OR m.definition LIKE N'%FVN2|%' OR m.definition LIKE N'%FVNG|%'
                        THEN N'LITERAL_OLD_QR' ELSE N'' END),400)
FROM sys.objects o
JOIN sys.sql_modules m ON m.object_id=o.object_id
LEFT JOIN #Explicit e ON e.Bare=o.name
OUTER APPLY (SELECT STUFF((SELECT N','+d.Bare FROM #Drop d
                           WHERE CHARINDEX(d.Bare,m.definition)>0 AND d.Bare<>o.name
                           ORDER BY d.Bare FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,1,N'') AS Refs) dp
WHERE o.is_ms_shipped=0 AND o.type IN('P','FN','IF','TF','V','TR')
  AND o.name NOT IN(SELECT Bare FROM #Drop)
  AND o.name NOT LIKE N'usp[_]FVN[_]QrCutover[_]%' AND o.name NOT IN(N'ufn_FVN_QrV3Check',N'tr_FVN_HandlingUnit_QrV3Only')
  AND (e.Bare IS NOT NULL OR dp.Refs IS NOT NULL
       OR m.definition LIKE N'%FVN-HU:%' OR m.definition LIKE N'%FVN1|%' OR m.definition LIKE N'%FVNFG|%'
       OR m.definition LIKE N'%FVNWIP|%' OR m.definition LIKE N'%FVN2|%' OR m.definition LIKE N'%FVNG|%');

/* 1) Tổng quan: module nào, vì sao */
SELECT SCHEMA_NAME(o.schema_id)+N'.'+o.name AS ModuleName,o.type_desc,h.Why,LEN(m.definition) AS DefinitionLength
FROM #Hit h JOIN sys.objects o ON o.object_id=h.ObjectId JOIN sys.sql_modules m ON m.object_id=o.object_id
ORDER BY ModuleName;

/* 2) Định nghĩa đầy đủ theo đoạn 4000 ký tự */
;WITH n AS (SELECT TOP(2000) ROW_NUMBER() OVER(ORDER BY (SELECT 1)) AS i FROM sys.all_columns)
SELECT SCHEMA_NAME(o.schema_id)+N'.'+o.name AS ModuleName,n.i AS ChunkNo,SUBSTRING(m.definition,(n.i-1)*4000+1,4000) AS DefinitionChunk
FROM #Hit h JOIN sys.objects o ON o.object_id=h.ObjectId JOIN sys.sql_modules m ON m.object_id=o.object_id
JOIN n ON n.i<=(LEN(m.definition)+3999)/4000
ORDER BY ModuleName,ChunkNo;

/* 3) Module dạng động mà file migration không có CREATE tĩnh (không thấy khi phân tích file) */
SELECT SCHEMA_NAME(o.schema_id)+N'.'+o.name AS ModuleName,o.type_desc,o.modify_date
FROM sys.objects o WHERE o.is_ms_shipped=0 AND o.type IN('P','FN','IF','TF','V','TR')
  AND (o.name LIKE N'%MergeLot%' OR o.name LIKE N'%TakeLotAndMerge%' OR o.name LIKE N'%ProductionLabel_Prepare%' OR o.name LIKE N'%Ghep%')
ORDER BY ModuleName;

/* 4) Cột và khóa ngoại tham chiếu tới bảng sẽ bị xóa (để quyết định xóa cột cùng bảng) */
SELECT SCHEMA_NAME(pt.schema_id)+N'.'+pt.name AS ParentTable,f.name AS ForeignKeyName,
       SCHEMA_NAME(rt.schema_id)+N'.'+rt.name AS ReferencedTable
FROM sys.foreign_keys f JOIN sys.tables pt ON pt.object_id=f.parent_object_id JOIN sys.tables rt ON rt.object_id=f.referenced_object_id
WHERE rt.name IN(SELECT Bare FROM #Drop) AND pt.name NOT IN(SELECT Bare FROM #Drop)
ORDER BY ParentTable,ForeignKeyName;
