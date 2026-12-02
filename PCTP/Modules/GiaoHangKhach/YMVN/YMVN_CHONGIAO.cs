using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Data;
using System.Drawing;
using System.Text;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using PCTP.QRCODE_HVN.YMN;
using PCTP.Common;

namespace PCTP.YMN
{
    public partial class YMVN_CHONGIAO : DevExpress.XtraEditors.XtraForm
    {
        public YMVN_CHONGIAO()
        {
            InitializeComponent();
        }
        public static string MP_SP;
        private void simpleButton1_Click(object sender, EventArgs e)
        {
            
            WarehouseProcessNavigator.OpenGiaoHangCustomerPicker(this);
            this.Close();
        }
    }
}