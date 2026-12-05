using System;
using System.Collections.Generic;

namespace PCTP.Common
{
    /// <summary>
    /// Canonical LOT identity carried from scan resolution through repositories and reports.
    /// LayoutId is authoritative; LOT text is never used to guess a layout.
    /// </summary>
    public sealed class MaterialLotContext
    {
        public string SiteCode { get; private set; }
        public string LotType { get; private set; }
        public long LayoutId { get; private set; }
        public long MaterialLotId { get; private set; }
        public string LotNo { get; private set; }
        public string GearCode { get; private set; }
        public LotNoLayout Layout { get; private set; }

        private MaterialLotContext(string siteCode, string lotType, long materialLotId,
            string lotNo, string gearCode, LotNoLayout layout)
        {
            SiteCode = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            LotType = (lotType ?? string.Empty).Trim().ToUpperInvariant();
            MaterialLotId = materialLotId;
            LotNo = (lotNo ?? string.Empty).Trim();
            GearCode = (gearCode ?? string.Empty).Trim();
            Layout = layout;
            LayoutId = layout.LayoutId;
        }

        public static MaterialLotContext Create(long materialLotId, string lotNo,
            string gearCode, LotNoLayout layout)
        {
            if (layout == null) throw new ArgumentNullException("layout");
            layout.Validate();
            if (materialLotId <= 0) throw new ArgumentOutOfRangeException("materialLotId");
            if (string.IsNullOrWhiteSpace(lotNo)) throw new ArgumentException("LotNo is required.", "lotNo");

            var context = new MaterialLotContext(layout.SiteCode, layout.LotType, materialLotId,
                lotNo, gearCode, layout);
            LotNoParts parts = LotNoLayoutReader.Read(layout, context.LotNo);
            if (!layout.IsExternal &&
                !string.Equals(context.GearCode, parts.GearCode, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("GearCode snapshot does not match the stored LOT layout.");
            if (layout.IsExternal && context.GearCode.Length != 0)
                throw new InvalidOperationException("EXTERNAL LOT must not carry a generated GearCode.");
            return context;
        }

        public LotNoParts Read()
        {
            return LotNoLayoutReader.Read(Layout, LotNo);
        }

        /// <summary>
        /// Accepts either the exact canonical LOT or a printed LabelNo (LOT + 4-digit counter + 4-digit qty).
        /// The suffix is removed only when the remaining prefix validates against this exact stored layout
        /// and equals this MaterialLot's canonical LOT.
        /// </summary>
        public bool TryNormalizeScannedValue(string scannedValue, out string canonicalLotNo,
            out string counter, out string quantity)
        {
            canonicalLotNo = counter = quantity = string.Empty;
            if (string.IsNullOrWhiteSpace(scannedValue)) return false;

            string value = scannedValue.Trim();
            if (string.Equals(value, LotNo, StringComparison.OrdinalIgnoreCase))
            {
                canonicalLotNo = LotNo;
                return true;
            }

            string candidateLot;
            if (!LotNoLayoutReader.TryStripLabelSuffix(value, Layout,
                out candidateLot, out counter, out quantity))
            {
                counter = quantity = string.Empty;
                return false;
            }

            if (!string.Equals(candidateLot, LotNo, StringComparison.OrdinalIgnoreCase))
            {
                counter = quantity = string.Empty;
                return false;
            }

            canonicalLotNo = LotNo;
            return true;
        }
    }
}
