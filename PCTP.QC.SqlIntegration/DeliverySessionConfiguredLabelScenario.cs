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
        if (string.IsNullOrWhiteSpace(fixture.OrderNo))
            throw new InvalidOperationException("Test line SourcePayload does not contain a recognized PO/order reference; PO_PART test cannot be proven.");

        var part = !string.IsNullOrWhiteSpace(fixture.CustomerPartNo)
            ? fixture.CustomerPartNo
            : fixture.FactoryPartNo;

        var stockLot = await FindAvailableLotAsync(connection, fixture.SiteCode, fixture.FactoryPartNo);
        await ExpectSuccessfulAllocationAndRollbackAsync(connectionString, sessionId, lineId,
            "PCTP162-LOT-OK-" + Guid.NewGuid().ToString("N"),
            fixture.SiteCode, fixture.FactoryPartNo, part, stockLot.LotKey, null, "LOT",
            "LOT pairing must allocate only from the selected 13/20-character LOT key.");

        await ExpectSuccessfulAllocationAndRollbackAsync(connectionString, sessionId, lineId,
            "PCTP162-PO-OK-" + Guid.NewGuid().ToString("N"),
            fixture.SiteCode, fixture.FactoryPartNo, part, null, fixture.OrderNo, "PO_PART",
            "PO_PART must allocate when OrderNo matches the selected line SourcePayload.");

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
            "LOT pairing must reject allocation when the exact 20-character LOT key is absent.");

        Console.WriteLine("PASS: migration 162 valid and invalid PartNo, PO_PART and LOT pairing checks passed. Every successful or rejected call was rolled back.");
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

    private sealed record Fixture(string SiteCode, string FactoryPartNo, string CustomerPartNo,
        string OrderNo, decimal RemainingQty);

    private sealed record AvailableLot(string LotKey);

    private static async Task<Fixture> ReadFixtureAsync(SqlConnection connection, Guid sessionId, long lineId)
    {
        const string sql = @"
SELECT s.SiteCode,l.FactoryPartNo,l.CustomerPartNo,
       po.OrderNo,
       l.RequiredQty-l.AllocatedQty-l.ShippedQty AS RemainingQty,
       s.SessionStatus,l.LineStatus
FROM MES.FVN_DeliverySessionLine l
JOIN MES.FVN_DeliverySession s ON s.DeliverySessionId=l.DeliverySessionId
OUTER APPLY
(
    SELECT TOP(1) NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(100),[value]))),N'') AS OrderNo
    FROM OPENJSON(CASE WHEN ISJSON(l.SourcePayload)=1 THEN l.SourcePayload ELSE N'{}' END)
    WHERE UPPER(REPLACE(REPLACE([key],N'_',N''),N'-',N'')) IN
      (N'ORDERNO',N'PURCHASEORDERNO',N'PONO',N'CUSTOMERORDERNO',N'PO')
      AND NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(100),[value]))),N'') IS NOT NULL
) po
WHERE l.DeliverySessionId=@SessionId AND l.DeliverySessionLineId=@LineId;";
        await using var command = new SqlCommand(sql, connection);
        command.Parameters.AddWithValue("@SessionId", sessionId);
        command.Parameters.AddWithValue("@LineId", lineId);
        await using var reader = await command.ExecuteReaderAsync();
        if (!await reader.ReadAsync())
            throw new InvalidOperationException("Test session/line was not found.");
        var sessionStatus = reader.GetString(5);
        var lineStatus = reader.GetString(6);
        if (sessionStatus is not ("OPEN" or "PREPARING"))
            throw new InvalidOperationException("Test session must be OPEN or PREPARING; current status: " + sessionStatus);
        if (lineStatus is not ("OPEN" or "ALLOCATED" or "PARTIAL"))
            throw new InvalidOperationException("Test line must be active; current status: " + lineStatus);
        return new Fixture(
            reader.GetString(0),
            reader.IsDBNull(1) ? string.Empty : reader.GetString(1),
            reader.IsDBNull(2) ? string.Empty : reader.GetString(2),
            reader.IsDBNull(3) ? string.Empty : reader.GetString(3),
            reader.GetDecimal(4));
    }

    private static async Task<AvailableLot> FindAvailableLotAsync(SqlConnection connection, string siteCode, string partNo)
    {
        const string sql = @"
SELECT TOP(1)
       CASE WHEN LEN(l.LotNo)>=20 THEN LEFT(l.LotNo,20) ELSE LEFT(l.LotNo,13) END AS LotKey
FROM MES.FVN_InventoryBalance b
JOIN MES.vw_FVN_InventoryLotBalance l
  ON l.SiteCode=b.SiteCode AND l.PartNo=b.PartNo AND l.MaterialLotId=b.MaterialLotId
JOIN MES.FVN_IfsInventoryLocation loc
  ON loc.SiteCode=b.SiteCode AND loc.LocationNo=b.LocationNo AND loc.IsActive=1
WHERE b.SiteCode=@SiteCode AND b.PartNo=@PartNo
  AND LEN(l.LotNo)>=13
  AND b.StockState IN('AVAILABLE','FG')
  AND b.OnHandQty>b.ReservedQty
ORDER BY CASE WHEN LEN(l.LotNo)>=20 THEN 0 ELSE 1 END,l.FifoAtUtc,l.LotNo,b.LocationNo;";
        await using var command = new SqlCommand(sql, connection);
        command.Parameters.AddWithValue("@SiteCode", siteCode);
        command.Parameters.AddWithValue("@PartNo", partNo);
        await using var reader = await command.ExecuteReaderAsync();
        if (!await reader.ReadAsync())
            throw new InvalidOperationException("BLOCKED: selected test line has no available inventory LOT with a 13/20-character key. Choose a disposable line with stock.");
        return new AvailableLot(reader.GetString(0));
    }

    private static async Task ExpectSuccessfulAllocationAndRollbackAsync(string connectionString,
        Guid sessionId, long lineId, string qr, string siteCode, string factoryPartNo,
        string partNo, string? lotNo, string? orderNo, string pairing, string description)
    {
        await using var connection = new SqlConnection(connectionString);
        await connection.OpenAsync();
        await using var transaction = (SqlTransaction)await connection.BeginTransactionAsync();
        try
        {
            await using var command = CreateScanCommand(connection, transaction, sessionId, lineId,
                qr, partNo, lotNo, orderNo, pairing);
            var allocatedLotIds = new List<long>();
            await using (var reader = await command.ExecuteReaderAsync())
            {
                if (!await reader.ReadAsync() || !string.Equals(reader["ScanStatus"].ToString(), "ALLOCATED", StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("FAIL: SQL did not allocate configured scan: " + description);
                if (!await reader.NextResultAsync())
                    throw new InvalidOperationException("FAIL: SQL did not return allocation rows: " + description);
                while (await reader.ReadAsync())
                    allocatedLotIds.Add(Convert.ToInt64(reader["MaterialLotId"]));
            }
            if (allocatedLotIds.Count == 0)
                throw new InvalidOperationException("FAIL: SQL returned zero allocation rows: " + description);

            if (!string.IsNullOrWhiteSpace(lotNo))
            {
                foreach (long materialLotId in allocatedLotIds.Distinct())
                {
                    const string lotSql = @"
SELECT TOP(1) LotNo
FROM MES.vw_FVN_InventoryLotBalance
WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@MaterialLotId;";
                    await using var lotCommand = new SqlCommand(lotSql, connection, transaction);
                    lotCommand.Parameters.AddWithValue("@SiteCode", siteCode);
                    lotCommand.Parameters.AddWithValue("@PartNo", factoryPartNo);
                    lotCommand.Parameters.AddWithValue("@MaterialLotId", materialLotId);
                    var allocatedLot = Convert.ToString(await lotCommand.ExecuteScalarAsync()) ?? string.Empty;
                    if (allocatedLot.Length < lotNo.Length
                        || !string.Equals(allocatedLot.Substring(0, lotNo.Length), lotNo, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidOperationException("FAIL: LOT pairing allocated a LOT outside the parsed 13/20-character key.");
                }
            }
            Console.WriteLine("PASS: SQL allocation — " + description);
        }
        finally
        {
            try { await transaction.RollbackAsync(); } catch { /* rollback if XACT_ABORT already ended it */ }
        }
    }

    private static async Task ExpectSqlErrorAsync(string connectionString, Guid sessionId, long lineId,
        string qr, string partNo, string lotNo, string orderNo, string pairing, int expectedError, string description)
    {
        await using var connection = new SqlConnection(connectionString);
        await connection.OpenAsync();
        await using var transaction = (SqlTransaction)await connection.BeginTransactionAsync();
        try
        {
            await using var command = CreateScanCommand(connection, transaction, sessionId, lineId,
                qr, partNo, lotNo, orderNo, pairing);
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
            try { await transaction.RollbackAsync(); } catch { /* rollback if XACT_ABORT already ended it */ }
        }
    }

    private static SqlCommand CreateScanCommand(SqlConnection connection, SqlTransaction transaction,
        Guid sessionId, long lineId, string qr, string partNo, string? lotNo, string? orderNo, string pairing)
    {
        var command = new SqlCommand("MES.usp_FVN_Delivery_ScanAndAllocate", connection, transaction)
        {
            CommandType = CommandType.StoredProcedure,
            CommandTimeout = 60
        };
        command.Parameters.AddWithValue("@DeliverySessionId", sessionId);
        command.Parameters.AddWithValue("@DeliverySessionLineId", lineId);
        command.Parameters.AddWithValue("@QrPayload", qr);
        var quantity = command.Parameters.Add("@ScanQty", SqlDbType.Decimal);
        quantity.Precision = 19;
        quantity.Scale = 6;
        quantity.Value = 0.000001m;
        command.Parameters.AddWithValue("@ScannedBy", "PCTP_QC_MIGRATION162");
        command.Parameters.AddWithValue("@ScannerStationCode", "QC-ROLLBACK");
        command.Parameters.Add("@DeliveryScanId", SqlDbType.BigInt).Direction = ParameterDirection.Output;
        command.Parameters.AddWithValue("@ParsedPartNo", partNo);
        command.Parameters.AddWithValue("@ParsedLotNo", (object?)lotNo ?? DBNull.Value);
        command.Parameters.AddWithValue("@ParsedOrderNo", (object?)orderNo ?? DBNull.Value);
        command.Parameters.AddWithValue("@Pairing", pairing);
        return command;
    }

    private static string? GetOption(string[] args, string name)
    {
        for (var i = 0; i < args.Length - 1; i++)
            if (string.Equals(args[i], name, StringComparison.OrdinalIgnoreCase))
                return args[i + 1];
        return null;
    }
}
