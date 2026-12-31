using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Cổng "bắn đủ linh kiện mới được xác nhận công đoạn" (migration 444). SQL chặn lại lần nữa ở 446,
    /// nên bỏ qua phải được ghi log ngay trước khi hoàn thành công đoạn.
    /// </summary>
    internal static class ConsumeScanGate
    {
        private const string Title = "Kiểm tra tiêu hao linh kiện";

        public static bool Allow(IWin32Window owner, OperationConsumptionPanel panel, long productionLotId,
            string operationNo, decimal inputQty, bool canApprove)
        {
            if (inputQty <= 0m) return true;
            // Không kiểm được thì không cho qua.
            if (panel == null || panel.LotId != productionLotId)
                throw new InvalidOperationException("Khung tiêu hao chưa tải đúng LOT. Chọn lại công đoạn rồi xác nhận.");

            List<string> shortages = panel.FindShortages(inputQty);
            if (shortages.Count == 0) return true;

            string text = string.Join(Environment.NewLine, shortages);
            string head = "Công đoạn " + (operationNo ?? string.Empty).Trim() + ", SL đầu vào " +
                inputQty.ToString("#,##0.###") + ": chưa bắn đủ linh kiện.\n" + text;
            if (!RequireScan(productionLotId))
                return XtraMessageBox.Show(owner,
                    head + "\n\nMã hàng này KHÔNG bắt buộc quét (RequireScan = 0). Vẫn xác nhận hoàn thành công đoạn?",
                    Title, MessageBoxButtons.YesNo, MessageBoxIcon.Warning) == DialogResult.Yes;

            if (!canApprove)
            {
                XtraMessageBox.Show(owner, "BỊ CHẶN HOÀN THÀNH. " + head +
                    "\n\nMã hàng này bắt buộc quét đủ. Tiêu hao cho đủ (được bắn nhiều đợt), " +
                    "hoặc nhờ người có quyền APPROVE xác nhận bỏ qua kèm lý do.",
                    Title, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return false;
            }

            string reason = AskReason(owner, text);
            if (reason == null) return false;
            FvnGateSql.Query("MES.usp_FVN_ConsumeBypass_Log", cmd =>
            {
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                cmd.Parameters.Add("@OperationNo", SqlDbType.NVarChar, 40).Value = (operationNo ?? string.Empty).Trim();
                var quantity = cmd.Parameters.Add("@InputQty", SqlDbType.Decimal);
                quantity.Precision = 19;
                quantity.Scale = 6;
                quantity.Value = inputQty;
                cmd.Parameters.Add("@ShortageText", SqlDbType.NVarChar, -1).Value = text;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = reason;
                cmd.Parameters.Add("@ApprovedBy", SqlDbType.NVarChar, 100).Value = AuthorizationGuard.ActorCode;
            });
            return true;
        }

        private static bool RequireScan(long productionLotId)
        {
            DataTable table = FvnGateSql.Query("MES.usp_FVN_ConsumeScanPolicy_GetForLot", cmd =>
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId);
            return table.Rows.Count == 0 || Convert.ToBoolean(table.Rows[0]["RequireScan"]);
        }

        private static string AskReason(IWin32Window owner, string shortages)
        {
            using (var form = new XtraForm
            {
                Text = "Bỏ qua bắn linh kiện", ClientSize = new Size(520, 300),
                StartPosition = FormStartPosition.CenterParent, FormBorderStyle = FormBorderStyle.FixedDialog,
                MaximizeBox = false, MinimizeBox = false
            })
            {
                var list = new MemoEdit { Text = shortages, Left = 12, Top = 12, Width = 496, Height = 130 };
                list.Properties.ReadOnly = true;
                var label = new LabelControl { Text = "Lý do (ít nhất 10 ký tự):", Left = 12, Top = 152 };
                var reason = new MemoEdit { Left = 12, Top = 172, Width = 496, Height = 76 };
                reason.Properties.MaxLength = 400;
                var ok = new SimpleButton { Text = "XÁC NHẬN BỎ QUA", Left = 262, Top = 260, Width = 140, Enabled = false };
                var cancel = new SimpleButton { Text = "Hủy", Left = 412, Top = 260, Width = 96, DialogResult = DialogResult.Cancel };
                reason.EditValueChanged += (s, e) => ok.Enabled = reason.Text.Trim().Length >= 10;
                ok.Click += (s, e) => form.DialogResult = DialogResult.OK;
                form.Controls.AddRange(new Control[] { list, label, reason, ok, cancel });
                form.CancelButton = cancel;
                return form.ShowDialog(owner) == DialogResult.OK ? reason.Text.Trim() : null;
            }
        }
    }

    /// <summary>Quy cách đóng gói THÀNH PHẨM theo Site + Part của LOT (migration 443).</summary>
    internal sealed class FormFgPackSpecDialog : XtraForm
    {
        private readonly SpinEdit _carton = new SpinEdit { Left = 170, Top = 72, Width = 150 };
        private readonly SpinEdit _pallet = new SpinEdit { Left = 170, Top = 106, Width = 150 };
        private readonly LabelControl _part = new LabelControl { Left = 16, Top = 20 };
        private readonly SimpleButton _save = new SimpleButton { Text = "LƯU", Left = 130, Top = 150, Width = 90, Enabled = false };
        private readonly long _productionLotId;
        private string _siteCode;
        private string _partNo;

        public FormFgPackSpecDialog(long productionLotId)
        {
            _productionLotId = productionLotId;
            Text = "Quy cách đóng gói thành phẩm";
            ClientSize = new Size(340, 195);
            StartPosition = FormStartPosition.CenterParent;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = MinimizeBox = false;

            foreach (SpinEdit edit in new[] { _carton, _pallet })
            {
                edit.Properties.IsFloatValue = false;
                edit.Properties.MinValue = 0;
                edit.Properties.MaxValue = 9999;
            }
            var cancel = new SimpleButton { Text = "Hủy", Left = 230, Top = 150, Width = 90, DialogResult = DialogResult.Cancel };
            _save.Click += (s, e) => Save();
            Controls.AddRange(new Control[]
            {
                _part,
                new LabelControl { Text = "SL / thùng (bắt buộc)", Left = 16, Top = 75 }, _carton,
                new LabelControl { Text = "SL / palet (0 = bỏ trống)", Left = 16, Top = 109 }, _pallet,
                _save, cancel
            });
            CancelButton = cancel;
            Load += (s, e) => LoadSpec();
        }

        private void LoadSpec()
        {
            try
            {
                DataTable table = FvnGateSql.Query("MES.usp_FVN_ProductionPackSpec_GetForLot", cmd =>
                    cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = _productionLotId);
                if (table.Rows.Count != 1) throw new InvalidOperationException("Không xác định được Part của LOT.");
                DataRow row = table.Rows[0];
                _siteCode = Convert.ToString(row["SiteCode"]);
                _partNo = Convert.ToString(row["PartNo"]);
                _part.Text = "Site " + _siteCode + "  •  " + _partNo;
                _carton.Value = row["QtyPerCarton"] == DBNull.Value ? 0 : Convert.ToInt32(row["QtyPerCarton"]);
                _pallet.Value = row["QtyPerPallet"] == DBNull.Value ? 0 : Convert.ToInt32(row["QtyPerPallet"]);
                _save.Enabled = true;
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void Save()
        {
            try
            {
                int carton = (int)_carton.Value;
                int pallet = (int)_pallet.Value;
                if (carton <= 0) throw new InvalidOperationException("Nhập SL/thùng từ 1 đến 9999.");
                FvnGateSql.Query("MES.usp_FVN_ProductionPackSpec_Save", cmd =>
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = _siteCode;
                    cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = _partNo;
                    cmd.Parameters.Add("@QtyPerCarton", SqlDbType.Int).Value = carton;
                    cmd.Parameters.Add("@QtyPerPallet", SqlDbType.Int).Value = pallet > 0 ? (object)pallet : DBNull.Value;
                    cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = AuthorizationGuard.ActorCode;
                });
                DialogResult = DialogResult.OK;
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }
    }

    internal static class FvnGateSql
    {
        public static DataTable Query(string procedure, Action<SqlCommand> bind)
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                bind(cmd);
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }
    }
}
