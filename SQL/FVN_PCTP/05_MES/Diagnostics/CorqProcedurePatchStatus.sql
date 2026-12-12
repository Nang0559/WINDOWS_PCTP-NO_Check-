/*
 Read-only: which in-place patches (migrations 270, 272, 273) are present in the LIVE procedure texts.
 Every row must say OK (the 275/276 rows only once those migrations are applied). MISSING = a later ALTER PROCEDURE (for example a re-run of 262/264/265/266/268/269) overwrote the patch.
 Fix: 05_MES/Repair/Repair_270_ReapplyProcedurePatches.sql, then migrations 272 and 273 (re-runnable).
*/
SET NOCOUNT ON;
SELECT x.ObjectName, x.Patch, CASE WHEN x.Pos>0 THEN 'OK' ELSE 'MISSING' END AS Status, x.ModifiedAt
FROM
(
    SELECT CONCAT(SCHEMA_NAME(o.schema_id),N'.',o.name) AS ObjectName, c.Patch, CHARINDEX(c.Marker,m.definition) AS Pos, o.modify_date AS ModifiedAt
    FROM sys.objects o
    JOIN sys.sql_modules m ON m.object_id=o.object_id
    JOIN (VALUES
        (N'usp_FVN_CustomerOrderPartRequest_Issue',N'270: transit held at PART (BLOCKED)',N'@ToSlotId=@FromSlotId'),
        (N'usp_FVN_CustomerOrderPartRequest_Issue',N'273: refuse issue while request is held (62730)',N'ImportHoldCode'),
        (N'usp_FVN_CustomerOrderPartIssue_Receive',N'270: project PART -> FG slots into FVN_SlotLot',N'MoveSlotProjection'),
        (N'usp_FVN_CustomerOrderPartIssue_Return',N'270: return PART(BLOCKED) -> PART(AVAILABLE)',N'@FromSlotId=@PartSlot,@ToSlotId=@PartSlot'),
        (N'usp_FVN_CustomerOrderPartRequest_Import',N'272: FG_DIRECT source policy',N'FG_DIRECT'),
        (N'usp_FVN_CustomerOrderPartRequest_Import',N'273: hold requests whose order line is no longer valid',N'ImportHoldCode'),
        (N'usp_FVN_CustomerOrderPartRequest_Queue',N'273: queue shows ImportHoldCode',N'ImportHoldCode'),
        (N'usp_FVN_CustomerOrderPartRequest_Issue',N'275: whole-number issue only (only after migration 275 is applied)',N'THROW 63400,'),
        (N'usp_FVN_CustomerOrderPartRequest_Import',N'276: whole-number order lines only (only after migration 276 is applied)',N'Qty<>FLOOR(Qty)')
    ) c(ProcName,Patch,Marker) ON c.ProcName=o.name
    WHERE o.type=N'P' AND SCHEMA_NAME(o.schema_id)=N'MES'
    UNION ALL
    SELECT N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'270: delivery plan reads FG slots only',
           CHARINDEX(N'fia.AreaCode',m.definition), o.modify_date
    FROM sys.objects o JOIN sys.sql_modules m ON m.object_id=o.object_id
    WHERE o.type=N'P' AND SCHEMA_NAME(o.schema_id)=N'dbo' AND o.name=N'usp_FVN_Delivery_ConfirmStockPlan'
) x
ORDER BY x.ObjectName, x.Patch;

SELECT N'Dong xuat dang chuyen (PENDING/PARTIAL)' AS Item, COUNT(*) AS N FROM MES.FVN_CustomerOrderPartRequestIssueLine WHERE ReceiveStatus IN('PENDING','PARTIAL');
SELECT MigrationVersion, AppliedAtUtc FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('262','264','265','266','268','269','270','272','273','274') ORDER BY MigrationVersion;
