using System.Collections.Generic;

namespace PCTP.Modules.GiaoHangKhach.Configuration
{
    /// <summary>
    /// Định nghĩa tem mặc định cho khách chưa khai báo Delivery.Labels, tương đương cách tách cứng trước đây
    /// (khách kiểu HVN, không Gear). Chỉ dùng khi profile không có Formats; profile có Formats luôn thắng.
    /// Khách có Gear (YMVN) phải khai báo tường minh vì vị trí Gear phụ thuộc layout LOT.
    /// Lớp này không phụ thuộc SQL/UI để test độc lập.
    /// </summary>
    public static class DefaultCustomerLabelSpec
    {
        /// <summary>
        /// Tem khách HVN dạng "LOT:MÃ:MÃ  &lt;xuống dòng&gt;REF;SL;MÃ;", ví dụ
        /// 26121106004582:28130KWW 7403:28130KWW 7403  ⏎ zzz;100;3c4;
        /// Chỉ nhận PartNo (bỏ khoảng trắng) và Qty. LOT trên tem khách là LOT riêng của khách,
        /// không phải LOT FCC nên cố ý KHÔNG ánh xạ vào LotNo (LotNo của cặp tem lấy từ tem FCC).
        /// </summary>
        public const string HvnTaggedPattern =
            @"^(?<Lot>[A-Z0-9]+):(?<Part>[A-Z0-9][A-Z0-9 \-]*?):(?<Part2>[A-Z0-9][A-Z0-9 \-]*?)"
            + @"[\s\u001C-\u001F\u0004]*(?<Ref>[^;\s]*);(?<Qty>\d+);(?<Code>[^;]*);?$";

        /// <summary>null khi khách cần khai báo tường minh (CoGear).</summary>
        public static CustomerLabelSpec Create(bool coGear, bool coNhieuNhaMay)
        {
            if (coGear) return null;

            var spec = new CustomerLabelSpec();
            if (!coNhieuNhaMay) spec.Formats.Add(Fcc6());
            spec.Formats.Add(Fcc4());
            spec.Formats.Add(HvnTagged());
            spec.Formats.Add(HvnDelimited());
            return spec;
        }

        private static CustomerLabelField F(string key, int index, bool required = true, string type = "STRING", bool removeSpaces = false)
        {
            return new CustomerLabelField { Key = key, Index = index, Required = required, Type = type, RemoveSpaces = removeSpaces };
        }

        private static CustomerLabelFormat Fcc6()
        {
            return new CustomerLabelFormat
            {
                Name = "FCC-6", Role = LabelRole.Fcc, Mode = LabelMode.Delimited, Delimiter = ":", FieldCount = 6,
                Fields = new List<CustomerLabelField>
                {
                    F(LabelKey.LotNo, 0), F(LabelKey.PartNo, 1, removeSpaces: true), F(LabelKey.Date, 2, required: false),
                    F(LabelKey.Qty, 3, type: "INT"), F(LabelKey.Counter, 4), F(LabelKey.TemCode, 5)
                }
            };
        }

        private static CustomerLabelFormat Fcc4()
        {
            return new CustomerLabelFormat
            {
                Name = "FCC-4", Role = LabelRole.Fcc, Mode = LabelMode.Delimited, Delimiter = ":", FieldCount = 4,
                Fields = new List<CustomerLabelField>
                {
                    F(LabelKey.LotNo, 0), F(LabelKey.PartNo, 1, removeSpaces: true), F(LabelKey.Date, 2, required: false),
                    F(LabelKey.Qty, 3, type: "INT")
                }
            };
        }

        private static CustomerLabelFormat HvnTagged()
        {
            return new CustomerLabelFormat
            {
                Name = "HVN-TAGGED", Role = LabelRole.Customer, Pairing = LabelPairing.Lot,
                Mode = LabelMode.Regex, Pattern = HvnTaggedPattern,
                Fields = new List<CustomerLabelField>
                {
                    new CustomerLabelField { Key = LabelKey.PartNo, Group = "Part", RemoveSpaces = true },
                    new CustomerLabelField { Key = LabelKey.Qty, Group = "Qty", Type = "INT" }
                }
            };
        }

        private static CustomerLabelFormat HvnDelimited()
        {
            return new CustomerLabelFormat
            {
                Name = "HVN", Role = LabelRole.Customer, Pairing = LabelPairing.Lot,
                Mode = LabelMode.Delimited, Delimiter = ":", MinFieldCount = 5,
                Fields = new List<CustomerLabelField>
                {
                    F(LabelKey.LotNo, 0), F(LabelKey.PartNo, 1, removeSpaces: true), F(LabelKey.Qty, 3, type: "INT")
                }
            };
        }
    }
}
