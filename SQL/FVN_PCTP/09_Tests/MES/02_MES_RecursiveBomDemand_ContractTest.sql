/*
 Contract test for migrations 189 / 190 (read-only). Run in a disposable FVN_PCTP copy after applying 190.
 It checks that the objects exist and that the procedure bodies contain the rules, NOT that the rules compute correctly:
 behaviour tests need a fixture database and are listed at the bottom as the cases still to be implemented.
*/
SET NOCOUNT ON;
DECLARE @Fail TABLE (Check_ nvarchar(200));
DECLARE @Gen nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemand'));
DECLARE @Cfp nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOrder_CreateFromPlan'));

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '190') INSERT @Fail VALUES (N'migration 190 not registered');
IF OBJECT_ID(N'MES.FVN_ProductionBomTypeConfig', N'U') IS NULL INSERT @Fail VALUES (N'MES.FVN_ProductionBomTypeConfig missing');
IF OBJECT_ID(N'MES.fn_FVN_ComponentDemandLineShortage', N'IF') IS NULL INSERT @Fail VALUES (N'shortage function missing');
IF OBJECT_ID(N'MES.vw_FVN_ComponentDemandPolicyDrift', N'V') IS NULL INSERT @Fail VALUES (N'policy drift view missing');
IF COL_LENGTH(N'MES.FVN_ProductionOrderMaterial', N'VirtualParentPartNo') IS NULL INSERT @Fail VALUES (N'VirtualParentPartNo column missing');
IF COL_LENGTH(N'MES.FVN_ProductionOrderMaterial', N'VirtualOperationNo') IS NULL INSERT @Fail VALUES (N'VirtualOperationNo column missing');
IF COL_LENGTH(N'MES.FVN_ProductionOrderMaterial', N'ComponentDemandLineId') IS NULL INSERT @Fail VALUES (N'ComponentDemandLineId column missing');

IF @Gen NOT LIKE N'%58931%' OR @Gen NOT LIKE N'%58932%' OR @Gen NOT LIKE N'%58933%' OR @Gen NOT LIKE N'%58934%' OR @Gen NOT LIKE N'%58935%'
   INSERT @Fail VALUES (N'generator lost a 189 guard (58931-58935)');
IF @Gen NOT LIKE N'%58936%' OR @Gen NOT LIKE N'%58937%' INSERT @Fail VALUES (N'generator lacks 190 guards 58936 / 58937');
IF @Gen NOT LIKE N'%FVN_ProductionBomTypeConfig%' INSERT @Fail VALUES (N'generator does not use the MAKE BOM-type config');
IF @Gen LIKE N'%AltCount >= 1 OR OutputLotType IS NOT NULL%' INSERT @Fail VALUES (N'generator still has the 189 "any BOM => MAKE" rule');
IF @Cfp NOT LIKE N'%FVN_ComponentDemandExpansion%' OR @Cfp NOT LIKE N'%58941%' INSERT @Fail VALUES (N'CreateFromPlan does not read the demand expansion');
IF @Cfp LIKE N'%IFS.FVN_BomComponent c%' INSERT @Fail VALUES (N'CreateFromPlan still builds materials from the single-level BOM');

IF EXISTS (SELECT 1 FROM MES.FVN_ProductionOrderMaterial m WHERE m.VirtualParentPartNo IS NOT NULL AND m.VirtualOperationNo IS NULL AND m.ComponentDemandLineId IS NOT NULL)
   PRINT N'INFO: some virtual-child material rows have no VirtualOperationNo (the virtual parent node has no OperationNo in its BOM).';

SELECT CASE WHEN EXISTS (SELECT 1 FROM @Fail) THEN 'FAIL' ELSE 'PASS' END AS Result;
SELECT Check_ FROM @Fail;

/* Behaviour cases still to be implemented on a fixture DB (IFS BOM rows + plan line + policy), each asserting demand lines / expansion / order materials:
   1 A->B(TRACKED)                : B = MAKE/WIP line, B children not exploded, order has a row for B.
   2 A->B(VIRTUAL)                : no line for B; LK1 BUY/PART; order has LK1 with VirtualParentPartNo=B, VirtualOperationNo=B's op in A; no row for B.
   3 A->B(VIRTUAL)->C(TRACKED)    : C = MAKE line, regular children of B = BUY lines.
   4 BOM cycle                    : error 58935.        5 depth > 10 : error 58934.
   6 VIRTUAL without BOM          : error 58931.        7 VIRTUAL with 2 alternatives : error 58932.
   8 same part under two branches : same mode -> quantities summed; MAKE vs BUY -> error 58937.
   9 purchased part that has a BOM, no policy, BomTypeDb not in config : BUY. With IsMakeBom=1 or explicit TRACKED policy : MAKE.
  10 leaf without IFS inventory part row : error 58936.
  11 plan line without demand -> CreateFromPlan error 58941; demand without expansion (pre-189) -> one row per demand line. */
