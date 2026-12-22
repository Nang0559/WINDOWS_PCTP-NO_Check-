using System;
using System.Data;
using PCTP.Modules.KhoLinhKien.Reports;
using PCTP.Shared.Labels;

namespace PCTP.Modules.KhoLinhKien
{
    /// <summary>
    /// Tem HU linh kiện gửi nhà cung cấp, khổ A4 ngang 4 cột x 4 hàng = 16 tem/trang (có Maker, PartName như tem cũ).
    /// Mã COMPONENT_CARTON giữ nguyên để layout đã chỉnh trong Report Designer (nếu còn) tiếp tục dùng được.
    /// Danh tính trên tem lấy từ snapshot QR v3; xem <see cref="ComponentPoLabelData"/>.
    /// </summary>
    public static class ComponentLabelCatalog
    {
        public const string CartonCode = "COMPONENT_CARTON";

        public static LabelDefinition Carton { get { return LabelCatalog.Get(CartonCode); } }

        public static void Register()
        {
            LabelCatalog.Register(new LabelDefinition(CartonCode, "Tem HU linh kiện gửi NCC (QR v3)", "A4 ngang, 4 cột x 4 hàng = 16 tem / trang",
                () => new ComponentCartonLabelReport(), CartonSample, raw => ComponentPoLabelData.PrepareSheet(raw, DateTime.Now)));
        }

        /// <summary>Các cột MES.usp_FVN_ComponentPO_LabelList (migration 387 + 388).</summary>
        private static DataTable CartonSample()
        {
            var t = new DataTable();
            t.Columns.Add("ComponentLotId", typeof(long));
            t.Columns.Add("LineNo", typeof(int));
            t.Columns.Add("TemNo", typeof(int));
            t.Columns.Add("PartNo", typeof(string));
            t.Columns.Add("PartDescription", typeof(string));
            t.Columns.Add("LotNo", typeof(string));
            t.Columns.Add("IssuedQty", typeof(decimal));
            t.Columns.Add("QrPayload", typeof(string));
            t.Columns.Add("SupplierCode", typeof(string));
            t.Columns.Add("SupplierName", typeof(string));
            t.Columns.Add("PurchaseOrderNo", typeof(string));
            t.Columns.Add("ContainerCode", typeof(string));
            t.Columns.Add("LotIssueDate", typeof(DateTime));
            for (int i = 1; i <= 16; i++)
            {
                t.Rows.Add((long)i, 10, i, "23123-KPH-9002", "RETAINER SPRING", "261207A0021A02E3", 2400m,
                    FvnLabelSampleQr.Build(FvnLabelCodec.CategoryComponent, FvnLabelCodec.TypeCarton, "23123-KPH-9002", "261207A0021A02E3", 2400m, "PCS", i),
                    "100018", "Cong ty co phan Xich Lip Dong Anh", "PO-SAMPLE", "TEM-PO-SAMPLE-" + i, DateTime.Today);
            }
            return t;
        }
    }
}
