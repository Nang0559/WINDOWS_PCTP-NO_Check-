using System;
using System.Drawing;
using System.Collections;
using System.ComponentModel;
using DevExpress.XtraReports.UI;

namespace PCTP.QRCODE_HVN.Report
{
    public partial class YMVN : DevExpress.XtraReports.UI.XtraReport
    {
        public YMVN()
        {
            InitializeComponent();
            xrBarCode1.BeforePrint += (s, e) =>
            {
                if (RowCount > 0)
                    PCTP.Shared.Labels.FvnLabelCatalog.RequireV3(Convert.ToString(GetCurrentColumnValue("QRCODE")), CurrentRowIndex + 1);
            };
        }

    }
}
