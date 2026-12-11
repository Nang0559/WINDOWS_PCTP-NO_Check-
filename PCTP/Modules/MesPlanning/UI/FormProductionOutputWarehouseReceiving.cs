using System;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using PCTP.Infrastructure.Security;
using PCTP.Security;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>Warehouse scan-and-confirm UI for one production output pallet/carton receipt.</summary>
    public sealed class FormProductionOutputWarehouseReceiving : XtraForm
    {
        private readonly string _siteCode;
        private readonly ProductionOutputReceivingService _service;
        private readonly TextEdit _voucherQr = new TextEdit { Width = 440 };
        private readonly TextEdit _cartonQr = new TextEdit { Width = 440 };
        private readonly TextEdit _receiveQty = new TextEdit { Width = 130, Text = "0" };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 42 };
        private string _attemptKey;

        private string Actor
        {
            get
            {
                var user = UserSession.Current;
                return user == null ? Environment.UserName : (user.UserName ?? user.DisplayName ?? Environment.UserName);
            }
        }

        public FormProductionOutputWarehouseReceiving(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode))
                throw new ArgumentException("SiteCode is required.", nameof(siteCode));
            AuthorizationGuard.Demand("WAREHOUSE.RECEIPT", "VIEW");
            _siteCode = siteCode.Trim().ToUpperInvariant();
            _service = new ProductionOutputReceivingService(_siteCode);

            Text = "NHẬN KHO THÀNH PHẨM – QUÉT PALLET / CARTON – " + _siteCode;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(760, 390);
            MinimumSize = new Size(700, 350);

            BuildUi();
            FormClosed += (s, e) => _service.Dispose();
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                Padding = new Padding(18),
                ColumnCount = 2,
                RowCount = 5
            };
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 175));
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 58));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 58));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 58));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 62));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

            AddField(root, 0, "QR phiếu Pallet", _voucherQr);
            AddField(root, 1, "QR thùng / Carton", _cartonQr);
            AddField(root, 2, "Số lượng thực nhận", _receiveQty);

            _voucherQr.Properties.NullValuePrompt = "Quét FVN-PALLET:... (QR phiếu hoặc Pallet)";
            _cartonQr.Properties.NullValuePrompt = "Quét FVN-HU:... (QR thùng đã seal)";
            _receiveQty.Properties.NullValuePrompt = "Số lượng PCS";
            _voucherQr.EditValueChanged += (s, e) => _attemptKey = null;
            _cartonQr.EditValueChanged += (s, e) => _attemptKey = null;
            _receiveQty.EditValueChanged += (s, e) => _attemptKey = null;
            _voucherQr.KeyDown += (s, e) =>
            {
                if (e.KeyCode == Keys.Enter) { _cartonQr.Focus(); e.Handled = true; }
            };
            _cartonQr.KeyDown += (s, e) =>
            {
                if (e.KeyCode == Keys.Enter) { _receiveQty.Focus(); e.Handled = true; }
            };
            _receiveQty.KeyDown += (s, e) =>
            {
                if (e.KeyCode == Keys.Enter) { ConfirmReceipt(); e.Handled = true; }
            };

            var confirm = new SimpleButton { Text = "XÁC NHẬN NHẬN KHO / MOVE WIP → FG", Dock = DockStyle.Fill, Height = 42 };
            confirm.Click += (s, e) => ConfirmReceipt();
            root.Controls.Add(confirm, 1, 3);
            _status.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            _status.Text = "Quét QR phiếu/Pallet và QR thùng đã SEALED. Nhập số lượng thực nhận; có thể nhận từng phần.";
            root.Controls.Add(_status, 0, 4);
            root.SetColumnSpan(_status, 2);
            Controls.Add(root);
        }

        private static void AddField(TableLayoutPanel panel, int row, string caption, Control editor)
        {
            panel.Controls.Add(new LabelControl
            {
                Text = caption,
                Dock = DockStyle.Fill,
                Appearance = { TextOptions = { VAlignment = DevExpress.Utils.VertAlignment.Center } }
            }, 0, row);
            editor.Dock = DockStyle.Fill;
            panel.Controls.Add(editor, 1, row);
        }

        private void ConfirmReceipt()
        {
            decimal qty;
            if (!decimal.TryParse(_receiveQty.Text, NumberStyles.Number, CultureInfo.CurrentCulture, out qty)
                || qty <= 0 || qty != decimal.Truncate(qty))
            {
                XtraMessageBox.Show(this, "Số lượng thực nhận phải là số nguyên dương.", "Số lượng không hợp lệ",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (string.IsNullOrWhiteSpace(_voucherQr.Text) || string.IsNullOrWhiteSpace(_cartonQr.Text))
            {
                XtraMessageBox.Show(this, "Cần quét đủ QR phiếu/Pallet và QR thùng.", "Thiếu QR",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }

            if (string.IsNullOrWhiteSpace(_attemptKey))
                _attemptKey = Guid.NewGuid().ToString("N");

            try
            {
                DataTable result = _service.Receive(_voucherQr.Text.Trim(), _cartonQr.Text.Trim(),
                    qty, Actor, _attemptKey);
                if (result.Rows.Count == 0)
                    throw new InvalidOperationException("Không nhận được kết quả xác nhận từ máy chủ.");

                DataRow row = result.Rows[0];
                bool alreadyPosted = result.Columns.Contains("AlreadyPosted")
                    && row["AlreadyPosted"] != DBNull.Value && Convert.ToBoolean(row["AlreadyPosted"]);
                if (alreadyPosted)
                {
                    _status.Text = "Yêu cầu này đã POSTED trước đó. Không ghi MOVE lần hai. ReceiptId: "
                        + Convert.ToString(row["ReceiptId"]) + " – InventoryTransactionId: "
                        + Convert.ToString(row["InventoryTransactionId"]);
                }
                else
                {
                    _status.Text = "Đã nhận kho thành công. ReceiptId: " + Convert.ToString(row["ReceiptId"])
                        + " – Phiếu: " + Convert.ToString(row["VoucherNo"])
                        + " – Part: " + Convert.ToString(row["PartNo"])
                        + " – InventoryTransactionId: " + Convert.ToString(row["InventoryTransactionId"])
                        + " – Còn lại thùng: " + Convert.ToString(row["CartonRemainingQty"])
                        + " – Còn lại dòng: " + Convert.ToString(row["LineRemainingQty"]);
                }

                _attemptKey = null;
                _cartonQr.EditValue = null;
                _receiveQty.Text = "0";
                _cartonQr.Focus();
            }
            catch (Exception ex)
            {
                // Keep the same attempt key so a retry after an uncertain client response cannot post twice.
                XtraMessageBox.Show(this, ex.Message, "Không xác nhận được nhận kho",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }
    }
}
