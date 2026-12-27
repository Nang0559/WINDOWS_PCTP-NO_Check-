using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Source-contract tests for IFS per-part default putaway location synchronization.</summary>
    public sealed class IfsInventoryPartDefaultLocationSyncContractTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path).Replace("\r\n", "\n");
        }

        [Fact]
        public void Migration_ExtendsTheCurrentEntityAllowListAndUsesSql2016Syntax()
        {
            string sql = Read("243_IFS_InventoryPartDefaultLocationSync.sql");
            Assert.Contains("MigrationVersion = '084'", sql);
            Assert.Contains("MigrationVersion = '127'", sql);
            Assert.Contains("MigrationVersion = '173'", sql);
            var check = Regex.Match(sql, @"CK_IFS_Stage_Entity CHECK\s*\((?<body>.*?)\);", RegexOptions.Singleline);
            Assert.True(check.Success);
            foreach (string entity in new[] {
                "PART_CATALOG", "INVENTORY_PART", "BOM_HEADER", "BOM_ALTERNATIVE", "BOM_COMPONENT",
                "WAREHOUSE", "SUPPLIER", "PRODUCTION_LINE", "SITE", "WORK_CENTER", "INVENTORY_LOCATION",
                "CUSTOMER", "SALES_PART", "SALES_PART_CROSS_REF", "PRODUCTION_LINE_PART",
                "INVENTORY_PART_DEF_LOC"
            })
                Assert.Contains("'" + entity + "'", check.Groups["body"].Value);
            Assert.DoesNotContain("CREATE OR ALTER", TestSourceText.SqlCode(sql), StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void Migration243_KeepsTheOriginalSiteAndPartSnapshotKey()
        {
            string sql = Read("243_IFS_InventoryPartDefaultLocationSync.sql");
            Assert.Contains("PRIMARY KEY(SiteCode, PartNo)", sql);
            Assert.Contains("SourcePayloadJson", sql);
            Assert.DoesNotContain("DELETE FROM IFS.FVN_InventoryPartDefaultLocation", sql, StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void Migration244_KeysTheSnapshotByLocationTypeAndLocation()
        {
            string sql = Read("244_IFS_InventoryPartDefaultLocationType.sql");
            Assert.Contains("MigrationVersion = '243'", sql);
            Assert.Contains("PRIMARY KEY (SiteCode, PartNo, LocationType, LocationNo)", sql);
            Assert.Contains("$.LOCATION_TYPE_DB", sql);
            Assert.Contains("$.LOCATION_NO", sql);
            Assert.Contains("MERGE IFS.FVN_InventoryPartDefaultLocation", sql);
            Assert.Contains("target.LocationType = source.LocationType", sql);
            Assert.Contains("IsActive = 0", sql);
            Assert.DoesNotContain("DELETE FROM IFS.FVN_InventoryPartDefaultLocation", sql, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("CREATE OR ALTER", TestSourceText.SqlCode(sql), StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void Migration244_ResolverExposesTypeButDoesNotGuessTheFinishedGoodsDestination()
        {
            string sql = Read("244_IFS_InventoryPartDefaultLocationType.sql");
            Assert.Contains("d.LocationType,", sql);
            Assert.Contains("IsPickingDefault", sql);
            Assert.Contains("IsManufacturingDefault", sql);
            Assert.Contains("w.AreaCode", sql);
            Assert.DoesNotContain("IsProductionReceiptDestination", sql);
            Assert.DoesNotContain("UPDATE dbo.FVN_Warehouse", sql, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("SET AreaCode", sql, StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void StagingKeepsPickingAndManufacturingRowsOfOnePartApart()
        {
            string svc = Read("IfsSyncService.source.cs");
            Assert.Contains("entityName == \"INVENTORY_PART_DEF_LOC\"", svc);
            Assert.Contains("ReadString(reader, \"LOCATION_TYPE_DB\")", svc);
            Assert.Contains("locationType.Trim().ToUpperInvariant() + \"|\" + locationNo.Trim()", svc);
        }

        [Fact]
        public void ResolverReturnsActualAreaAndDoesNotGuessOrRewriteWarehouseArea()
        {
            string sql = Read("243_IFS_InventoryPartDefaultLocationSync.sql");
            Assert.Contains("MES.vw_FVN_InventoryPartDefaultPutaway", sql);
            Assert.Contains("w.AreaCode", sql);
            Assert.Contains("LOCATION_NOT_SYNCED", sql);
            Assert.Contains("WAREHOUSE_NOT_MAPPED", sql);
            Assert.Contains("WAREHOUSE_AREA_UNASSIGNED", sql);
            Assert.Contains("IsFgArea", sql);
            Assert.DoesNotContain("UPDATE dbo.FVN_Warehouse", sql, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("SET AreaCode", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("50-PART-DOMESTI", sql);
            Assert.Contains("70-PART-EXPORT", sql);
        }

        [Fact]
        public void ServiceReadsEntityAndAppliesItAfterItsLocationDependency()
        {
            string svc = Read("IfsSyncService.source.cs");
            Assert.Contains("SELECT * FROM IFSAPP.INVENTORY_PART_DEF_LOC ORDER BY CONTRACT, PART_NO, LOCATION_TYPE_DB, LOCATION_NO", svc);
            Assert.Contains("InventoryPartDefaultLocationRows=@InventoryPartDefaultLocationRows", svc);
            Assert.Contains("IFS.usp_ApplyInventoryPartDefaultLocationBatch", svc);
            Assert.Contains("InventoryPartDefaultLocationRows = GetCount(counts, \"INVENTORY_PART_DEF_LOC\")", svc);
            Assert.Matches(@"if \(selected\.Contains\(""INVENTORY_PART_DEF_LOC""\)\)\s+selected\.Add\(""INVENTORY_LOCATION""\);", svc);
            Assert.Contains("if (selected.Contains(\"INVENTORY_LOCATION\"))\n                selected.Add(\"WAREHOUSE\");", svc);
        }

        [Fact]
        public void Migration245_ReceivesAfterProductionAtTheManufacturingDefault()
        {
            string sql = Read("245_IFS_PartProductionReceiptDestination.sql");
            Assert.Contains("m.LocationType = ''MANUFACTURING''", sql);
            Assert.Contains("NO_MANUFACTURING_DEFAULT", sql);
            Assert.Contains("AMBIGUOUS_MANUFACTURING_DEFAULT", sql);
            Assert.DoesNotContain("NO_PICKING_DEFAULT", sql);
            Assert.DoesNotContain("IsReceiptEnforceable", sql);
            Assert.DoesNotContain("CREATE OR ALTER", sql);
        }

        [Fact]
        public void Migration246_FeedsMapCenterCard13()
        {
            string sql = Read("246_IFS_PartDefaultLocationMapHub.sql");
            Assert.Contains("MES.vw_FVN_PartDefaultLocationMapHub", sql);
            Assert.Contains("CONVERT(int, 13) AS StageOrder", sql);
            Assert.Contains("GetPartDefaultLocationHub(_site)", Read("FormIfsMapCenter.source.cs"));
            Assert.Contains("MES.vw_FVN_PartDefaultLocationMapHub", Read("IfsMapCenterRepository.source.cs"));
        }

        [Fact]
        public void FormOffersTheEntityAndShowsItsSyncStatus()
        {
            string form = Read("FormIfsSync.source.cs");
            Assert.Contains("\"INVENTORY_LOCATION\", \"INVENTORY_PART_DEF_LOC\", \"CUSTOMER\"", form);
            Assert.Contains("new CheckBox[16]", form);
            Assert.Contains("InventoryPartDefaultLocationRows", form);
            Assert.Contains("IFS.FVN_InventoryPartDefaultLocation", form);
        }

        [Fact]
        public void FormProbeRequiresMigration244LocationType()
        {
            string form = Read("FormIfsSync.source.cs");
            Assert.Contains("SiteCode, PartNo, LocationType, LocationNo FROM [IFS].[FVN_InventoryPartDefaultLocation]", form);
            Assert.Contains("243 và 244 (LocationType)", form);
        }

        [Fact]
        public void Migration247_ChecksThirtyWipDeductionReadOnly()
        {
            string sql = Read("247_MES_FgReceiptWipDeductionCheck.sql");
            Assert.Contains("MES.vw_FVN_FgReceiptWipDeductionCheck", sql);
            Assert.Contains("MES.vw_FVN_PartProductionReceiptDestination", sql);
            Assert.Contains("MES.vFVN_ProductionLotFgReconciliation", sql);
            Assert.Contains("t.ToLocationNo = d.ReceiptLocationNo", sql);
            Assert.Contains("t.FromLocationNo = d.ReceiptLocationNo", sql);
            foreach (string status in new[] { "NO_RECEIPT_LOCATION", "NOT_RECEIVED", "WIP_NOT_DEDUCTED", "WIP_BYPASSED" })
                Assert.Contains(status, sql);
            Assert.DoesNotContain("CREATE OR ALTER", TestSourceText.SqlCode(sql));
            Assert.DoesNotContain("usp_FVN_PCTP_PostStockMovement", sql);
            Assert.DoesNotContain("CREATE TRIGGER", sql, StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void Migration248_FinalOperationReceivesIntoWipAndNhapTpBecomesMove()
        {
            string sql = Read("248_MES_FgReceiptMoveFromWip.sql");
            Assert.Contains("G248FinalWip", sql);
            Assert.Contains("(@NextStepId IS NULL /*G248FinalWip*/))", sql);
            Assert.Contains("THROW 53446", sql);
            Assert.Contains("MES.vw_FVN_PartProductionReceiptDestination", sql);
            Assert.Contains("MovementType /*G248*/ IN (''PROD_RECEIPT'',''MOVE'')", sql);
            Assert.Contains("OPERATION_WIP_OUTPUT", sql);
            Assert.Contains("MigrationVersion = '217'", sql);
            Assert.Contains("MigrationVersion = '245'", sql);
            Assert.Contains("MigrationVersion = '247'", sql);
        }

        [Fact]
        public void NhapTp_ReceivesFromWipAndFollowsDefaultFgLocation()
        {
            string service = Read("NhapTpReceivingService.source.cs");
            Assert.Contains("MovementType = StockMovementRequest.Types.ReceiveFromWip", service);
            Assert.DoesNotContain("MovementType = StockMovementRequest.Types.Receive,", service);
            Assert.Contains("CheckSlotMatchesDefaultFgLocation(", service);
            string movement = Read("StockMovementService.source.cs");
            Assert.Contains("IStockWipBalanceRepository", movement);
            Assert.Contains("FromStockState = isReceiveFromWip ? \"WIP\" : null", movement);
            Assert.Contains("isReceiveFromWip ? \"MOVE\"", movement);
        }
    }
}
