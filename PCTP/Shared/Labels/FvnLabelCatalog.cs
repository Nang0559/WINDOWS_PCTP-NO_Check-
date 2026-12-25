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
                () => new FvnLabelReport(), CartonSample, RequireFvnTable));
            LabelCatalog.Register(new LabelDefinition(PalletCode, "Tem PALLET FVN (QR v3)", LabelLayoutStandard.Pallet,
                () => new FvnLabelReport(), PalletSample, RequireFvnTable, LabelLayoutKind.PalletA5Portrait));
        }

        /// <summary>Chặn bảng không do <see cref="FvnLabelPrintTable"/> dựng (thiếu cột chuẩn) trước khi gắn vào report.</summary>
        private static DataTable RequireFvnTable(DataTable raw)
        {
            string[] required =
            {
                FvnLabelPrintTable.ColTitle, FvnLabelPrintTable.ColLabelId, FvnLabelPrintTable.ColPartNo, FvnLabelPrintTable.ColSite,
                FvnLabelPrintTable.ColLotLinesText, FvnLabelPrintTable.ColShowTotal, FvnLabelPrintTable.ColTotalText, FvnLabelPrintTable.ColQrPayload
            };
            foreach (string col in required)
                if (!raw.Columns.Contains(col))
                    throw new InvalidOperationException("Dữ liệu tem FVN thiếu cột '" + col + "'. Hãy dựng bằng FvnLabelPrintTable.Build/BuildFromQr.");
            return raw;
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
