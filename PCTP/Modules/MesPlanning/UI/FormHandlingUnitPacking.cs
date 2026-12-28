using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;
using DevExpress.Drawing;
using DevExpress.Drawing.Printing;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraReports.UI;
using DevExpress.XtraPrinting;
using DevExpress.XtraPrinting.BarCode;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Labels;
using PCTP.Security;
using DevExpress.Utils;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>Pack one canonical MaterialLot into a uniquely QR-identified handling unit/container.</summary>
    public sealed class FormHandlingUnitPacking : XtraForm
    {
        private readonly string _site;
        private readonly string _connectionString;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly TextEdit _partNo = new TextEdit { Width = 170 };
        private readonly TextEdit _internalLotNo = new TextEdit { Width = 220 };
        private readonly TextEdit _qty = new TextEdit { Width = 90, Text = "1" };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };
        private long? _activeHandlingUnitId;

        private static bool CanEdit
        {
            get { return UserSession.Current != null && UserSession.Current.HasPermission("SHIPPING.DISPATCH", "CONFIRM"); }
        }

        public FormHandlingUnitPacking(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode is required.", "siteCode");
            AuthorizationGuard.Demand("SHIPPING.FG_TOWER", "VIEW");
            _site = siteCode.Trim().ToUpperInvariant();
            _connectionString = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString)) throw new InvalidOperationException("Missing FVN_PCTP connection string.");
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Đóng gói LOT / phát hành QR thùng - " + _site;
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1100, 650);
            BuildUi();
            Load += (s, e) => Reload();
        }

        private void BuildUi()
        {
            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.OptionsView.ColumnAutoWidth = false;
            _view.FocusedRowChanged += (s, e) =>
            {
                var value = _view.GetFocusedRowCellValue("HandlingUnitId");
                long id;
                _activeHandlingUnitId = value == null || value == DBNull.Value || !long.TryParse(Convert.ToString(value), out id) ? (long?)null : id;
            };

            var toolbar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 46, Padding = new Padding(8, 6, 8, 0), WrapContents = false };
            toolbar.Controls.Add(Button("TẢI LẠI", 90, (s, e) => Reload()));
            toolbar.Controls.Add(Button("TẠO THÙNG", 110, (s, e) => CreateContainer()));
            toolbar.Controls.Add(Button("THÊM LOT VÀO THÙNG", 170, (s, e) => AddLot()));
            toolbar.Controls.Add(Button("ĐÓNG / SEAL", 110, (s, e) => Seal()));
            toolbar.Controls.Add(Button("IN TEM QR THÙNG", 140, (s, e) => PrintLabel()));
            toolbar.Controls.Add(Button("LỊCH SỬ TEM", 110, (s, e) => ShowLabelHistory()));
            toolbar.Controls.Add(new LabelControl { Text = "Site: " + _site, Padding = new Padding(12, 8, 0, 0) });

            var entry = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 48, Padding = new Padding(8, 6, 8, 0), WrapContents = false };
            AddField(entry, "PartNo", _partNo);
            AddField(entry, "LotNo nội bộ (20 ký tự)", _internalLotNo);
            AddField(entry, "SL đóng thùng", _qty);
            entry.Controls.Add(new LabelControl { Text = "Mỗi thùng chỉ chứa một PartNo + một MaterialLot; một LOT có thể chia nhiều thùng.", Padding = new Padding(10, 8, 0, 0) });

            Controls.Add(_grid);
            Controls.Add(entry);
            Controls.Add(toolbar);
            Controls.Add(_status);
        }

        private static SimpleButton Button(string text, int width, EventHandler click)
        {
            var button = new SimpleButton { Text = text, Width = width, Height = 30 };
            button.Click += click;
            return button;
        }

        private static void AddField(FlowLayoutPanel panel, string label, Control control)
        {
            var box = new FlowLayoutPanel { AutoSize = true, Height = 34, WrapContents = false, Margin = new Padding(3, 2, 8, 2) };
            box.Controls.Add(new LabelControl { Text = label, Padding = new Padding(0, 8, 4, 0) });
            box.Controls.Add(control);
            panel.Controls.Add(box);
        }

        private string Actor
        {
            get
            {
                var user = UserSession.Current;
                return user == null ? "MES" : (user.UserName ?? user.DisplayName ?? "MES");
            }
        }

        private void CreateContainer()
        {
            if (!CanEdit) { XtraMessageBox.Show("Bạn không có quyền EDIT đóng gói.", "Phân quyền"); return; }
            string partNo = _partNo.Text.Trim();
            string lotNo = _internalLotNo.Text.Trim();
            decimal qty;
            if (partNo.Length == 0 || lotNo.Length == 0)
            { XtraMessageBox.Show("Theo chuẩn tem FVN v3, hãy nhập PartNo và LotNo trước khi tạo thùng (QR chứa snapshot LOT).", "Đóng gói"); return; }
            if (!decimal.TryParse(_qty.Text, NumberStyles.Number, CultureInfo.CurrentCulture, out qty) || qty <= 0)
            { XtraMessageBox.Show("Số lượng đóng thùng phải lớn hơn 0.", "Đóng gói"); return; }
            try
            {
                long lotId;
                string lotType;
                string uom = "PCS";
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand(@"SELECT ml.MaterialLotId, ml.LotType,
                        LEFT(COALESCE(NULLIF(LTRIM(RTRIM(ip.UnitMeas)), N''), N'PCS'), 20) AS Uom
                    FROM MES.FVN_MaterialLot ml
                    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = ml.SiteCode AND ip.PartNo = ml.PartNo
                    WHERE ml.SiteCode=@SiteCode AND ml.PartNo=@PartNo AND ml.LotNo=@LotNo;", cn))
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = _site;
                    cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = partNo;
                    cmd.Parameters.Add("@LotNo", SqlDbType.NVarChar, 120).Value = lotNo;
                    cn.Open();
                    using (var rd = cmd.ExecuteReader())
                    {
                        if (!rd.Read()) throw new InvalidOperationException("Không tìm thấy LOT theo Site + PartNo + LotNo nội bộ.");
                        lotId = Convert.ToInt64(rd["MaterialLotId"], CultureInfo.InvariantCulture);
                        lotType = Convert.ToString(rd["LotType"], CultureInfo.InvariantCulture);
                        uom = Convert.ToString(rd["Uom"], CultureInfo.InvariantCulture);
                    }
                }
                string category = string.Equals(lotType, "RAW", StringComparison.OrdinalIgnoreCase)
                    ? FvnLabelCodec.CategoryComponent
                    : (string.Equals(lotType, "WIP", StringComparison.OrdinalIgnoreCase) ? FvnLabelCodec.CategoryWip : FvnLabelCodec.CategoryFg);
                string idemKey = "HU-PACK|" + _site + "|" + lotId.ToString(CultureInfo.InvariantCulture) + "|" + Guid.NewGuid().ToString("N");
                FvnIssuedLabel issued = FvnLabelIssuer.Issue(
                    new SqlLabelIdAllocator(), _site, category, FvnLabelCodec.TypeCarton, partNo,
                    new[] { new FvnLabelContent(lotNo, qty, uom) }, idemKey, Actor,
                    shortQr: true);
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand("MES.usp_FVN_HandlingUnit_Create", cn))
                {
                    cmd.CommandType = CommandType.StoredProcedure;
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = _site;
                    cmd.Parameters.Add("@HandlingUnitType", SqlDbType.VarChar, 16).Value = "BOX";
                    cmd.Parameters.Add("@CreatedBy", SqlDbType.NVarChar, 128).Value = Actor;
                    cmd.Parameters.Add("@LabelId", SqlDbType.VarChar, 36).Value = issued.Snapshot.LabelId;
                    var id = cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt); id.Direction = ParameterDirection.Output;
                    var qr = cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, FvnLabelCodec.MaxQrLength);
                    qr.Direction = ParameterDirection.InputOutput;
                    qr.Value = issued.QrText;
                    cn.Open(); cmd.ExecuteNonQuery();
                    _activeHandlingUnitId = Convert.ToInt64(id.Value, CultureInfo.InvariantCulture);
                }
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand("MES.usp_FVN_HandlingUnit_AddLot", cn))
                {
                    cmd.CommandType = CommandType.StoredProcedure;
                    cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt).Value = _activeHandlingUnitId.Value;
                    cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = lotId;
                    cmd.Parameters.Add("@PackedQty", SqlDbType.Decimal).Value = qty;
                    cmd.Parameters["@PackedQty"].Precision = 19; cmd.Parameters["@PackedQty"].Scale = 6;
                    cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 128).Value = Actor;
                    cn.Open(); cmd.ExecuteNonQuery();
                }
                _status.Text = "Thùng mới (FVN v3): " + issued.Snapshot.LabelId + " — đã thêm " + qty.ToString("#,##0.###", CultureInfo.CurrentCulture) + " " + uom + " LOT " + lotNo + ".";
                Reload();
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void AddLot()
        {
            if (!CanEdit) { XtraMessageBox.Show("Bạn không có quyền EDIT đóng gói.", "Phân quyền"); return; }
            if (!_activeHandlingUnitId.HasValue) { XtraMessageBox.Show("Hãy tạo hoặc chọn thùng OPEN trước.", "Đóng gói"); return; }
            decimal qty;
            if (!decimal.TryParse(_qty.Text, NumberStyles.Number, CultureInfo.CurrentCulture, out qty) || qty <= 0)
            { XtraMessageBox.Show("Số lượng đóng thùng phải lớn hơn 0.", "Đóng gói"); return; }
            try
            {
                long lotId;
                // QR đã chốt nội dung lúc tạo thùng: không thêm vào thùng đã có LOT.
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand("SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HandlingUnitId;", cn))
                {
                    cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt).Value = _activeHandlingUnitId.Value;
                    cn.Open();
                    if (Convert.ToInt32(cmd.ExecuteScalar(), CultureInfo.InvariantCulture) > 0)
                        throw new InvalidOperationException("Thùng đã có LOT và QR đã phát hành; không thêm được. Hãy tạo thùng mới.");
                }
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand(@"SELECT MaterialLotId FROM MES.FVN_MaterialLot
                    WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND LotNo=@LotNo;", cn))
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = _site;
                    cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = _partNo.Text.Trim();
                    cmd.Parameters.Add("@LotNo", SqlDbType.NVarChar, 120).Value = _internalLotNo.Text.Trim();
                    cn.Open(); object result = cmd.ExecuteScalar();
                    if (result == null || result == DBNull.Value) throw new InvalidOperationException("Không tìm thấy LOT theo Site + PartNo + LotNo nội bộ.");
                    lotId = Convert.ToInt64(result, CultureInfo.InvariantCulture);
                }
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand("MES.usp_FVN_HandlingUnit_AddLot", cn))
                {
                    cmd.CommandType = CommandType.StoredProcedure;
                    cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt).Value = _activeHandlingUnitId.Value;
                    cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = lotId;
                    cmd.Parameters.Add("@PackedQty", SqlDbType.Decimal).Value = qty;
                    cmd.Parameters["@PackedQty"].Precision = 19; cmd.Parameters["@PackedQty"].Scale = 6;
                    cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 128).Value = Actor;
                    var table = new DataTable(); new SqlDataAdapter(cmd).Fill(table);
                    if (table.Rows.Count > 0)
                    {
                        _partNo.Text = Convert.ToString(table.Rows[0]["PartNo"], CultureInfo.InvariantCulture);
                        _internalLotNo.Text = Convert.ToString(table.Rows[0]["InternalLotNo"], CultureInfo.InvariantCulture);
                        _status.Text = "Đã đóng " + Convert.ToString(table.Rows[0]["PackedQty"], CultureInfo.InvariantCulture) +
                            " vào " + Convert.ToString(table.Rows[0]["ContainerCode"], CultureInfo.InvariantCulture) +
                            "; mã lô: " + Convert.ToString(table.Rows[0]["ProductionLotCode"], CultureInfo.InvariantCulture);
                    }
                }
                Reload();
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void Seal()
        {
            if (!CanEdit) { XtraMessageBox.Show("Bạn không có quyền EDIT đóng gói.", "Phân quyền"); return; }
            if (!_activeHandlingUnitId.HasValue) { XtraMessageBox.Show("Chọn thùng cần đóng.", "Đóng gói"); return; }
            try
            {
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand("MES.usp_FVN_HandlingUnit_Seal", cn))
                {
                    cmd.CommandType = CommandType.StoredProcedure;
                    cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt).Value = _activeHandlingUnitId.Value;
                    cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 128).Value = Actor;
                    cn.Open(); cmd.ExecuteNonQuery();
                }
                _status.Text = "Thùng đã seal. Sau khi seal không thể thay đổi nội dung.";
                Reload();
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void ShowLabelHistory()
        {
            string qr = string.Empty;
            if (_view.FocusedRowHandle >= 0)
                qr = Convert.ToString(_view.GetFocusedRowCellValue("QrPayload"), CultureInfo.InvariantCulture);
            using (var form = new FormHandlingUnitLabelHistory(qr))
                form.ShowDialog(this);
        }

        private void PrintLabel()
        {
            if (!_activeHandlingUnitId.HasValue) { XtraMessageBox.Show("Chọn thùng cần in.", "Tem QR thùng"); return; }
            long? printId = null;
            try
            {
                var table = new DataTable();
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand(@"SELECT QrPayload
                    FROM MES.vw_FVN_HandlingUnitLabel
                    WHERE HandlingUnitId=@HandlingUnitId AND SiteCode=@SiteCode;", cn))
                {
                    cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt).Value = _activeHandlingUnitId.Value;
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = _site;
                    new SqlDataAdapter(cmd).Fill(table);
                }
                if (table.Rows.Count == 0) throw new InvalidOperationException("Không tìm thấy dữ liệu tem thùng.");

                string qr = Convert.ToString(table.Rows[0]["QrPayload"], CultureInfo.InvariantCulture);
                table = PCTP.Modules.GiaoHangKhach.Services.HuLabelData.ForCartons(_site, new[] { qr });
                DataTable history = HandlingUnitLabelService.LabelPrintHistory(qr);
                long? replaces = null;
                if (history.Columns.Contains("LabelPrintId") && history.Columns.Contains("PrintStatus"))
                {
                    foreach (DataRow h in history.Rows)
                    {
                        if (string.Equals(Convert.ToString(h["PrintStatus"], CultureInfo.InvariantCulture), "PRINTED", StringComparison.OrdinalIgnoreCase))
                        {
                            replaces = Convert.ToInt64(h["LabelPrintId"], CultureInfo.InvariantCulture);
                            break;
                        }
                    }
                }

                bool reprint = replaces.HasValue || HandlingUnitLabelService.NeedsReprint(history);
                string reason = null;
                string disposition = null;
                if (reprint)
                {
                    reason = XtraInputBox.Show(
                        "Mã lý do: DAMAGED / FADED / UNREADABLE / LOST / PRINT_ERROR / OTHER",
                        "In lại tem thùng", "DAMAGED");
                    if (string.IsNullOrWhiteSpace(reason)) return;
                    reason = reason.Trim().ToUpperInvariant();
                    if (!new[] { "DAMAGED", "FADED", "UNREADABLE", "LOST", "PRINT_ERROR", "OTHER" }.Contains(reason))
                        throw new InvalidOperationException("Mã lý do in lại không hợp lệ.");

                    disposition = XtraInputBox.Show(
                        "Cách xử lý tem cũ: REMOVED / DESTROYED / LOST / NOT_PRESENT / LEGACY_UNKNOWN (chỉ tem legacy)",
                        "Xử lý tem cũ", "REMOVED");
                    if (string.IsNullOrWhiteSpace(disposition)) return;
                    disposition = disposition.Trim().ToUpperInvariant();
                    if (!new[] { "REMOVED", "DESTROYED", "LOST", "NOT_PRESENT", "LEGACY_UNKNOWN" }.Contains(disposition))
                        throw new InvalidOperationException("Cách xử lý tem cũ không hợp lệ.");
                }

                DataTable request = HandlingUnitLabelService.RequestLabelPrint(
                    qr, reprint ? "REPRINT" : "ORIGINAL", reason, disposition, replaces,
                    FvnLabelCatalog.CartonCode, LabelLayoutStore.GetVersion(FvnLabelCatalog.CartonCode), 1,
                    "FG-HU-" + _activeHandlingUnitId.Value.ToString(CultureInfo.InvariantCulture) + "-" + Guid.NewGuid().ToString("N"));
                if (request.Rows.Count != 1) throw new InvalidOperationException("Không nhận được mã yêu cầu in tem.");
                printId = Convert.ToInt64(request.Rows[0]["LabelPrintId"], CultureInfo.InvariantCulture);

                bool printed = false;
                using (var report = LabelReportService.CreateReport(FvnLabelCatalog.Carton, table))
                {
                    var tool = new ReportPrintTool(report);
                    tool.PrintingSystem.EndPrint += (s, e) => printed = true;
                    tool.ShowPreviewDialog();
                }

                if (printed)
                {
                    bool confirmed = XtraMessageBox.Show(this,
                        "Máy in đã in đủ tem và QR đọc được chưa? Chỉ chọn Có sau khi kiểm tra tem thực tế.",
                        "Xác nhận kết quả in", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
                    if (confirmed)
                    {
                        string printer = HandlingUnitLabelService.GetDefaultPrinterName();
                        HandlingUnitLabelService.CompleteLabelPrint(printId.Value, "PRINTED", printer, Environment.MachineName, null);
                        _status.Text = reprint ? "Đã xác nhận in lại tem, giữ nguyên QR/HU." : "Đã xác nhận in tem HU.";
                    }
                    else
                    {
                        HandlingUnitLabelService.CompleteLabelPrint(printId.Value, "FAILED", null, Environment.MachineName,
                            "Người vận hành xác nhận tem in thiếu hoặc QR không đọc được.");
                        _status.Text = "Đã ghi nhận in chưa đạt; có thể in lại cùng QR.";
                    }
                }
                else
                {
                    HandlingUnitLabelService.CompleteLabelPrint(printId.Value, "CANCELLED", null, Environment.MachineName, null);
                    _status.Text = "Đã đóng xem trước; yêu cầu in được hủy, chưa ghi nhận tem đã in.";
                }
            }
            catch (Exception ex)
            {
                if (printId.HasValue)
                {
                    try { HandlingUnitLabelService.CompleteLabelPrint(printId.Value, "FAILED", null, Environment.MachineName, ex.Message); }
                    catch { /* terminal result already recorded or database unavailable; preserve original error */ }
                }
                ShowError(ex);
            }
        }

        private void Reload()
        {
            try
            {
                var table = new DataTable();
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand(@"SELECT HandlingUnitId,ContainerCode,QrPayload,HandlingUnitType,
                    HandlingUnitStatus,PartNo,InternalLotNo,ProductionLotCode,PackedQty,LotType,LotStatus,CreatedAtUtc,SealedAtUtc
                    FROM MES.vw_FVN_HandlingUnitLabel WHERE SiteCode=@SiteCode ORDER BY CreatedAtUtc DESC;", cn))
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = _site;
                    new SqlDataAdapter(cmd).Fill(table);
                }
                _grid.DataSource = table;
                _status.Text = "Site " + _site + " — mỗi QR định danh một thùng; LOT nội bộ và mã lô sản xuất được liên kết.";
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private static void ShowError(Exception ex)
        {
            XtraMessageBox.Show(ex.Message, "Đóng gói / QR thùng", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }

    }
}
