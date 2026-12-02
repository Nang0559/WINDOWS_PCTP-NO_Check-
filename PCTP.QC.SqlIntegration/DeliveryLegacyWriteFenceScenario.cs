using System;
using System.Threading.Tasks;
using Microsoft.Data.SqlClient;

namespace PCTP.QC.SqlIntegration;

/// <summary>
/// Executes migration 147 (legacy delivery write fence) against a real SQL Server.
/// Every case runs in its own transaction that is always rolled back, so no session,
/// scan or temp-line row survives. Scenario is skipped (with a visible SKIP line) when
/// the MES delivery schema or the fence objects are not deployed in the target database.
///
/// Proven here:
///   - no session / empty session            -> legacy write allowed (documents the current scope);
///   - OPEN/PREPARING session with a scan    -> fence throws 58613 for the same Site/Customer/date/mode;
///   - other mode, other date, other customer, CONFIRMED session -> allowed;
///   - fence outside a transaction           -> 58610;
///   - FVN_DeliveryTmpLine trigger           -> blocks INSERT in the fenced scope, allows others;
///   - DeliveryKind 'DB' is fenced as MP     -> pinned as current behavior (see README note).
/// NOT proven here: two-connection lock timeout (58612) and the allocation-only (no scan) branch.
/// </summary>
internal static class DeliveryLegacyWriteFenceScenario
{
    private const int FenceBlocked = 58613;
    private const int FenceNoTransaction = 58610;

    public static async Task RunAsync(string connectionString)
    {
        await using var connection = new SqlConnection(connectionString);
        await connection.OpenAsync();

        if (await ScalarAsync(connection, @"
SELECT CASE WHEN OBJECT_ID(N'MES.usp_FVN_Delivery_DemandNoActiveSession',N'P') IS NOT NULL
             AND OBJECT_ID(N'MES.FVN_DeliverySession',N'U') IS NOT NULL
             AND OBJECT_ID(N'MES.FVN_DeliveryScan',N'U') IS NOT NULL
             AND OBJECT_ID(N'dbo.FVN_DeliveryTmpLine',N'U') IS NOT NULL
             AND OBJECT_ID(N'dbo.tr_FVN_DeliveryTmpLine_SessionWriteFence',N'TR') IS NOT NULL
            THEN 1 ELSE 0 END;") != 1)
        {
            Console.WriteLine("SKIP: delivery legacy write fence (migration 147) is not deployed in this database.");
            return;
        }

        string site = await StringAsync(connection,
            "SELECT TOP (1) SiteCode FROM dbo.FVN_PCTPSite WHERE IsActive=1 ORDER BY SiteCode;");
        Require(!string.IsNullOrEmpty(site), "Fence scenario needs at least one active dbo.FVN_PCTPSite row.");

        string customer = "QCF" + Guid.NewGuid().ToString("N").Substring(0, 12);
        string otherCustomer = "QCG" + Guid.NewGuid().ToString("N").Substring(0, 12);
        var day = new DateTime(2031, 1, 15);

        // 1. No session at all: allowed.
        await InRolledBackTx(connection, async tx =>
        {
            await Fence(connection, tx, site, customer, day, "MP");
        });

        // 2. Empty OPEN session (no scan, no allocation): allowed - current documented scope.
        await InRolledBackTx(connection, async tx =>
        {
            await SeedSession(connection, tx, site, customer, day, "MP", "OPEN");
            await Fence(connection, tx, site, customer, day, "MP");
        });

        // 3. Session with a scan: other scopes and CONFIRMED stay allowed, same scope is blocked.
        await InRolledBackTx(connection, async tx =>
        {
            var id = await SeedSession(connection, tx, site, customer, day, "MP", "PREPARING");
            await SeedScan(connection, tx, id);

            await Fence(connection, tx, site, customer, day, "SP");
            await Fence(connection, tx, site, customer, day.AddDays(1), "MP");
            await Fence(connection, tx, site, otherCustomer, day, "MP");

            await Exec(connection, tx, "UPDATE MES.FVN_DeliverySession SET SessionStatus='CONFIRMED' WHERE DeliverySessionId=@id;",
                ("@id", id));
            await Fence(connection, tx, site, customer, day, "MP");

            await Exec(connection, tx, "UPDATE MES.FVN_DeliverySession SET SessionStatus='OPEN' WHERE DeliverySessionId=@id;",
                ("@id", id));
            await ExpectSqlError(() => Fence(connection, tx, site, customer, day, "MP"), FenceBlocked,
                "scanned OPEN session must fence legacy writes for the same scope");
        });

        // 4. Fence called outside a writer transaction must refuse.
        await ExpectSqlError(() => FenceNoTx(connection, site, customer, day, "MP"), FenceNoTransaction,
            "fence must refuse to run outside the writer transaction");

        // 5. Temp-line trigger: blocks the fenced scope, allows other customers.
        await InRolledBackTx(connection, async tx =>
        {
            var id = await SeedSession(connection, tx, site, customer, day, "MP", "PREPARING");
            await SeedScan(connection, tx, id);
            await InsertTmpLine(connection, tx, site, otherCustomer, "NORMAL", day, 1);   // allowed
        });
        await InRolledBackTx(connection, async tx =>
        {
            var id = await SeedSession(connection, tx, site, customer, day, "MP", "PREPARING");
            await SeedScan(connection, tx, id);
            await ExpectSqlError(() => InsertTmpLine(connection, tx, site, customer, "NORMAL", day, 1), FenceBlocked,
                "temp-line INSERT in a fenced scope must be rejected by the trigger");
        });

        // 6. Pin current behavior: DeliveryKind 'DB' is mapped to MP, so a Giao DB write is fenced by an MP session.
        await InRolledBackTx(connection, async tx =>
        {
            var id = await SeedSession(connection, tx, site, customer, day, "MP", "PREPARING");
            await SeedScan(connection, tx, id);
            await ExpectSqlError(() => InsertTmpLine(connection, tx, site, customer, "DB", day, 2), FenceBlocked,
                "DeliveryKind DB is currently fenced as MP");
        });

        Console.WriteLine("PASS: legacy delivery write fence (147) verified: scope isolation, status, no-transaction guard, temp-line trigger.");
    }

    private static Task Fence(SqlConnection c, SqlTransaction tx, string site, string customer, DateTime day, string mode) =>
        Exec(c, tx, "EXEC MES.usp_FVN_Delivery_DemandNoActiveSession @SiteCode=@s,@CustomerNo=@c,@SessionDate=@d,@DeliveryMode=@m,@Operation=N'QC fence scenario';",
            ("@s", site), ("@c", customer), ("@d", day.Date), ("@m", mode));

    private static async Task FenceNoTx(SqlConnection c, string site, string customer, DateTime day, string mode)
    {
        await using var cmd = new SqlCommand(
            "EXEC MES.usp_FVN_Delivery_DemandNoActiveSession @SiteCode=@s,@CustomerNo=@c,@SessionDate=@d,@DeliveryMode=@m,@Operation=N'QC fence scenario';", c)
        { CommandTimeout = 15 };
        cmd.Parameters.AddWithValue("@s", site);
        cmd.Parameters.AddWithValue("@c", customer);
        cmd.Parameters.AddWithValue("@d", day.Date);
        cmd.Parameters.AddWithValue("@m", mode);
        await cmd.ExecuteNonQueryAsync();
    }

    private static async Task<Guid> SeedSession(SqlConnection c, SqlTransaction tx, string site, string customer, DateTime day, string mode, string status)
    {
        var id = Guid.NewGuid();
        await Exec(c, tx, @"
INSERT MES.FVN_DeliverySession(DeliverySessionId,SiteCode,CustomerNo,DeliveryMode,OrderSource,SessionDate,SessionStatus,CreatedBy)
VALUES(@id,@s,@c,@m,'IFS',@d,@st,N'qc-fence');",
            ("@id", id), ("@s", site), ("@c", customer), ("@m", mode), ("@d", day.Date), ("@st", status));
        return id;
    }

    private static Task SeedScan(SqlConnection c, SqlTransaction tx, Guid sessionId) =>
        Exec(c, tx, @"
INSERT MES.FVN_DeliveryScan(DeliverySessionId,QrHash,QrPayload,ScanQty,ScanStatus,ScannedBy)
VALUES(@id,HASHBYTES('SHA2_256',N'QC-FENCE-'+CONVERT(nvarchar(36),@id)),N'QC-FENCE',1,'ACCEPTED',N'qc-fence');",
            ("@id", sessionId));

    private static Task InsertTmpLine(SqlConnection c, SqlTransaction tx, string site, string customer, string kind, DateTime day, int stt) =>
        Exec(c, tx, @"
INSERT dbo.FVN_DeliveryTmpLine(SiteCode,DeliveryKind,CustomerNo,STT,MAHANG,SOLUONG,NGAYGIAO)
VALUES(@s,@k,@c,@stt,N'QC-FENCE-PART',1,@d);",
            ("@s", site), ("@k", kind), ("@c", customer), ("@stt", stt), ("@d", day.Date));

    private static async Task InRolledBackTx(SqlConnection c, Func<SqlTransaction, Task> body)
    {
        var tx = (SqlTransaction)await c.BeginTransactionAsync();
        try { await body(tx); }
        finally
        {
            // A THROW inside a trigger/XACT_ABORT proc may already have ended or doomed the transaction.
            try { await tx.RollbackAsync(); } catch (InvalidOperationException) { } catch (SqlException) { }
            await tx.DisposeAsync();
        }
    }

    private static async Task ExpectSqlError(Func<Task> action, int number, string because)
    {
        try { await action(); }
        catch (SqlException ex) when (ex.Number == number) { return; }
        catch (SqlException ex) { throw new InvalidOperationException($"FAIL ({because}): expected SQL error {number}, got {ex.Number}: {ex.Message}"); }
        throw new InvalidOperationException($"FAIL ({because}): expected SQL error {number}, but no error was raised.");
    }

    private static async Task Exec(SqlConnection c, SqlTransaction tx, string sql, params (string Name, object Value)[] args)
    {
        await using var cmd = new SqlCommand(sql, c, tx) { CommandTimeout = 30 };
        foreach (var (name, value) in args) cmd.Parameters.AddWithValue(name, value);
        await cmd.ExecuteNonQueryAsync();
    }

    private static async Task<int> ScalarAsync(SqlConnection c, string sql)
    {
        await using var cmd = new SqlCommand(sql, c) { CommandTimeout = 15 };
        return Convert.ToInt32(await cmd.ExecuteScalarAsync());
    }

    private static async Task<string> StringAsync(SqlConnection c, string sql)
    {
        await using var cmd = new SqlCommand(sql, c) { CommandTimeout = 15 };
        return Convert.ToString(await cmd.ExecuteScalarAsync()) ?? "";
    }

    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }
}
