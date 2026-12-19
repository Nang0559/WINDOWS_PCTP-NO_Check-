using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.NhapKho.ComponentReceiving
{
    /// <summary>Persistence adapter for the MES-owned component receipt procedure.</summary>
    public sealed class ComponentReceivingRepository : IComponentReceivingRepository
    {
    private static bool HasColumn(IDataRecord record, string columnName)
    {
        for (int i = 0; i < record.FieldCount; i++)
        {
            if (string.Equals(record.GetName(i), columnName, StringComparison.OrdinalIgnoreCase))
                return true;
        }
        return false;
    }


        private readonly string _connectionString;

        public ComponentReceivingRepository(string connectionString = null)
        {
            _connectionString = connectionString
                ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public ComponentReceiptResult Post(ComponentReceiptRequest request)
        {
            using (var connection = new SqlConnection(_connectionString))
            using (var command = new SqlCommand("MES.usp_FVN_ComponentReceipt_PostScheduled", connection))
            {
                command.CommandType = CommandType.StoredProcedure;
                command.CommandTimeout = 60;
                command.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = request.SiteCode;
                command.Parameters.Add("@ReceiptNo", SqlDbType.NVarChar, 80).Value = request.ReceiptNo;
                command.Parameters.Add("@QrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = request.QrPayload;
                var quantity = command.Parameters.Add("@Quantity", SqlDbType.Decimal);
                quantity.Precision = 19;
                quantity.Scale = 6;
                quantity.Value = request.Quantity;
                command.Parameters.Add("@TargetSlotId", SqlDbType.Int).Value = request.TargetSlotId;
                command.Parameters.Add("@ReceivedBy", SqlDbType.NVarChar, 100).Value = request.ReceivedBy;
                command.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 180).Value = request.IdempotencyKey;
                command.Parameters.Add("@DeliveryScheduleId", SqlDbType.BigInt).Value = request.DeliveryScheduleId.HasValue ? (object)request.DeliveryScheduleId.Value : DBNull.Value;
                command.Parameters.Add("@LabelTemplateCode", SqlDbType.NVarChar, 80).Value = string.IsNullOrWhiteSpace(request.LabelTemplateCode) ? (object)DBNull.Value : request.LabelTemplateCode.Trim();
                command.Parameters.Add("@LabelTemplateVersion", SqlDbType.NVarChar, 40).Value = string.IsNullOrWhiteSpace(request.LabelTemplateVersion) ? (object)DBNull.Value : request.LabelTemplateVersion.Trim();

                connection.Open();
                ComponentReceiptResult result = null;
                using (var reader = command.ExecuteReader())
                {
                    do
                    {
                        if (HasColumn(reader, "ComponentReceiptLineId") &&
                            HasColumn(reader, "InventoryTransactionId") &&
                            HasColumn(reader, "ComponentReceiptId"))
                        {
                            if (reader.Read())
                            {
                                result = new ComponentReceiptResult
                                {
                                    ComponentReceiptId = Convert.ToInt64(reader["ComponentReceiptId"]),
                                    ComponentReceiptLineId = Convert.ToInt64(reader["ComponentReceiptLineId"]),
                                    InventoryTransactionId = Convert.ToInt64(reader["InventoryTransactionId"]),
                                    ComponentLotId = Convert.ToInt64(reader["ComponentLotId"]),
                                    MaterialLotId = Convert.ToInt64(reader["MaterialLotId"]),
                                    ReceivedQty = Convert.ToDecimal(reader["ReceivedQty"])
                                };
                            }
                        }
                        /* Read every result set: an error raised after the inner receipt result
                           (schedule checks, COMMIT) only surfaces on NextResult. Last match wins. */
                    }
                    while (reader.NextResult());
                }
                if (result == null)
                    throw new InvalidOperationException("Thủ tục nhận linh kiện không trả về kết quả chứng từ.");

                /* The MES receipt procedure creates/synchronizes the HU before it commits. */
                using (var huCommand = new SqlCommand(
                    "SELECT r.ReceivedHandlingUnitId,r.ReceivedLabelPrintId,h.QrPayload,l.LifecycleState FROM MES.FVN_ComponentReceiptLine r JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=r.ReceivedHandlingUnitId LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId WHERE r.ComponentReceiptLineId=@ComponentReceiptLineId",
                    connection))
                {
                    huCommand.CommandTimeout = 30;
                    huCommand.Parameters.Add("@ComponentReceiptLineId", SqlDbType.BigInt).Value = result.ComponentReceiptLineId;
                    using (var huReader = huCommand.ExecuteReader(CommandBehavior.SingleRow))
                    {
                        if (!huReader.Read())
                            throw new InvalidOperationException("Phiếu đã nhận nhưng không tìm thấy HU tương ứng với QR tem linh kiện.");
                        result.ReceivedHandlingUnitId = Convert.ToInt64(huReader["ReceivedHandlingUnitId"]);
                        result.ReceivedLabelPrintId = huReader["ReceivedLabelPrintId"] == DBNull.Value ? (long?)null : Convert.ToInt64(huReader["ReceivedLabelPrintId"]);
                        result.ReceivedHandlingUnitQr = Convert.ToString(huReader["QrPayload"]);
                        result.ReceivedHandlingUnitLifecycleState = Convert.ToString(huReader["LifecycleState"]);
                        if (!string.Equals(result.ReceivedHandlingUnitLifecycleState, "IN_STOCK", StringComparison.OrdinalIgnoreCase))
                            throw new InvalidOperationException("HU nhận linh kiện chưa ở lifecycle IN_STOCK; cần đối soát trước khi tiếp tục.");
                    }
                }
                return result;
            }
        }
    }
}