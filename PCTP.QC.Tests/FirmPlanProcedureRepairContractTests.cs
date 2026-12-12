using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Migration 181: repairs the "Chot ke hoach" chain. MES.usp_FVN_ProductionPlan_Firm exists only in migration 038, and 038 cannot install
/// on a database that already has 034 (it CREATEs the V2 generator 034 created). 181 is object based, idempotent and creates-or-alters.
/// SQL / C# are text checks (SQL is not executed).
/// </summary>
public sealed class FirmPlanProcedureRepairContractTests
{
    private static string Read(string file) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    [Fact]
    public void The_procedure_the_firm_button_calls_is_created_by_181_with_the_parameters_the_repository_sends()
    {
        string sql = Read("181_MesRepairFirmPlanProcedures.source.sql");
        string repo = Read("ProductionWorkflowRepository.source.cs");
        Assert.Contains("\"MES.usp_FVN_ProductionPlan_Firm\"", repo);
        Assert.Contains("CREATE PROCEDURE MES.usp_FVN_ProductionPlan_Firm", sql);
        foreach (string p in new[] { "@ProductionPlanId bigint", "@FromStatus int", "@ToStatus int", "@ActorCode nvarchar(100)",
                                      "@Reason nvarchar(500) = NULL", "@CorrelationId uniqueidentifier = NULL" })
            Assert.Contains(p, sql);
        foreach (string p in new[] { "@ProductionPlanId", "@FromStatus", "@ToStatus", "@ActorCode", "@Reason", "@CorrelationId" })
            Assert.Contains("\"" + p + "\"", repo);
        // generates demand per line, then delegates the state change to the shared transition engine (036)
        Assert.Contains("EXEC MES.usp_FVN_ProductionWorkflow_Transition", sql);
        Assert.True(sql.IndexOf("EXEC MES.usp_FVN_GenerateComponentDemand\r\n", StringComparison.Ordinal) >= 0
                    || sql.IndexOf("EXEC MES.usp_FVN_GenerateComponentDemand\n", StringComparison.Ordinal) >= 0);
    }

    [Fact]
    public void Migration_181_is_object_based_idempotent_and_not_gated_by_the_038_registry_row()
    {
        string sql = Read("181_MesRepairFirmPlanProcedures.source.sql");
        Assert.DoesNotContain("MigrationVersion = '038'", sql);
        Assert.DoesNotContain("MigrationVersion = '036'", sql);
        // creates when missing, alters when present (038's plain CREATE of V2 is what failed on a DB with 034)
        Assert.Contains("STUFF(@Sql, CHARINDEX(N'CREATE PROCEDURE', @Sql), LEN(N'CREATE'), N'ALTER')", sql);
        Assert.Contains("STUFF(@Sql, CHARINDEX(N'CREATE TRIGGER', @Sql), LEN(N'CREATE'), N'ALTER')", sql);
        Assert.Contains("OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemandV2', N'P') IS NOT NULL", sql);
        Assert.Contains("OBJECT_ID(N'MES.tr_FVN_ProductionPlan_GenerateComponentDemand', N'TR')", sql);
        // the early RETURN only skips when the objects really exist
        int ret = sql.IndexOf("RETURN;", StringComparison.Ordinal);
        Assert.True(ret > 0);
        string guard = sql.Substring(sql.LastIndexOf("IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '181')", ret, StringComparison.Ordinal), ret - sql.LastIndexOf("IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '181')", ret, StringComparison.Ordinal));
        Assert.Contains("usp_FVN_ProductionPlan_Firm", guard);
        Assert.Contains("usp_FVN_GenerateComponentDemandV2", guard);
        Assert.Contains("tr_FVN_ProductionPlan_GenerateComponentDemand", guard);
        Assert.Contains("IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '181')", sql);
    }

    [Fact]
    public void Migration_181_installs_the_idempotent_demand_wrapper_over_the_base_generator_and_touches_no_data_or_tables()
    {
        string sql = Read("181_MesRepairFirmPlanProcedures.source.sql");
        Assert.Contains("CREATE PROCEDURE MES.usp_FVN_GenerateComponentDemandV2", sql);
        Assert.Contains("Component demand is generated only after the production plan becomes FIRM", sql);
        Assert.Contains("EXEC MES.usp_FVN_GenerateComponentDemand\n", sql.Replace("\r\n", "\n"));
        Assert.DoesNotContain("ALTER TABLE", sql);
        Assert.DoesNotContain("CREATE TABLE", sql);
        Assert.DoesNotContain("DELETE MES.", sql);
        Assert.DoesNotContain("UPDATE MES.", sql);
        Assert.DoesNotContain("IFS.FVN_", sql.Substring(sql.IndexOf("BEGIN TRY", StringComparison.Ordinal)));
        Assert.Contains("VALUES ('181'", sql);
    }

    [Fact]
    public void Missing_firm_procedure_is_reported_in_vietnamese_with_the_migration_to_run()
    {
        string repo = Read("ProductionWorkflowRepository.source.cs");
        Assert.Contains("ex.Number == 2812", repo);
        Assert.Contains("firmPlan", repo);
        Assert.Contains("181_MES_RepairFirmPlanProcedures.sql", repo);
    }

    [Fact]
    public void Rollback_181_drops_only_the_firm_procedure_and_trigger()
    {
        string sql = Read("181_ROLLBACK.source.sql");
        Assert.Contains("DROP PROCEDURE MES.usp_FVN_ProductionPlan_Firm", sql);
        Assert.Contains("DROP TRIGGER MES.tr_FVN_ProductionPlan_GenerateComponentDemand", sql);
        Assert.DoesNotContain("DROP TABLE", sql);
        Assert.DoesNotContain("DROP PROCEDURE MES.usp_FVN_GenerateComponentDemand", sql.Replace("DROP PROCEDURE MES.usp_FVN_ProductionPlan_Firm", ""));
    }

    [Fact]
    public void A_sql_error_after_the_first_result_set_is_not_swallowed_and_a_rolled_back_firm_is_never_reported_as_success()
    {
        string repo = Read("ProductionWorkflowRepository.source.cs");
        int start = repo.IndexOf("public DataTable Transition(", StringComparison.Ordinal);
        int end = repo.IndexOf("public DataTable GetTimeline(", StringComparison.Ordinal);
        Assert.True(start > 0 && end > start);
        string transition = repo.Substring(start, end - start);
        // every result set is consumed (the demand generator SELECTs once per plan line and a later line may THROW)
        Assert.Contains("var all = new DataSet();", transition);
        Assert.Contains("adapter.Fill(all)", transition);
        Assert.DoesNotContain("adapter.Fill(result)", transition);
        // the plan state is re-read after the call
        Assert.Contains("EnsurePlanReachedStatus(entityId, toStatus)", transition);
        Assert.Contains("FROM MES.FVN_ProductionPlan WHERE ProductionPlanId=@Id", repo);
    }

    [Fact]
    public void Plan_workflow_buttons_show_a_message_box_when_the_transition_succeeds()
    {
        string actions = Read("ProductionScreenActions.source.cs");
        int run = actions.IndexOf("private static string Run(", StringComparison.Ordinal);
        Assert.True(run > 0);
        string body = actions.Substring(run);
        int call = body.IndexOf("service.TransitionPlan(", StringComparison.Ordinal);
        int box = body.IndexOf("MessageBoxIcon.Information", StringComparison.Ordinal);
        Assert.True(call > 0 && box > call, "success message must come after the transition call");
    }
}
