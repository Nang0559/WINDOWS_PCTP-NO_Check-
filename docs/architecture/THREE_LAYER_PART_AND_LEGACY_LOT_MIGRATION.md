# Three-layer part identity and legacy 20-character production LOT

## Required identity contract

- IFS.FVN_InventoryPart.PartNo is the factory Inventory Part. It is the only key for stock, Slot/SlotLot, material lots, production plans/orders, BOM parent/components and inventory transactions.
- IFS.FVN_SalesPart.CatalogNo is the company's Sales Part. It links to its default factory Inventory Part through InventoryPartNo; sales UoM/conversion belongs here.
- IFS.FVN_SalesPartCrossReference.CustomerPartNo is the customer's item code, scoped by SiteCode + CustomerNo, and resolves to CatalogNo.
- QR/label payload may display customer and sales codes, but a printed customer code must never become a stock/BOM/production PartNo.

## Correct the product structure

The production structure is an IFS BOM. Its header PartNo and component ComponentPartNo must be IFS Inventory Part numbers for the relevant Site. Do not rebuild a BOM keyed directly by a customer part.

After migration 120, run:

```sql
SELECT *
FROM MES.vw_FVN_BomInventoryPartAudit
WHERE IsInventoryPart = 0
ORDER BY SiteCode, ReferenceKind, ReferencedCode;
```

Review SuggestedInventoryPartNo only as a hint when the raw code equals an IFS Sales Part CatalogNo. If the old structure used customer part numbers, also query:

```sql
SELECT *
FROM MES.vw_FVN_BomCustomerPartCandidateAudit
WHERE CandidateStatus <> 'UNIQUE_FACTORY_PART_CANDIDATE'
   OR CandidateInventoryPartCount = 1
ORDER BY SiteCode, ReferenceKind, ReferencedCode;
```

UniqueCandidateInventoryPartNo is only a candidate; CustomerCount and CandidateInventoryPartCount must be reviewed. The BOM itself has no customer context, so an ambiguous customer code cannot be automatically converted. Correct the source BOM in IFS to use the actual Inventory Part; then re-sync BOM_HEADER, BOM_ALTERNATIVE, and BOM_COMPONENT. Never update the IFS mirror tables manually and never resolve an ambiguous customer code with MIN/TOP 1.

Production plan ProductPartNo must likewise contain the factory Inventory Part. CustomerPartNo and CatalogNo are separate order/label fields.

## Preserve the legacy LOT item segment

Migration 120 introduces MES.FVN_ProductionLotItemCodeMap. This is a controlled historical mapping:

SiteCode + Inventory Part -> LegacyItemId5

The LegacyItemId5 value must be the exact five-digit ItemId segment from old BRAVO LOTs, including leading zeroes. Do not generate it from the new customer part, Sales Part, or Inventory Part string.

Use this query to find missing mappings:

```sql
SELECT ip.SiteCode, ip.PartNo, ip.Description
FROM IFS.FVN_InventoryPart ip
LEFT JOIN MES.FVN_ProductionLotItemCodeMap m
  ON m.SiteCode=ip.SiteCode AND m.PartNo=ip.PartNo
WHERE m.PartNo IS NULL
ORDER BY ip.SiteCode, ip.PartNo;
```

Configure each verified historical mapping:

```sql
EXEC MES.usp_FVN_ProductionLotItemCodeMap_Save
    @SiteCode = N'SWARM',
    @PartNo = N'<factory Inventory Part>',
    @LegacyItemId5 = '01234',
    @Reason = N'Preserved BRAVO ItemId segment from historical LOT',
    @UserName = N'<operator>';
```

Replace the example Site, factory PartNo, ItemId5 and operator with verified values. The procedure rejects duplicate historical ItemId5 values within a Site and requires the Inventory Part to exist in IFS.

Review the configuration:

```sql
SELECT *
FROM MES.vw_FVN_ProductionLotItemCodeMapAdmin
ORDER BY SiteCode, PartNo;
```

Configure the final four-character machine segment from old LOT samples (after the production-line LOT map is configured):

```sql
EXEC MES.usp_FVN_ProductionLotMachineCodeMap_Save
    @SiteCode=N'SWARM',
    @LotLineCode='001',
    @DepartmentCode='PD-2',
    @MachineCode4='0007',
    @IsActive=1,
    @Reason=N'Preserve machine segment from legacy 20-char LOT',
    @UserName=N'<operator>';

SELECT *
FROM MES.vw_FVN_ProductionLotMachineCodeMapAdmin
ORDER BY SiteCode, LotLineCode, DepartmentCode;
```

Replace the sample line, department lookup key, machine code and operator with values confirmed from the legacy LOT format. MachineCode4 is the exact last four characters of the old production LOT.

## 20-character LOT format

The existing repository's production LOT contract is:

YYMMDD + ItemId5(5) + Shift(2) + LotLine(3) + MachineCode(4)

Total: 6 + 5 + 2 + 3 + 4 = 20.

Migration 120 restores/defines the MES.usp_FVN_BuildProductionLotNo contract used by production LOT creation and label generation. It fails closed if the Site + Inventory Part historical ItemId5 mapping is missing.

The current production-line setup still supplies DepartmentCode as a lookup key. Migration 120 resolves that key together with SiteCode + LotLineCode to a separate, explicitly configured MachineCode4; the final LOT segment is MachineCode4, not DepartmentCode.

## Deployment and verification

1. Confirm migrations 106 and 119 are applied.
2. Review actual IFS ActivePart values before migration 120:

```sql
SELECT ActivePart, SalesPartStatus, COUNT(*) AS RowCount
FROM IFS.FVN_SalesPart
GROUP BY ActivePart, SalesPartStatus
ORDER BY ActivePart, SalesPartStatus;
```

Migration 120 permits known affirmative ActivePart values (Y, YES, 1, TRUE, ACTIVE) and rejects known inactive SalesPartStatus values. Unknown/null ActivePart is intentionally not selectable. If the source IFS environment uses a different affirmative code, verify it with the IFS administrator and adjust the allow-list before production deployment.

3. Apply migration 120 in FVN_PCTP.
4. Re-sync Inventory Part, Sales Part, Sales Part Cross Reference, and BOM entities for each Site.
5. Correct BOM references flagged by MES.vw_FVN_BomInventoryPartAudit at IFS source.
6. Load verified legacy ItemId5 mappings.
7. Verify generated LOTs against several historical 20-character LOTs before production label printing.

Do not mass-update existing LOTs, STOCKTP, SlotLot, or genealogy keys to new customer/Sales Part codes. Existing LOT identity is preserved; only its factory Inventory Part association is normalized.

## Delivery cutover note

The application now defaults to PctpDeliveryConfirmEngine=SP and routes the normal CapNhapKho confirmation through dbo.usp_FVN_Delivery_ConfirmStock. The old Usp_Qrcode_Update_Stock*, CapNhapKhoHTN and CapNhapKhoSP stock-deduction fallback is disabled in this service. Migration 118/119 must be applied and verified before running delivery.

The mandatory-pick flow for customer HTN 100003 (BatBuocPickChoGiao) is intentionally fail-closed: migration 119 detects a LOT already picked out of its Slot and prevents a second stock issue. It still needs a dedicated MES reserve/pick-to-delivery confirmation mode that consumes the existing pick transaction without issuing the same stock again. Do not re-enable legacy stock deduction to bypass this guard. Until that mode is implemented and tested, mandatory-pick confirmation is a deployment blocker.
