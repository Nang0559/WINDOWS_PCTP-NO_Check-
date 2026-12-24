using System;
using System.Data;

namespace PCTP.Shared.Labels
{
    /// <summary>Rejects missing, invalid, or mixed label batches before a v3 print template is opened.</summary>
    public static class FvnLabelBatchValidator
    {
        public static void DemandFvnV3(DataTable labels)
        {
            if (labels == null || labels.Rows.Count == 0)
                throw new InvalidOperationException("Không có tem FVN v3 để in.");
            if (!labels.Columns.Contains(HandlingUnitLabelData.QrColumn))
                throw new InvalidOperationException("Dữ liệu tem thiếu cột QR FVN v3.");

            foreach (DataRow row in labels.Rows)
            {
                string qr = row[HandlingUnitLabelData.QrColumn] == DBNull.Value
                    ? string.Empty
                    : Convert.ToString(row[HandlingUnitLabelData.QrColumn]).Trim();
                FvnLabelSnapshot snapshot;
                string error;
                if (!FvnLabelCodec.IsReference(qr) && !FvnLabelCodec.TryDecode(qr, out snapshot, out error))
                    throw new InvalidOperationException("Từ chối in tem không hợp lệ theo FVN v3: " + error);
            }
        }
    }
}
