using System.Data;
using Microsoft.Data.SqlClient;

namespace PCTP.QC.SqlIntegration;

/// <summary>
/// Rollback-only checks for migration 162 against an explicitly selected disposable
/// MES Delivery Session fixture. Never creates, alters, or migrates business objects.
/// </summary>
internal static class DeliverySessionConfiguredLabelScenario
{
    public static async Task RunAsync(string connectionString, string[] args)
    {
        var sessionText = GetOption(args, "--session");
        var lineText = GetOption(args, "--line");
        if (!Guid.TryParse(sessionText, out var sessionId) || sessionId == Guid.Empty)
            throw new ArgumentException("Pass --session <GUID> for a disposable OPEN/PREPARING MES delivery test session.");
        if (!long.TryParse(lineText, out var lineId) || lineId <= 0)
            throw new ArgumentException("Pass --line <DeliverySessionLineId> for a disposable active test line.");

        await using var connection = new SqlConnection(connectionString);
        await connection.OpenAsync();

        await VerifyMigration162Async(connection);
        var fixture = await ReadFixtureAsync(connection, sessionId, lineId);
        if (fixture.RemainingQty <= 0)
            throw new InvalidOperationException("Test line has no remaining quantity; choose an isolated active test line.");
        if (!fixture.HasOrderReference)
            throw new InvalidOperationException("Test line SourcePayload does not contain a recognized PO/order reference; PO_PART negative test cannot be proven.");

        var part = !string.IsNullOrWhiteSpace(fixture.CustomerPartNo)
            ? fixture.CustomerPartNo
            : fixture.FactoryPartNo;

        await ExpectSqlErrorAsync(connectionString, sessionId, lineId,
            "PCTP162-PART-" + Guid.NewGuid().ToString("N"),
            "__PCTP_QC_NO_MATCH__" + Guid.NewGuid().ToString("N"),
            null, null, "LOT", 58347,
            "Configured PartNo must be rejected when it does not match the selected line.");

        await ExpectSqlErrorAsync(connectionString, sessionId, lineId,
            "PCTP162-PO-" + Guid.NewGuid().ToString("N"),
            part, null, "__PCTP_QC_WRONG_PO__" + Guid.NewGuid().ToString("N"),
            "PO_PART", 58350,
            "PO_PART must be rejected when OrderNo does not match SourcePayload.");

        var impossibleLot = Guid.NewGuid().ToString("N")[..20];
        await ExpectSqlErrorAsync(connectionString, sessionId, lineId,
            "PCTP162-LOT-" + Guid.NewGuid().ToString("N"),
            part, impossibleLot, null, "LOT", 58325,
            "LOT pairing must constrain FIFO to the supplied exact 20-character LOT key.");

        Console.WriteLine("PASS: migration 162 selected-line PartNo, PO_PART reference, and LOT-key rejection checks passed. Each call was rolled back.");
    }

    private static async Task VerifyMigration162Async(SqlConnection connection)
    {
        const string sql = @"
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='162')
    THROW 58360,N'Migration 162 is not recorded in MES.FVN_SchemaMigration.',1;
SELECT COUNT(*)
FROM sys.parameters
WHERE object_id=OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate')
  AND name IN(N'@ParsedPartNo',N'@ParsedLotNo',N'@ParsedOrderNo',N'@Pairing');";
        await using var command = new SqlCommand(sql, connection);
        var count = Convert.ToInt32(await command.ExecuteScalarAsync());
        if (count != 4)
            throw new InvalidOperationException("BLOCKED: MES.usp_FVN_Delivery_ScanAndAllocate does not expose all four migration-162 parameters. Deploy migration 162 to the isolated test database first.");
    }

    private sealed record Fixture(string FactoryPartNo, string CustomerPartNo, decimal RemainingQty, bool HasOrderReference);

    private static async Task<Fixture> ReadFixtureAsync(SqlConnection connection, Guid sessionId, long lineId)
    {
        const string sql = @"
SELECT l.FactoryPartNo,l.CustomerPartNo,
       l.RequiredQty-l.AllocatedQty-l.ShippedQty AS RemainingQty,
       CASE WHEN ISJSON(l.SourcePayload)=1 AND EXISTS
       (
           SELECT 1 FROM OPENJSON(l.SourcePayload)
           WHERE UPPER(REPLACE(REPLACE([key],N'_',N''),N'-',N'')) IN
             (N'ORDERNO',N'PURCHASEORDERNO',N'PONO',N'CUSTOMERORDERNO',N'PO')
             AND NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(100),[value]))),N'') IS NOT NULL
       ) THEN 1 ELSE 0 END AS HasOrderReference,
       s.SessionStatus,l.LineStatus
FROM MES.FVN_DeliverySessionLine l
JOIN MES.FVN_DeliverySession s ON s.DeliverySessionId=l.DeliverySessionId
WHERE l.DeliverySessionId=@SessionId AND l.DeliverySessionLineId=@LineId;";
        await using var command = new SqlCommand(sql, connection);
        command.Parameters.AddWithValue("@SessionId", sessionId);
        command.Parameters.AddWithValue("@LineId", lineId);
        await using var reader = await command.ExecuteReaderAsync();
        if (!await reader.ReadAsync())
            throw new InvalidOperationException("Test session/line was not found.");
        var sessionStatus = reader.GetString(4);
        var lineStatus = reader.GetString(5);
        if (sessionStatus is not ("OPEN" or "PREPARING"))
            throw new InvalidOperationException("Test session must be OPEN or PREPARING; current status: " + sessionStatus);
        if (lineStatus is not ("OPEN" or "ALLOCATED" or "PARTIAL"))
            throw new InvalidOperationException("Test line must be active; current status: " + lineStatus);
        return new Fixture(
            reader.IsDBNull(0) ? string.Empty : reader.GetString(0),
            reader.IsDBNull(1) ? string.Empty : reader.GetString(1),
            reader.GetDecimal(2),
            reader.GetInt32(3) == 1);
    }

    private static async Task ExpectSqlErrorAsync(string connectionString, Guid sessionId, long lineId,
        string qr, string partNo, string lotNo, string orderNo, string pairing, int expectedError, string description)
    {
        await using var connection = new SqlConnection(connectionString);
        await connection.OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        try
        {
            await using var command = new SqlCommand("MES.usp_FVN_Delivery_ScanAndAllocate", connection, (SqlTransaction)transaction)
            {
                CommandType = System.Data.CommandType.StoredProcedure,
                CommandTimeout = 60
            };
            command.Parameters.AddWithValue("@DeliverySessionId", sessionId);
            command.Parameters.AddWithValue("@DeliverySessionLineId", lineId);
            command.Parameters.AddWithValue("@QrPayload", qr);
            command.Parameters.Add("@ScanQty", System.Data.SqlDbType.Decimal).Precision = 19;
            command.Parameters["@ScanQty"].Scale = 6;
            command.Parameters["@ScanQty"].Value = 0.000001m;
            command.Parameters.AddWithValue("@ScannedBy", "PCTP_QC_MIGRATION162");
            command.Parameters.AddWithValue("@ScannerStationCode", "QC-ROLLBACK");
            command.Parameters.Add("@DeliveryScanId", System.Data.SqlDbType.BigInt).Direction = System.Data.ParameterDirection.Output;
            command.Parameters.AddWithValue("@ParsedPartNo", partNo);
            command.Parameters.AddWithValue("@ParsedLotNo", (object?)lotNo ?? DBNull.Value);
            command.Parameters.AddWithValue("@ParsedOrderNo", (object?)orderNo ?? DBNull.Value);
            command.Parameters.AddWithValue("@Pairing", pairing);
            try
            {
                await command.ExecuteNonQueryAsync();
                throw new InvalidOperationException("FAIL: SQL procedure accepted a negative migration-162 case: " + description);
            }
            catch (SqlException ex) when (ex.Number == expectedError)
            {
                Console.WriteLine($"PASS: SQL {expectedError} — {description}");
            }
        }
        finally
        {
            // The test always rolls back, including when the procedure raises THROW
            // with XACT_ABORT and leaves the transaction uncommittable.
            try { await transaction.RollbackAsync(); } catch { /* already rolled back by SQL */ }
        }
    }

    private static string? GetOption(string[] args, string name)
    {
        for (var i = 0; i < args.Length - 1; i++)
            if (string.Equals(args[i], name, StringComparison.OrdinalIgnoreCase))
                return args[i + 1];
        return null;
    }
}
