using System;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Text;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraTab;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;
using PCTP.ClassSQL;
using PCTP.Shared.MesControls;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Công cụ kiểm tra &amp; giải mã QR FVN v3 (UNIFIED_LABEL_STANDARD.md §4, §10.2-10.4):
    /// - Giải mã OFFLINE (FvnLabelCodec.TryDecode): hiển thị JSON định dạng đẹp, các trường header và bảng contents[].
    /// - Resolve ONLINE (MES.usp_FVN_Label_ResolveV1 + MES.usp_FVN_Label_History): trạng thái lifecycle, cha/con, lineage và timeline.
    /// - Xem trước tem in dựng trực tiếp từ snapshot trong QR (FvnLabelPrintTable.BuildFromQr).
    /// </summary>
    public sealed class FormFvnLabelInspector : XtraForm
    {
        private readonly TextEdit _txtInput = new TextEdit();
        private readonly LabelControl _lblStatus = new LabelControl { Dock = DockStyle.Bottom, Height = 26, AutoSizeMode = LabelAutoSizeMode.None };
        private readonly MemoEdit _txtJson = new MemoEdit { Dock = DockStyle.Fill };
        private readonly MemoEdit _txtOfflineSummary = new MemoEdit { Dock = DockStyle.Fill };
        private readonly GridControl _gridContents = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _viewContents;
        private readonly MemoEdit _txtOnlineHeader = new MemoEdit { Dock = DockStyle.Fill };
        private readonly GridControl _gridOnlineContents = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _viewOnlineContents;
        private readonly GridControl _gridChildren = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _viewChildren;
        private readonly GridControl _gridReplaced = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _viewReplaced;
        private readonly GridControl _gridHistory = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _viewHistory;
        private string _lastValidLabelId;
        private string _lastValidQr;

        public FormFvnLabelInspector(string initialQr = null)
        {
            _viewContents = FvnGridLocalizer.Attach(new GridView(_gridContents));
            _viewOnlineContents = FvnGridLocalizer.Attach(new GridView(_gridOnlineContents));
            _viewChildren = FvnGridLocalizer.Attach(new GridView(_gridChildren));
            _viewReplaced = FvnGridLocalizer.Attach(new GridView(_gridReplaced));
            _viewHistory = FvnGridLocalizer.Attach(new GridView(_gridHistory));

            Text = "Kiểm tra & giải mã QR FVN v3 (Offline + Online Resolve)";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1120, 740);
            MinimumSize = new Size(900, 560);

            BuildUi();
            if (!string.IsNullOrWhiteSpace(initialQr))
            {
                _txtInput.Text = initialQr.Trim();
                Shown += (s, e) => DecodeOffline();
            }
        }

        private void BuildUi()
        {
            var top = new TableLayoutPanel { Dock = DockStyle.Top, Height = 72, Padding = new Padding(10, 8, 10, 4), ColumnCount = 1, RowCount = 2 };
            top.RowStyles.Add(new RowStyle(SizeType.Absolute, 28));
            top.RowStyles.Add(new RowStyle(SizeType.Absolute, 34));

            var lbl = new LabelControl { Text = "Dán / quét QR FVN v3 (FVN|<Base64URL JSON>) hoặc nhập LabelId (UUID chữ thường 36 ký tự):", Dock = DockStyle.Fill };
            lbl.Appearance.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            top.Controls.Add(lbl, 0, 0);

            var row = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false, Margin = new Padding(0) };
            _txtInput.Width = 285;
            _txtInput.Properties.NullValuePrompt = "FVN|eyJ... / FVN3C|LabelId|Site|Part|Lot|Qty|Uom hoặc UUID LabelId";
            _txtInput.Properties.NullValuePromptShowForEmptyValue = true;
            _txtInput.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.Handled = true; e.SuppressKeyPress = true; DecodeOffline(); } };

            var btnDecode = new SimpleButton { Text = "Giải mã Offline", Width = 100, Height = 28 };
            var btnResolve = new SimpleButton { Text = "Resolve Online", Width = 100, Height = 28 };
            var btnPreview = new SimpleButton { Text = "Xem trước tem", Width = 100, Height = 28 };
            var btnSample = new SimpleButton { Text = "QR mẫu v3", Width = 85, Height = 28 };
            var btnSqlCheck = new SimpleButton { Text = "Kiểm tra SQL v3", Width = 105, Height = 28 };
            var btnCatalog = new SimpleButton { Text = "Quản lý mẫu HU v3…", Width = 130, Height = 28 };
            btnDecode.Click += (s, e) => DecodeOffline();
            btnResolve.Click += (s, e) => ResolveOnline();
            btnPreview.Click += (s, e) => PreviewLabel();
            btnSample.Click += (s, e) =>
            {
                _txtInput.Text = FvnLabelSampleQr.Build(FvnLabelCodec.CategoryComponent, FvnLabelCodec.TypeCarton, "PART-SAMPLE-01", "LOT-DEMO-001", 100m, "PCS", 1);
                DecodeOffline();
            };

            btnSqlCheck.Click += (s, e) => ValidateSqlFunctions();
            btnCatalog.Click += (s, e) => { using (var f = new FormFvnHuTemplateCatalog()) f.ShowDialog(this); };
            row.Controls.AddRange(new Control[] { _txtInput, btnDecode, btnResolve, btnPreview, btnSample, btnSqlCheck, btnCatalog });
            top.Controls.Add(row, 0, 1);

            var tabs = new XtraTabControl { Dock = DockStyle.Fill };

            // Tab 1: Offline decode + JSON
            var tabOffline = new XtraTabPage { Text = "Giải mã Offline (JSON v3)" };
            var splitOff = new SplitContainerControl { Dock = DockStyle.Fill, Horizontal = false, SplitterPosition = 260 };
            var splitTop = new SplitContainerControl { Dock = DockStyle.Fill, Horizontal = true, SplitterPosition = 430 };
            _txtOfflineSummary.Properties.ReadOnly = true;
            _txtOfflineSummary.Properties.ScrollBars = ScrollBars.Vertical;
            _txtJson.Properties.ReadOnly = true;
            _txtJson.Properties.ScrollBars = ScrollBars.Both;
            _txtJson.Properties.WordWrap = false;
            _txtJson.Font = new Font("Consolas", 9.5F);
            splitTop.Panel1.Controls.Add(_txtOfflineSummary);
            splitTop.Panel2.Controls.Add(_txtJson);
            ConfigureGrid(_gridContents, _viewContents);
            splitOff.Panel1.Controls.Add(splitTop);
            splitOff.Panel2.Controls.Add(_gridContents);
            tabOffline.Controls.Add(splitOff);

            // Tab 2: Current ResolveV1 lifecycle API; this is not a legacy QR parser.
            var tabOnline = new XtraTabPage { Text = "Resolve Online (API)" };
            var onlineLayout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3 };
            onlineLayout.RowStyles.Add(new RowStyle(SizeType.Absolute, 150));
            onlineLayout.RowStyles.Add(new RowStyle(SizeType.Percent, 55));
            onlineLayout.RowStyles.Add(new RowStyle(SizeType.Percent, 45));
            _txtOnlineHeader.Properties.ReadOnly = true;
            _txtOnlineHeader.Properties.ScrollBars = ScrollBars.Vertical;
            onlineLayout.Controls.Add(_txtOnlineHeader, 0, 0);
            ConfigureGrid(_gridOnlineContents, _viewOnlineContents);
            var gContents = new GroupControl { Text = "contents[] (từ DB)", Dock = DockStyle.Fill };
            gContents.Controls.Add(_gridOnlineContents);
            onlineLayout.Controls.Add(gContents, 0, 1);

            var relSplit = new SplitContainerControl { Dock = DockStyle.Fill, Horizontal = true, SplitterPosition = 520 };
            ConfigureGrid(_gridChildren, _viewChildren);
            ConfigureGrid(_gridReplaced, _viewReplaced);
            var gChild = new GroupControl { Text = "childLabelIds[] (carton trong pallet)", Dock = DockStyle.Fill };
            gChild.Controls.Add(_gridChildren);
            var gRepl = new GroupControl { Text = "replacedByLabelIds[] (thay thế / lineage)", Dock = DockStyle.Fill };
            gRepl.Controls.Add(_gridReplaced);
            relSplit.Panel1.Controls.Add(gChild);
            relSplit.Panel2.Controls.Add(gRepl);
            onlineLayout.Controls.Add(relSplit, 0, 2);
            tabOnline.Controls.Add(onlineLayout);

            // Tab 3: History
            var tabHist = new XtraTabPage { Text = "Lịch sử (Label History)" };
            ConfigureGrid(_gridHistory, _viewHistory);
            tabHist.Controls.Add(_gridHistory);

            tabs.TabPages.AddRange(new[] { tabOffline, tabOnline, tabHist });

            _lblStatus.Padding = new Padding(10, 4, 10, 4);
            _lblStatus.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            _lblStatus.Appearance.Options.UseTextOptions = true;

            Controls.Add(tabs);
            Controls.Add(top);
            Controls.Add(_lblStatus);
        }

        private static void ConfigureGrid(GridControl grid, GridView view)
        {
            grid.MainView = view;
            grid.ViewCollection.Add(view);
            view.OptionsBehavior.Editable = false;
            view.OptionsView.ShowGroupPanel = false;
            view.OptionsView.ColumnAutoWidth = false;
            view.OptionsView.EnableAppearanceEvenRow = true;
            view.OptionsSelection.EnableAppearanceFocusedCell = false;
        }

        private void DecodeOffline()
        {
            string raw = (_txtInput.Text ?? string.Empty).Trim();
            _lastValidLabelId = null;
            _lastValidQr = null;
            if (raw.Length == 0) { SetStatus("Chưa nhập QR hoặc LabelId.", true); return; }

            // Human-facing HU code or PO|LOT|TemNo can be used for a quick online lookup;
            // the resolved QR/LabelId remains the canonical identity used below.
            if (!raw.StartsWith(FvnLabelCodec.Prefix, StringComparison.Ordinal) &&
                !raw.StartsWith(FvnLabelCodec.CompactComponentPrefix, StringComparison.Ordinal) &&
                !FvnLabelCodec.IsReference(raw) && !FvnLabelCodec.IsValidLabelId(raw))
            {
                string resolvedQr;
                try { resolvedQr = ResolveHumanLookup(raw); }
                catch (Exception ex) { SetStatus("Không tra được mã HU: " + ex.GetBaseException().Message, true); return; }
                if (!string.IsNullOrWhiteSpace(resolvedQr))
                {
                    _txtInput.Text = resolvedQr;
                    raw = resolvedQr;
                }
                else
                {
                    SetStatus("Không tìm thấy HU theo mã thùng hoặc PO|LOT|SốTem. Ví dụ: TEM-PO-2026-0102-1 hoặc PO-2026-0102|LOT-001|1.", true);
                    return;
                }
            }

            if (FvnLabelCodec.IsValidLabelId(raw) && !raw.StartsWith(FvnLabelCodec.Prefix, StringComparison.Ordinal) &&
                !raw.StartsWith(FvnLabelCodec.CompactComponentPrefix, StringComparison.Ordinal))
            {
                _lastValidLabelId = raw;
                _txtOfflineSummary.Text = "Đầu vào là LabelId UUID hợp lệ (không có snapshot QR offline).\r\nBấm \"Resolve Online\" để tra DB.";
                _txtJson.Text = string.Empty;
                _gridContents.DataSource = null;
                SetStatus("LabelId hợp lệ: " + raw + " — bấm Resolve Online để kiểm tra trạng thái.", false);
                return;
            }

            string referenceId;
            if (FvnLabelCodec.TryParseReference(raw, out referenceId))
            {
                _lastValidLabelId = referenceId;
                _lastValidQr = raw;
                _txtOfflineSummary.Text = "Tem tham chiếu: LOT/SL chỉ có trong CSDL.\r\nBấm \"Resolve Online\" hoặc xem trước tem.";
                _txtJson.Text = string.Empty;
                _gridContents.DataSource = null;
                SetStatus("Tem tham chiếu hợp lệ về định dạng: " + referenceId, false);
                return;
            }

            FvnLabelSnapshot snap;
            string error;
            if (!FvnLabelCodec.TryDecode(raw, out snap, out error))
            {
                _txtOfflineSummary.Text = "TỪ CHỐI (fail-closed):\r\n" + error + "\r\n\r\nLưu ý: QR cũ (ví dụ FVN|<lot>|<STT>, FVN1|, FVNFG|, FVN-HU:) không thuộc chuẩn v3.";
                _txtJson.Text = string.Empty;
                _gridContents.DataSource = null;
                SetStatus("QR không hợp lệ theo chuẩn FVN v3: " + error, true);
                return;
            }

            _lastValidLabelId = snap.LabelId;
            _lastValidQr = raw;

            if (raw.StartsWith(FvnLabelCodec.CompactComponentPrefix, StringComparison.Ordinal))
                _txtJson.Text = JsonConvert.SerializeObject(snap, Formatting.Indented);
            else
            {
                byte[] bytes;
                FvnLabelCodec.TryBase64UrlDecode(raw.Substring(FvnLabelCodec.Prefix.Length), out bytes);
                string jsonRaw = Encoding.UTF8.GetString(bytes);
                _txtJson.Text = JObject.Parse(jsonRaw).ToString(Formatting.Indented);
            }

            var sb = new StringBuilder();
            sb.AppendLine("TRẠNG THÁI OFFLINE: HỢP LỆ (CHƯA XÁC MINH ONLINE)");
            sb.AppendLine("LabelId      : " + snap.LabelId + " (" + snap.LabelId.Length + " ký tự; chỉ nhận UUID 36 hoặc ULID 26)");
            sb.AppendLine("Category     : " + snap.LabelCategory);
            sb.AppendLine("LabelType    : " + snap.LabelType);
            sb.AppendLine("PartNo       : " + snap.PartNo);
            sb.AppendLine("Site         : " + snap.Site);
            sb.AppendLine("TotalQty     : " + (snap.TotalQuantity.HasValue ? snap.TotalQuantity.Value.ToString("#,0.####") : "(nhiều Uom — không cộng gộp)"));
            sb.AppendLine("PackageSpec  : " + (snap.PackageSpecCode == null ? "(không có)" : snap.PackageSpecCode + " @ " + snap.PackageSpecVersion));
            sb.AppendLine("IssuedAtUtc  : " + (snap.IssuedAtUtc.HasValue ? snap.IssuedAtUtc.Value.ToString("yyyy-MM-ddTHH:mm:ssZ") : "(không có)"));
            sb.AppendLine("Độ dài QR    : " + raw.Length + " / " + FvnLabelCodec.MaxQrLength + " ký tự");
            _txtOfflineSummary.Text = sb.ToString();

            var dt = new DataTable();
            dt.Columns.Add("LotNo", typeof(string));
            dt.Columns.Add("Quantity", typeof(decimal));
            dt.Columns.Add("Uom", typeof(string));
            foreach (var c in snap.Contents) dt.Rows.Add(c.LotNo, c.Quantity, c.Uom);
            _gridContents.DataSource = dt;
            _viewContents.BestFitColumns();
            SetStatus("Giải mã Offline OK (" + snap.Contents.Count + " dòng LOT). Bấm Resolve Online để xác minh lifecycle.", false);
        }

        private static string ResolveHumanLookup(string value)
        {
            string[] parts = value.Split('|');
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(@"
SELECT TOP (2) hu.QrPayload
FROM MES.FVN_HandlingUnit hu
LEFT JOIN MES.FVN_ComponentLot cl ON cl.HandlingUnitId=hu.HandlingUnitId
LEFT JOIN MES.FVN_ComponentPurchaseOrderLine pol ON pol.PurchaseOrderLineId=cl.PurchaseOrderLineId
LEFT JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=pol.PurchaseOrderId
WHERE hu.ContainerCode=@ContainerCode
   OR (@PurchaseOrderNo IS NULL AND po.PurchaseOrderNo IS NOT NULL
       AND N'TEM-' + po.PurchaseOrderNo + N'-' + CONVERT(nvarchar(20), cl.TemNo)=@ContainerCode)
   OR (@PurchaseOrderNo IS NOT NULL AND po.PurchaseOrderNo=@PurchaseOrderNo AND cl.LotNo=@LotNo AND cl.TemNo=@TemNo)
ORDER BY hu.HandlingUnitId DESC;", cn))
            {
                int temNo = 0;
                bool tuple = parts.Length == 3 && int.TryParse(parts[2].Trim(), out temNo);
                cmd.Parameters.Add("@ContainerCode", SqlDbType.NVarChar, 120).Value = value;
                cmd.Parameters.Add("@PurchaseOrderNo", SqlDbType.NVarChar, 80).Value = tuple ? (object)parts[0].Trim() : DBNull.Value;
                cmd.Parameters.Add("@LotNo", SqlDbType.NVarChar, 120).Value = tuple ? (object)parts[1].Trim() : DBNull.Value;
                cmd.Parameters.Add("@TemNo", SqlDbType.Int).Value = tuple ? (object)temNo : DBNull.Value;
                cn.Open();
                using (var reader = cmd.ExecuteReader())
                {
                    if (!reader.Read()) return null;
                    string qr = reader.IsDBNull(0) ? null : reader.GetString(0);
                    if (reader.Read()) throw new InvalidOperationException("Mã tra cứu khớp nhiều HU; hãy dùng mã thùng đầy đủ hoặc LabelId.");
                    return qr;
                }
            }
        }

        private void ValidateSqlFunctions()
        {
            DecodeOffline(); // Always validate the current input, never a previously decoded QR.
            if (string.IsNullOrEmpty(_lastValidQr) || string.IsNullOrEmpty(_lastValidLabelId)) return;
            try
            {
                using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
                using (var cmd = new SqlCommand(@"SELECT MES.ufn_FVN_QrV3Check(@Qr,@LabelId) AS IsValid,
       MES.ufn_FVN_QrV3Json(@Qr) AS NormalizedJson;", cn))
                {
                    cmd.Parameters.Add("@Qr", SqlDbType.NVarChar, 850).Value = _lastValidQr;
                    cmd.Parameters.Add("@LabelId", SqlDbType.VarChar, 36).Value = _lastValidLabelId;
                    cn.Open();
                    using (var reader = cmd.ExecuteReader())
                    {
                        if (!reader.Read()) throw new InvalidOperationException("SQL validator không trả kết quả.");
                        bool valid = reader["IsValid"] != DBNull.Value && Convert.ToBoolean(reader["IsValid"]);
                        string json = reader["NormalizedJson"] == DBNull.Value ? null : Convert.ToString(reader["NormalizedJson"]);
                        if (!valid || string.IsNullOrWhiteSpace(json))
                        {
                            SetStatus("SQL FVN v3 từ chối QR hoặc không trả normalized JSON. Kiểm tra migration 398/400 và định nghĩa live.", true);
                            return;
                        }
                        _txtJson.Text = JToken.Parse(json).ToString(Formatting.Indented);
                        SetStatus("SQL FVN v3 chấp nhận QR; LabelId khớp và normalized JSON đã trả về.", false);
                    }
                }
            }
            catch (Exception ex)
            {
                SetStatus("Không kiểm tra được MES.ufn_FVN_QrV3Check/Json: " + ex.GetBaseException().Message, true);
            }
        }

        private void ResolveOnline()
        {
            if (string.IsNullOrEmpty(_lastValidLabelId)) DecodeOffline();
            if (string.IsNullOrEmpty(_lastValidLabelId)) return;

            try
            {
                var dsResolve = new DataSet();
                var dtHistory = new DataTable();
                using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
                {
                    using (var cmd = new SqlCommand("MES.usp_FVN_Label_ResolveV1", cn) { CommandType = CommandType.StoredProcedure })
                    {
                        cmd.Parameters.Add("@LabelId", SqlDbType.VarChar, 36).Value = _lastValidLabelId;
                        using (var da = new SqlDataAdapter(cmd)) da.Fill(dsResolve);
                    }
                    using (var cmd = new SqlCommand("MES.usp_FVN_Label_History", cn) { CommandType = CommandType.StoredProcedure })
                    {
                        cmd.Parameters.Add("@LabelId", SqlDbType.VarChar, 36).Value = _lastValidLabelId;
                        using (var da = new SqlDataAdapter(cmd)) da.Fill(dtHistory);
                    }
                }

                if (dsResolve.Tables.Count > 0 && dsResolve.Tables[0].Rows.Count > 0)
                {
                    DataRow h = dsResolve.Tables[0].Rows[0];
                    var sb = new StringBuilder();
                    foreach (DataColumn col in dsResolve.Tables[0].Columns)
                        sb.AppendLine(col.ColumnName + ": " + (h.IsNull(col) ? "(null)" : Convert.ToString(h[col])));
                    _txtOnlineHeader.Text = sb.ToString();
                }
                else _txtOnlineHeader.Text = "(không có bản ghi header)";

                _gridOnlineContents.DataSource = dsResolve.Tables.Count > 1 ? dsResolve.Tables[1] : null;
                _gridChildren.DataSource = dsResolve.Tables.Count > 2 ? dsResolve.Tables[2] : null;
                _gridReplaced.DataSource = dsResolve.Tables.Count > 3 ? dsResolve.Tables[3] : null;
                _gridHistory.DataSource = dtHistory;

                _viewOnlineContents.BestFitColumns();
                _viewChildren.BestFitColumns();
                _viewReplaced.BestFitColumns();
                _viewHistory.BestFitColumns();

                SetStatus("Resolve Online OK cho LabelId " + _lastValidLabelId + " (" + dtHistory.Rows.Count + " sự kiện lịch sử).", false);
            }
            catch (Exception ex)
            {
                _txtOnlineHeader.Text = "Lỗi Resolve Online:\r\n" + ex.GetBaseException().Message;
                SetStatus("Resolve Online thất bại: " + ex.GetBaseException().Message, true);
            }
        }

        private static DataTable LoadReferenceLabel(string qr)
        {
            const string sql = @"
SELECT h.QrPayload, h.LabelId, h.SiteCode, MAX(c.PartNo) AS PartNo,
       (SELECT c2.LotNo + NCHAR(9) + CONVERT(nvarchar(40), c2.Quantity) + NCHAR(9) + ISNULL(c2.Uom, ip.UnitMeas) + NCHAR(10)
        FROM MES.vw_FVN_HandlingUnitLabelContent c2
        LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = h.SiteCode AND ip.PartNo = c2.PartNo
        WHERE c2.HandlingUnitId = h.HandlingUnitId
        ORDER BY c2.LotNo
        FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)') AS ContentLines
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId = h.HandlingUnitId
WHERE h.QrPayload = @Qr
GROUP BY h.HandlingUnitId, h.QrPayload, h.LabelId, h.SiteCode;";
            var table = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(sql, cn))
            {
                cmd.Parameters.Add("@Qr", SqlDbType.NVarChar, FvnLabelCodec.MaxQrLength).Value = qr;
                using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            }
            if (table.Rows.Count != 1) throw new InvalidOperationException("Không tìm thấy đúng một HU cho tem tham chiếu này.");
            return table;
        }

        private void PreviewLabel()
        {
            if (string.IsNullOrEmpty(_lastValidQr)) DecodeOffline();
            if (string.IsNullOrEmpty(_lastValidQr)) return;
            try
            {
                DataTable table = FvnLabelCodec.IsReference(_lastValidQr)
                    ? HandlingUnitLabelData.Prepare(LoadReferenceLabel(_lastValidQr))
                    : FvnLabelPrintTable.BuildFromQr(new[] { _lastValidQr });
                FvnLabelSnapshot snap; string err;
                FvnLabelCodec.TryDecode(_lastValidQr, out snap, out err);
                LabelDefinition def = snap != null && snap.LabelType == FvnLabelCodec.TypePallet
                    ? FvnLabelCatalog.Pallet : FvnLabelCatalog.Carton;
                LabelReportService.PreviewAndPrint(this, def, table, "Xem trước tem " + (snap == null ? string.Empty : snap.LabelId));
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void SetStatus(string text, bool isError)
        {
            _lblStatus.Text = text;
            _lblStatus.Appearance.ForeColor = isError ? Color.DarkRed : Color.FromArgb(40, 40, 40);
            _lblStatus.Appearance.Options.UseForeColor = true;
        }
    }
}
