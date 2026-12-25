using System;
using System.Collections.Generic;
using System.Data;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Đăng ký tem CARTON / PALLET theo chuẩn FVN (UNIFIED_LABEL_STANDARD.md §5) vào <see cref="LabelCatalog"/>,
    /// để xem trước / in / thiết kế layout đi qua cửa chung <see cref="LabelReportService"/>.
    /// Dữ liệu thô PHẢI là bảng do <see cref="FvnLabelPrintTable"/> dựng (từ snapshot đã mã hóa vào QR); bảng thiếu cột bị từ chối
    /// để chữ in không bao giờ được tự ghép ngoài snapshot (acceptance #22).
    /// </summary>
    public static class FvnLabelCatalog
    {
        public const string CartonCode = "FVN_CARTON";
        public const string PalletCode = "FVN_PALLET";

        public static LabelDefinition Carton { get { return LabelCatalog.Get(CartonCode); } }
        public static LabelDefinition Pallet { get { return LabelCatalog.Get(PalletCode); } }

        public static void Register()
        {
            LabelCatalog.Register(new LabelDefinition(CartonCode, "Tem CARTON FVN (QR v3)", LabelLayoutStandard.Carton,
                () => new FvnLabelReport(), CartonSample, raw => PrepareStandardTable(raw, "FVN - CARTON")));
            LabelCatalog.Register(new LabelDefinition(PalletCode, "Tem PALLET FVN (QR v3)", LabelLayoutStandard.Pallet,
                () => new FvnLabelReport(), PalletSample, raw => PrepareStandardTable(raw, "FVN - PALLET"), LabelLayoutKind.PalletA5Portrait));
        }

        /// <summary>Chặn bảng không do <see cref="FvnLabelPrintTable"/> dựng (thiếu cột chuẩn) trước khi gắn vào report.</summary>
        private static DataTable PrepareStandardTable(DataTable raw, string defaultTitle)
        {
            string[] required =
            {
                FvnLabelPrintTable.ColTitle, FvnLabelPrintTable.ColLabelId, FvnLabelPrintTable.ColPartNo, FvnLabelPrintTable.ColSite,
                FvnLabelPrintTable.ColLotLinesText, FvnLabelPrintTable.ColShowTotal, FvnLabelPrintTable.ColTotalText, FvnLabelPrintTable.ColQrPayload
            };
            bool standard = true;
            foreach (string col in required) if (!raw.Columns.Contains(col)) standard = false;
            if (standard)
            {
                if (!raw.Columns.Contains(FvnLabelPrintTable.ColMetaText)) raw.Columns.Add(FvnLabelPrintTable.ColMetaText, typeof(string));
                return raw;
            }

            string qrColumn = raw.Columns.Contains(FvnLabelPrintTable.ColQrPayload) ? FvnLabelPrintTable.ColQrPayload : raw.Columns.Contains("QRCODE") ? "QRCODE" : null;
            if (qrColumn == null)
                throw new InvalidOperationException("Dữ liệu tem cần có QrPayload hoặc QRCODE.");
            bool fvnPayloads = true;
            foreach (DataRow source in raw.Rows)
            {
                string qr = Pick(source, qrColumn);
                FvnLabelSnapshot snapshot; string error, referenceId;
                if (!FvnLabelCodec.TryDecode(qr, out snapshot, out error) && !FvnLabelCodec.TryParseReference(qr, out referenceId))
                { fvnPayloads = false; break; }
            }
            if (fvnPayloads && raw.Rows.Count > 0)
            {
                DataTable parsed = HandlingUnitLabelData.Prepare(raw);
                if (!parsed.Columns.Contains(FvnLabelPrintTable.ColMetaText)) parsed.Columns.Add(FvnLabelPrintTable.ColMetaText, typeof(string));
                return parsed;
            }
            DataTable result = FvnLabelPrintTable.CreateStandardSchema();
            foreach (DataRow source in raw.Rows)
            {
                DataRow row = result.NewRow();
                string qty = Pick(source, "TotalText", "QtyText", "Qty", "IssuedQty", "Quantity9");
                string title = Pick(source, FvnLabelPrintTable.ColTitle);
                row[FvnLabelPrintTable.ColTitle] = title.Length == 0 ? defaultTitle : title;
                row[FvnLabelPrintTable.ColLabelId] = Pick(source, "LabelId", "LabelNo", "ContainerCode", "ItemLotCode", "SeqText");
                row[FvnLabelPrintTable.ColPartNo] = Pick(source, "PartNo", "ProductPartNo", "ItemCode");
                row[FvnLabelPrintTable.ColSite] = Pick(source, "Site", "SiteCode");
                row[FvnLabelPrintTable.ColLotLinesText] = Pick(source, "LotLinesText", "LotListMultiline", "LotDisplayText", "LotNo", "LotText", "InternalLotNo", "ItemLotCode");
                row[FvnLabelPrintTable.ColShowTotal] = false;
                row[FvnLabelPrintTable.ColTotalText] = qty;
                row[FvnLabelPrintTable.ColQrPayload] = Pick(source, "QrPayload", "QRCODE");
                row[FvnLabelPrintTable.ColMetaText] = BuildMeta(source);
                result.Rows.Add(row);
            }
            if (result.Rows.Count == 0) throw new InvalidOperationException("Không có dòng tem để in.");
            return result;
        }

        private static string Pick(DataRow row, params string[] names)
        {
            foreach (string name in names)
                if (row.Table.Columns.Contains(name) && row[name] != DBNull.Value)
                {
                    string value = Convert.ToString(row[name]).Trim();
                    if (value.Length > 0) return value;
                }
            return string.Empty;
        }

        private static string BuildMeta(DataRow row)
        {
            var values = new List<string>();
            foreach (string name in new[] { "PartDescription", "SupplierName", "SupplierCode", "PurchaseOrderNo", "OrderNo", "ShiftText", "DateText", "FactoryName", "DepartmentLine", "FactoryAddress", "OriginText", "CustomerText", "DestinationText", "SequenceText", "Model" })
            {
                string value = Pick(row, name);
                if (value.Length > 0) values.Add(value);
            }
            return string.Join(" | ", values);
        }

        private static DataTable CartonSample()
        {
            return FvnLabelPrintTable.Build(new FvnLabelSnapshot
            {
                LabelId = "01JQ8X7K2M9ABCDEF012345678",
                LabelCategory = FvnLabelCodec.CategoryFg,
                LabelType = FvnLabelCodec.TypeCarton,
                PartNo = "ABC-001",
                Site = "VN2W",
                Contents = new List<FvnLabelContent>
                {
                    new FvnLabelContent("26A12001-A", 60m, "PCS"),
                    new FvnLabelContent("26A12001-B", 40m, "PCS")
                }
            });
        }

        private static DataTable PalletSample()
        {
            return FvnLabelPrintTable.Build(new FvnLabelSnapshot
            {
                LabelId = "01JQ8X7K2M9ABCDEF012345679",
                LabelCategory = FvnLabelCodec.CategoryFg,
                LabelType = FvnLabelCodec.TypePallet,
                PartNo = "ABC-001",
                Site = "VN2W",
                Contents = new List<FvnLabelContent>
                {
                    new FvnLabelContent("26A12001-A", 60m, "PCS"),
                    new FvnLabelContent("26A12001-B", 140m, "PCS"),
                    new FvnLabelContent("26A12001-C", 100m, "PCS")
                }
            });
        }
    }
}
