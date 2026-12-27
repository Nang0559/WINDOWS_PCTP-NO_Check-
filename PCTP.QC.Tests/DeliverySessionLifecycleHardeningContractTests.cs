using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Source-contract tests for migration 161 (session cancel / stale release / rejected-scan audit /
/// stricter preflight) and the C# callers. They do not replace a SQL Server integration run.
/// </summary>
public sealed class DeliverySessionLifecycleHardeningContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));
    private static string Sql() => Read("161_MES_DeliverySessionLifecycleHardening.sql");
    private static string Repo() => Read("DeliverySessionReadModelRepository.lifecycle.source.cs");

    private static string Proc(string sql, string name)
    {
        int start = sql.IndexOf("ALTER PROCEDURE " + name, StringComparison.Ordinal);
        Assert.True(start >= 0, name + " is not altered by migration 161.");
        int end = sql.IndexOf("\nGO", start, StringComparison.Ordinal);
        Assert.True(end > start, name + " has no batch terminator.");
        return sql.Substring(start, end - start);
    }

    [Fact]
    public void Migration_is_guarded_and_never_half_applies()
    {
        string sql = Sql();
        Assert.Contains("MigrationVersion='141'", sql);
        Assert.Contains("MigrationVersion='156'", sql);
        Assert.Contains("SET NOEXEC ON", sql);
        Assert.Contains("SET NOEXEC OFF", sql);
        Assert.DoesNotContain("CREATE OR ALTER", TestSourceText.SqlCode(sql));                       // SQL Server 2016 compatible
        Assert.Matches(new Regex(@"IF NOT EXISTS\(SELECT 1 FROM MES\.FVN_SchemaMigration WHERE MigrationVersion='161'\)\s+INSERT MES\.FVN_SchemaMigration"), sql);
    }

    [Fact]
    public void Cancel_releases_every_reservation_atomically_and_in_the_same_lock_order_as_scan_and_confirm()
    {
        string cancel = Proc(Sql(), "MES.usp_FVN_Delivery_CancelSession");
        int sessionLock = cancel.IndexOf("FROM MES.FVN_DeliverySession WITH(UPDLOCK,HOLDLOCK)", StringComparison.Ordinal);
        int balanceUpdate = cancel.IndexOf("UPDATE b", StringComparison.Ordinal);
        Assert.True(sessionLock > 0 && balanceUpdate > sessionLock, "Session row must be locked before balances are touched.");

        Assert.Contains("BEGIN TRANSACTION", cancel);
        Assert.Contains("COMMIT TRANSACTION", cancel);
        Assert.Contains("IF XACT_STATE()<>0 ROLLBACK TRANSACTION", cancel);
        Assert.Contains("ReservedQty=CASE WHEN b.ReservedQty>=q.Qty THEN b.ReservedQty-q.Qty ELSE 0 END", cancel);
        Assert.Contains("AllocationStatus='ALLOCATED'", cancel);
        Assert.Contains("SET AllocationStatus='CANCELLED'", cancel);
        Assert.Contains("MES.FVN_HandlingUnitDeliveryClaim", cancel);
        Assert.Contains("ClaimStatus='RELEASED'", cancel);
        Assert.Contains("SessionStatus='CANCELLED'", cancel);
    }

    [Fact]
    public void Cancel_is_idempotent_and_refuses_posted_or_confirmed_sessions()
    {
        string cancel = Proc(Sql(), "MES.usp_FVN_Delivery_CancelSession");
        Assert.Contains("IF @Status='CANCELLED'", cancel);
        Assert.Contains("IF @Status NOT IN('OPEN','PREPARING')", cancel);
        Assert.Contains("AllocationStatus='POSTED'", cancel);
        Assert.Contains("THROW 58453", cancel);                              // posted ISSUE => reversal, never cancel
        Assert.DoesNotContain("InventoryTransaction", cancel);               // cancel must never post or delete ledger rows
        Assert.DoesNotContain("OnHandQty", cancel);                          // only ReservedQty is released
    }

    [Fact]
    public void Stale_sweep_is_explicit_bounded_and_only_targets_sessions_holding_reservations()
    {
        string sql = Sql();
        string sweep = Proc(sql, "MES.usp_FVN_Delivery_ReleaseStaleSessions");
        Assert.Contains("@IdleHours<1", sweep);
        Assert.Contains("@MaxSessions>500", sweep);
        Assert.Contains("AllocationStatus='ALLOCATED'", sweep);
        Assert.Contains("x.ScannedAtUtc>=@Cutoff", sweep);
        Assert.Contains("@EmitResult=0", sweep);
        Assert.Contains("BEGIN CATCH", sweep);                               // one bad session must not stop the batch
        Assert.DoesNotContain("sp_add_job", sql, StringComparison.OrdinalIgnoreCase); // never self-schedules
    }

    [Fact]
    public void Rejected_scan_audit_never_occupies_the_qr_idempotency_key()
    {
        string sql = Sql();
        string log = Proc(sql, "MES.usp_FVN_Delivery_LogRejectedScan");
        Assert.Contains("INSERT MES.FVN_DeliveryScanRejection", log);
        Assert.DoesNotMatch(new Regex(@"INSERT\s+MES\.FVN_DeliveryScan\s*\("), log);
        Assert.DoesNotContain("UNIQUE(DeliverySessionId,QrHash)", sql.Substring(sql.IndexOf("CREATE TABLE MES.FVN_DeliveryScanRejection", StringComparison.Ordinal)));
    }

    [Fact]
    public void Preflight_and_confirm_keep_backward_compatible_defaults_and_add_the_new_checks()
    {
        string sql = Sql();
        string pre = Proc(sql, "MES.usp_FVN_Delivery_Preflight");
        Assert.Contains("@AllowPartial bit=1", pre);
        Assert.Contains("'LINE_OVER_REQUIRED'", pre);
        Assert.Contains("'ONHAND_SHORT'", pre);
        Assert.Contains("IF ISNULL(@AllowPartial,1)=0", pre);
        Assert.Contains("'LINE_SHORT'", pre);
        Assert.Contains("'RESERVATION_SHORT'", pre);                         // original 140 checks must remain
        Assert.Contains("'LINE_ALLOCATION_MISMATCH'", pre);

        string confirm = Proc(sql, "MES.usp_FVN_Delivery_Confirm");
        Assert.Contains("@AllowPartial bit=1", confirm);
        Assert.Contains("@AllowPartial=@AllowPartial", confirm);
        Assert.Contains("IdempotencyKey=N'DELIVERY:'", confirm.Replace("SET @IdempotencyKey=", "IdempotencyKey="));
        Assert.Contains("usp_FVN_PCTP_PostStockMovementByLocation", confirm);
    }

    [Fact]
    public void Repository_retries_only_deadlocks_and_stays_compatible_with_a_database_without_161()
    {
        string repo = Repo();
        Assert.Contains("DeadlockVictimError = 1205", repo);
        Assert.Contains("RunWithDeadlockRetry", repo);
        Assert.Contains("if (!allowPartial) parameters.Add(new SqlParameter(\"@AllowPartial\"", repo);
        Assert.Contains("MES.usp_FVN_Delivery_CancelSession", repo);
        Assert.Contains("MES.usp_FVN_Delivery_ReleaseStaleSessions", repo);
        Assert.Contains("MES.usp_FVN_Delivery_LogRejectedScan", repo);
        // Auditing must never mask the original scan error.
        Assert.Matches(new Regex(@"catch \(Exception logEx\)\s*\{[^}]*Debug\.WriteLine"), repo);
        Assert.Matches(new Regex(@"ScanRejectionFirstError\s*=\s*58300"), repo);
        Assert.Matches(new Regex(@"ScanRejectionLastError\s*=\s*58399"), repo);
    }

    [Fact]
    public void Service_and_form_expose_cancel_behind_the_delete_permission_and_clear_the_active_session()
    {
        string service = Read("PhieuService.session-view.source.cs");
        int at = service.IndexOf("public DataSet CancelDeliverySession", StringComparison.Ordinal);
        Assert.True(at > 0);
        string method = service.Substring(at, 420);
        Assert.Contains("DemandShippingSite(\"DELETE\")", method);
        Assert.Contains("ValidateDeliverySessionScope(session)", method);
        Assert.Contains("_deliverySessionRepository.Cancel(", method);

        string form = Read("DeliverySessionExecutionForm.source.cs");
        Assert.Contains("Hủy phiên", form);
        Assert.Contains("_service.CancelDeliverySession(_session", form);
        Assert.Contains("MessageBoxDefaultButton.Button2", form);            // default to "No"
        string cancelHandler = form.Substring(form.IndexOf("private void CancelSessionClick", StringComparison.Ordinal));
        Assert.Contains("DialogResult = DialogResult.OK", cancelHandler);    // presenter then clears ActiveDeliveryExecutionSession
    }
}
