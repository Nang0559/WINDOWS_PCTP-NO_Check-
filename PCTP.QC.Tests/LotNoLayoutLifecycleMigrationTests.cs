using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class LotNoLayoutLifecycleMigrationTests
    {
        private static string ReadMigration()
        {
            string path = Path.Combine(AppContext.BaseDirectory, "165_MES_LotNoLayoutLifecycleAndPermission.sql");
            Assert.True(File.Exists(path), "Migration 165 source fixture is missing.");
            return File.ReadAllText(path);
        }

        [Fact]
        public void Layout_versions_have_save_preview_publish_retire_and_audit_commands()
        {
            string sql = ReadMigration();
            Assert.Contains("MES.usp_FVN_LotNoLayout_List", sql);
            Assert.Contains("MES.usp_FVN_LotNoLayout_SaveDraft", sql);
            Assert.Contains("MES.usp_FVN_LotNoLayout_Preview", sql);
            Assert.Contains("MES.usp_FVN_LotNoLayout_Publish", sql);
            Assert.Contains("MES.usp_FVN_LotNoLayout_Retire", sql);
            Assert.Contains("MES.usp_FVN_SitePlantCode_Save", sql);
            Assert.Contains("MES.usp_FVN_LotNoLayout_Impact", sql);
            Assert.Contains("OnHandQty", sql);
            Assert.Contains("ReservedQty", sql);
            Assert.Contains("MES.FVN_LotNoLayoutAudit", sql);
        }

        [Fact]
        public void Published_layout_is_immutable_and_new_version_must_be_future_effective()
        {
            string sql = ReadMigration();
            Assert.Contains("MES.tr_FVN_LotNoLayout_HeaderImmutable", sql);
            Assert.Contains("Published/retired LOT layout definitions are immutable", sql);
            Assert.Contains("New LOT layout versions must take effect in a future date", sql);
            Assert.Contains("Only a DRAFT layout of the selected Site + LotType can be edited", sql);
        }

        [Fact]
        public void Dedicated_function_permission_inherits_map_center_view_edit_and_site_scopes()
        {
            string sql = ReadMigration();
            Assert.Contains("MES.LOT_NO_LAYOUT", sql);
            Assert.Contains("MES.IFS_MAP_CENTER", sql);
            Assert.Contains("SEC.RoleDataScope", sql);
            Assert.Contains("SEC.UserDataScope", sql);
        }
    }
}