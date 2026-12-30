/* CHI DOC. Chay tren FVN_PCTP_QA roi FVN_PCTP, luu toan bo ket qua. */
SET NOCOUNT ON;
DECLARE @Site nvarchar(30)=N'VN2W', @Part nvarchar(100)=N'2210A-K0S-V003', @Line43 bigint=43;

SELECT DB_NAME() DbName,
 CHARINDEX(N'M438',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOrder_CreateFromPlan'))) Sp_M438,
 CHARINDEX(N'M438',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_BuildProductionLotNo'))) Builder_M438,
 CHARINDEX(N'/*M439*/',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_BuildProductionLotNo'))) Builder_M439;

SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration
WHERE MigrationVersion IN('163','164','168','169','189','254','438','439','440') ORDER BY MigrationVersion;

/* Noi goi builder LOT: kiem tra tung noi truyen ShiftCode/Gear the nao */
SELECT OBJECT_SCHEMA_NAME(object_id) s, OBJECT_NAME(object_id) o,
 CASE WHEN definition LIKE N'%M438%' THEN 1 ELSE 0 END HasM438
FROM sys.sql_modules WHERE definition LIKE N'%usp[_]FVN[_]BuildProductionLotNo%';

/* Cot cua cac bang se seed */
SELECT t.name TableName,c.name ColumnName,TYPE_NAME(c.user_type_id) TypeName,c.max_length,c.is_nullable,
 c.is_identity,c.is_computed,d.definition DefaultDef
FROM sys.tables t JOIN sys.columns c ON c.object_id=t.object_id
LEFT JOIN sys.default_constraints d ON d.object_id=c.default_object_id
WHERE t.schema_id=SCHEMA_ID(N'MES') AND t.name IN(N'FVN_ProductionPartPolicy',N'FVN_ProductionRouting',
 N'FVN_ProductionRoutingStep',N'FVN_LotDefaultGear')
ORDER BY t.name,c.column_id;

SELECT OBJECT_NAME(parent_object_id) TableName,name,definition FROM sys.check_constraints
WHERE OBJECT_NAME(parent_object_id) IN(N'FVN_ProductionRoutingStep',N'FVN_LotDefaultGear',N'FVN_ProductionPartPolicy');

SELECT * FROM MES.FVN_LotDefaultGear WHERE SiteCode=@Site;
SELECT * FROM MES.FVN_ProductionLotCodeMap WHERE SiteCode=@Site;
SELECT * FROM MES.FVN_ProductionLotMachineCodeMap WHERE SiteCode=@Site;
SELECT * FROM MES.FVN_ProductionPartPolicy WHERE SiteCode=@Site AND PartNo=@Part;
SELECT * FROM MES.FVN_ProductionRouting WHERE SiteCode=@Site AND PartNo=@Part;

SELECT l.ProductionPlanLineId,l.ShiftCode,l.ProductionLineCode,l.ProductPartSource,l.PlannedQty,
 ISNULL(l.ProductionDate,p.PlanDate) PlanDate
FROM MES.FVN_ProductionPlanLine l JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId=l.ProductionPlanId
WHERE l.SiteCode=@Site AND l.ProductPartNo=@Part ORDER BY PlanDate,l.ProductionPlanLineId;

/* Loi tiem an 58941: dong 43 phai co demand chua CANCELLED */
SELECT h.ComponentDemandId,h.Status,dl.ComponentPartNo,dl.OperationNo,dl.RequiredQty,dl.UomCode
FROM MES.FVN_ComponentDemandHeader h
LEFT JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandId=h.ComponentDemandId
WHERE h.ProductionPlanLineId=@Line43;

/* BOM header/alternative (53415/53416) */
SELECT h.EngChgLevel,h.BomTypeDb,a.AlternativeNo,h.EffectiveInDate,h.EffectiveOutDate
FROM IFS.FVN_BomHeader h JOIN IFS.FVN_BomAlternative a
 ON a.SiteCode=h.SiteCode AND a.PartNo=h.PartNo AND a.EngChgLevel=h.EngChgLevel AND a.BomTypeDb=h.BomTypeDb
WHERE h.SiteCode=@Site AND h.PartNo=@Part;

SELECT * FROM MES.FVN_ProductionOrder WHERE SiteCode=@Site AND (OrderNo=N'2803' OR ProductPartNo=@Part);
