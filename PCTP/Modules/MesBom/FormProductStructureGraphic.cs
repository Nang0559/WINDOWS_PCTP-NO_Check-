using DevExpress.XtraEditors;
using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Text;
using System.Windows.Forms;
using PCTP.Shared.Lookup;
using PCTP.Shared.MesControls;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.MesBom
{
    /// <summary>
    /// Read-only IFS-style graphical BOM viewer backed by the synchronized IFS snapshot in FVN_PCTP.
    /// </summary>
    public sealed class FormProductStructureGraphic : XtraForm
    {
        private readonly FvnPartSiteLookupControl _partSiteLookup = new FvnPartSiteLookupControl();
        private readonly DateTimePicker _asOf = new DateTimePicker();
        private readonly Button _load = new Button();
        private readonly Button _exportSite = new Button();
        private readonly Button _exportCurrent = new Button();
        private readonly Label _summary = new Label();
        private readonly TreeView _tree = new TreeView();
        private readonly DataGridView _components = new DataGridView();
        private readonly TabControl _tabs = new TabControl();
        private readonly Label _revisionInfo = new Label();
        private readonly string _connectionString;
        private readonly HashSet<string> _path = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private const int MaxDepth = 20;
        private const int WhereUsedMaxRows = 20000;

        // Where-Used (reverse BOM)
        private readonly Button _whereUsed = new Button();
        private readonly Button _exportWhereUsed = new Button();
        private readonly CheckBox _topOnly = new CheckBox();
        private readonly DataGridView _whereUsedGrid = new DataGridView();
        private readonly GroupBox _treeGroup = new GroupBox();
        private TabPage _whereUsedTab;
        private DataTable _whereUsedTable;
        private string _whereUsedSite = string.Empty;
        private string _whereUsedPart = string.Empty;

        private sealed class WhereUsedTag
        {
            public string Site;
            public string Part;
            public string Path;
        }

        private sealed class BomNode
        {
            public string SiteCode;
            public string PartNo;
            public string EngChgLevel;
            public string BomTypeDb;
            public string AlternativeNo;
            public string Description;
            public DateTime EffectiveInDate;
            public DateTime? EffectiveOutDate;
            public int Depth;
        }

        public FormProductStructureGraphic()
        {
            AuthorizationGuard.Demand("MES.BOM_VIEW", "VIEW");
            _connectionString = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            Text = "Cấu trúc sản phẩm - MES / FVN_PCTP";
            WindowState = FormWindowState.Maximized;
            StartPosition = FormStartPosition.CenterParent;
            MinimumSize = new Size(1100, 720);
            BuildLayout();
            Load += (s, e) =>
            {
                try { _partSiteLookup.LoadSites(_connectionString); }
                catch (Exception ex)
                {
                    MessageBox.Show("Không thể nạp danh sách Site/Part từ FVN_PCTP: " + ex.Message,
                        "Tra cứu BOM", MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
            };
        }

        /// <summary>Mở sẵn cây BOM của một mã (trợ lý AI dùng).</summary>
        public FormProductStructureGraphic(string site, string part) : this()
        {
            Shown += (s, e) => OpenStructureOf(new WhereUsedTag { Site = site, Part = part });
        }

        private void BuildLayout()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, Padding = new Padding(8) };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 112));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 26));
            Controls.Add(root);

            var header = new GroupBox { Text = "Thông tin sản phẩm / cấu trúc", Dock = DockStyle.Fill, Padding = new Padding(10) };
            var fields = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 8, RowCount = 2 };
            fields.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 72));
            fields.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 35));
            fields.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 45));
            fields.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 20));
            fields.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 90));
            fields.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 20));
            fields.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 85));
            fields.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 320));
            _partSiteLookup.Dock = DockStyle.Fill;
            fields.Controls.Add(_partSiteLookup, 0, 0);
            fields.SetColumnSpan(_partSiteLookup, 4);
            AddField(fields, "Hiệu lực tại:", _asOf, 4, 0);
            _asOf.Format = DateTimePickerFormat.Short;
            var actions = new FlowLayoutPanel
            {
                Dock = DockStyle.Fill,
                FlowDirection = FlowDirection.LeftToRight,
                WrapContents = false,
                Padding = new Padding(0, 2, 0, 0)
            };
            _load.Text = "Tải cấu trúc";
            _load.Width = 70;
            _load.Height = 30;
            _load.Click += (s, e) => LoadStructure();
            _exportSite.Text = "Xuất BOM theo Site";
            _exportSite.Width = 112;
            _exportSite.Height = 30;
            _exportSite.Click += (s, e) => ExportBom(false);
            _exportCurrent.Text = "Xuất BOM đang xem";
            _exportCurrent.Width = 125;
            _exportCurrent.Height = 30;
            _exportCurrent.Click += (s, e) => ExportBom(true);
            actions.Controls.Add(_load);
            actions.Controls.Add(_exportSite);
            actions.Controls.Add(_exportCurrent);
            fields.Controls.Add(actions, 7, 0);
            _summary.Dock = DockStyle.Fill;
            _summary.TextAlign = ContentAlignment.MiddleLeft;
            _summary.ForeColor = Color.DarkSlateGray;
            fields.Controls.Add(_summary, 1, 1);
            fields.SetColumnSpan(_summary, 6);
            var whereUsedActions = new FlowLayoutPanel
            {
                Dock = DockStyle.Fill,
                FlowDirection = FlowDirection.LeftToRight,
                WrapContents = false,
                Padding = new Padding(0, 2, 0, 0)
            };
            _whereUsed.Text = "Nơi sử dụng";
            _whereUsed.Width = 90;
            _whereUsed.Height = 30;
            _whereUsed.Click += (s, e) => LoadWhereUsed();
            _exportWhereUsed.Text = "Xuất nơi sử dụng";
            _exportWhereUsed.Width = 125;
            _exportWhereUsed.Height = 30;
            _exportWhereUsed.Click += (s, e) => ExportWhereUsed();
            whereUsedActions.Controls.Add(_whereUsed);
            whereUsedActions.Controls.Add(_exportWhereUsed);
            fields.Controls.Add(whereUsedActions, 7, 1);
            header.Controls.Add(fields);
            root.Controls.Add(header, 0, 0);

            var split = new SplitContainer { Dock = DockStyle.Fill, SplitterDistance = 390, FixedPanel = FixedPanel.Panel1 };
            _treeGroup.Text = "Cấu trúc BOM";
            _treeGroup.Dock = DockStyle.Fill;
            _treeGroup.Padding = new Padding(6);
            _tree.Dock = DockStyle.Fill;
            _tree.HideSelection = false;
            _tree.AfterSelect += (s, e) => OnTreeSelect(e.Node);
            _tree.NodeMouseDoubleClick += (s, e) => OpenStructureOf(e.Node?.Tag as WhereUsedTag);
            _treeGroup.Controls.Add(_tree);
            split.Panel1.Controls.Add(_treeGroup);

            var right = new Panel { Dock = DockStyle.Fill };
            _tabs.Dock = DockStyle.Fill;
            var graphical = new TabPage("Cấu trúc BOM");
            ConfigureGrid();
            graphical.Controls.Add(_components);
            _tabs.TabPages.Add(graphical);

            _whereUsedTab = BuildWhereUsedTab();
            _tabs.TabPages.Add(_whereUsedTab);
            _tabs.SelectedIndexChanged += (s, e) => OnTabChanged();
            BuildWhereUsedContextMenus();

            var revisions = new TabPage("Phiên bản");
            _revisionInfo.Dock = DockStyle.Fill;
            _revisionInfo.Padding = new Padding(12);
            _revisionInfo.Text = "Thông tin phiên bản của cấu trúc đang chọn sẽ hiển thị tại đây.";
            revisions.Controls.Add(_revisionInfo);
            _tabs.TabPages.Add(revisions);

            AddReadOnlyTab("Lệnh thay đổi kỹ thuật", "Dữ liệu lệnh thay đổi kỹ thuật chưa có trong ảnh chụp BOM đồng bộ hiện tại.");
            AddReadOnlyTab("Phân bổ chi phí sản phẩm phụ", "Dữ liệu phân bổ chi phí sản phẩm phụ chưa có trong ảnh chụp BOM đồng bộ hiện tại.");
            AddReadOnlyTab("Thuộc tính", "Thuộc tính nguồn được lưu trong ảnh chụp dữ liệu IFS; cần cấu hình ánh xạ được phê duyệt trước khi hiển thị.");

            right.Controls.Add(_tabs);
            split.Panel2.Controls.Add(right);
            root.Controls.Add(split, 0, 1);

            var footer = new Label { Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft, ForeColor = Color.DimGray,
                Text = "Nguồn: FVN_PCTP / IFS snapshot  •  Chỉ đọc  •  Không ghi ngược về Oracle IFS  •  Chuột phải vào mã hàng (cây / linh kiện) → Nơi sử dụng" };
            root.Controls.Add(footer, 0, 2);
        }

        private static void AddField(TableLayoutPanel panel, string caption, Control input, int col, int row)
        {
            var label = new Label { Text = caption, Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleRight };
            input.Dock = DockStyle.Fill;
            panel.Controls.Add(label, col, row);
            panel.Controls.Add(input, col + 1, row);
        }

        private void AddReadOnlyTab(string title, string message)
        {
            var page = new TabPage(title);
            page.Controls.Add(new Label { Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleCenter, ForeColor = Color.DimGray, Text = message });
            _tabs.TabPages.Add(page);
        }

        private void ConfigureGrid()
        {
            _components.Dock = DockStyle.Fill;
            _components.ReadOnly = true;
            _components.AllowUserToAddRows = false;
            _components.AllowUserToDeleteRows = false;
            _components.AllowUserToResizeRows = false;
            _components.MultiSelect = false;
            _components.SelectionMode = DataGridViewSelectionMode.FullRowSelect;
            _components.AutoGenerateColumns = false;
            _components.AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.DisplayedCells;
            _components.RowHeadersVisible = false;
            _components.BackgroundColor = SystemColors.Window;
            AddColumn("LineItemNo", "Dòng", 85);
            AddColumn("ComponentPartNo", "Mã linh kiện", 160);
            AddColumn("Description", "Mô tả linh kiện", 240);
            AddColumn("UnitMeas", "ĐVT", 65);
            AddColumn("QtyPerAssembly", "SL trên mỗi cụm", 110);
            AddColumn("OperationNo", "Công đoạn", 90);
            AddColumn("ComponentScrap", "Tỷ lệ hao hụt", 90);
            AddColumn("ConsumptionItem", "Hạng mục tiêu hao", 120);
            AddColumn("PhantomConsume", "Tiêu hao cụm ảo", 120);
            AddColumn("EffectiveInDate", "Ngày hiệu lực từ", 100);
            AddColumn("EffectiveOutDate", "Ngày hiệu lực đến", 100);
            _components.CellFormatting += ComponentsCellFormatting;
        }

        private static void ComponentsCellFormatting(object sender, DataGridViewCellFormattingEventArgs e)
        {
            var grid = sender as DataGridView;
            if (grid == null || e.RowIndex < 0 || e.ColumnIndex < 0) return;
            DataGridViewColumn column = grid.Columns[e.ColumnIndex];
            string field = string.IsNullOrWhiteSpace(column.DataPropertyName) ? column.Name : column.DataPropertyName;
            string localized = FvnGridLocalizer.LocalizeValue(field, e.Value);
            if (string.Equals(localized, Convert.ToString(e.Value), StringComparison.Ordinal)) return;
            e.Value = localized;
            e.FormattingApplied = true;
        }

        private void AddColumn(string name, string title, int width)
        {
            _components.Columns.Add(new DataGridViewTextBoxColumn { Name = name, HeaderText = title, DataPropertyName = name, Width = width, SortMode = DataGridViewColumnSortMode.Automatic });
        }

        private void LoadStructure()
        {
            if (string.IsNullOrWhiteSpace(_connectionString))
            {
                MessageBox.Show("Thiếu connection string FVN_PCTP.", "BOM", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            string part = _partSiteLookup.SelectedPartNo;
            string site = _partSiteLookup.SelectedSiteCode;
            if (part.Length == 0 || site.Length == 0)
            {
                MessageBox.Show("Vui lòng nhập Part No và Site. Site là bắt buộc, không tự mặc định.", "BOM", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }

            try
            {
                _tree.BeginUpdate();
                _tree.Nodes.Clear();
                _treeGroup.Text = "Cấu trúc BOM";
                _components.DataSource = null;
                _path.Clear();
                using (var connection = new SqlConnection(_connectionString))
                {
                    connection.Open();
                    var header = FindHeader(connection, site, part);
                    if (header == null)
                    {
                        _summary.Text = "Không tìm thấy BOM hiệu lực cho Part/Site đã chọn.";
                        _tree.Nodes.Add("Không có cấu trúc BOM");
                        return;
                    }
                    var root = new TreeNode(part + " - " + header.Description + " [" + header.BomTypeDb + " / Phiên bản " + header.EngChgLevel + "]");
                    root.Tag = header;
                    _tree.Nodes.Add(root);
                    AddChildren(connection, root, header, 0);
                    root.Expand();
                    _tree.SelectedNode = root;
                    _summary.Text = "Site: " + site + "   |   Phiên bản: " + header.EngChgLevel +
                        "   |   Loại: " + header.BomTypeDb + "   |   Phương án: " + header.AlternativeNo;
                    _revisionInfo.Text = "Mã hàng: " + part + Environment.NewLine +
                        "Site: " + site + Environment.NewLine +
                        "Phiên bản kỹ thuật: " + header.EngChgLevel + Environment.NewLine +
                        "Loại cấu trúc: " + header.BomTypeDb + Environment.NewLine +
                        "Phương án: " + header.AlternativeNo + Environment.NewLine +
                        "Hiệu lực từ: " + header.EffectiveInDate.ToString("d") + Environment.NewLine +
                        "Hiệu lực đến: " + (header.EffectiveOutDate.HasValue ? header.EffectiveOutDate.Value.ToString("d") : "Đang hiệu lực");
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show("Không thể tải cấu trúc sản phẩm: " + ex.Message, "BOM", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            finally { _tree.EndUpdate(); }
        }

        private BomNode FindHeader(SqlConnection connection, string site, string part)
        {
            const string sql = @"
SELECT TOP (1) h.SiteCode,h.PartNo,h.EngChgLevel,h.BomTypeDb,
       h.EffectiveInDate,h.EffectiveOutDate,
       ISNULL(pc.Description,ip.Description) AS Description,
       ISNULL(a.AlternativeNo,'*') AS AlternativeNo
FROM IFS.BomHeader h
LEFT JOIN IFS.PartCatalog pc ON pc.PartNo=h.PartNo
LEFT JOIN IFS.InventoryPart ip ON ip.SiteCode=h.SiteCode AND ip.PartNo=h.PartNo
LEFT JOIN IFS.BomAlternative a ON a.SiteCode=h.SiteCode AND a.PartNo=h.PartNo
 AND a.EngChgLevel=h.EngChgLevel AND a.BomTypeDb=h.BomTypeDb
WHERE h.SiteCode=@SiteCode AND h.PartNo=@PartNo
 AND h.EffectiveInDate<=@AsOf AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate>=@AsOf)
ORDER BY CASE WHEN a.AlternativeNo='*' THEN 0 ELSE 1 END,h.EffectiveInDate DESC,h.EngChgLevel DESC,a.AlternativeNo;";
            using (var cmd = new SqlCommand(sql, connection))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 20).Value = site;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = part;
                cmd.Parameters.Add("@AsOf", SqlDbType.DateTime2).Value = _asOf.Value.Date;
                using (var reader = cmd.ExecuteReader())
                {
                    if (!reader.Read()) return null;
                    return new BomNode
                    {
                        SiteCode = Convert.ToString(reader["SiteCode"]),
                        PartNo = Convert.ToString(reader["PartNo"]),
                        EngChgLevel = Convert.ToString(reader["EngChgLevel"]),
                        BomTypeDb = Convert.ToString(reader["BomTypeDb"]),
                        AlternativeNo = Convert.ToString(reader["AlternativeNo"]),
                        Description = Convert.ToString(reader["Description"]),
                        EffectiveInDate = Convert.ToDateTime(reader["EffectiveInDate"], CultureInfo.InvariantCulture),
                        EffectiveOutDate = reader.IsDBNull(reader.GetOrdinal("EffectiveOutDate"))
                            ? (DateTime?)null
                            : Convert.ToDateTime(reader["EffectiveOutDate"], CultureInfo.InvariantCulture),
                        Depth = 0
                    };
                }
            }
        }

        private void AddChildren(SqlConnection connection, TreeNode parent, BomNode current, int depth)
        {
            if (depth >= MaxDepth) return;
            string pathKey = current.SiteCode + "|" + current.PartNo + "|" + current.EngChgLevel + "|" + current.BomTypeDb + "|" + current.AlternativeNo;
            if (!_path.Add(pathKey)) return;
            foreach (DataRow row in ReadComponents(connection, current).Rows)
            {
                string childPart = Convert.ToString(row["ComponentPartNo"]);
                var childNode = new TreeNode(childPart + " - " + Convert.ToString(row["Description"]));
                var childBom = FindHeader(connection, current.SiteCode, childPart);
                if (childBom != null)
                {
                    childNode.Tag = childBom;
                    parent.Nodes.Add(childNode);
                    AddChildren(connection, childNode, childBom, depth + 1);
                }
                else
                {
                    childNode.Tag = new BomNode { SiteCode = current.SiteCode, PartNo = childPart, Description = Convert.ToString(row["Description"]), Depth = depth + 1 };
                    parent.Nodes.Add(childNode);
                }
            }
            _path.Remove(pathKey);
        }

        private DataTable ReadComponents(SqlConnection connection, BomNode node)
        {
            const string sql = @"
SELECT c.LineItemNo,c.ComponentPartNo,ISNULL(pc.Description,ip.Description) AS Description,
       ISNULL(ip.UnitMeas,pc.UnitCode) AS UnitMeas,c.QtyPerAssembly,c.OperationNo,
       c.ComponentScrap,c.ConsumptionItem,c.PhantomConsume,c.EffectiveInDate,c.EffectiveOutDate
FROM IFS.BomComponent c
LEFT JOIN IFS.PartCatalog pc ON pc.PartNo=c.ComponentPartNo
LEFT JOIN IFS.InventoryPart ip ON ip.SiteCode=c.SiteCode AND ip.PartNo=c.ComponentPartNo
WHERE c.SiteCode=@SiteCode AND c.PartNo=@PartNo AND c.EngChgLevel=@Revision
 AND c.BomTypeDb=@BomType AND c.AlternativeNo=@Alternative
 AND c.EffectiveInDate<=@AsOf AND (c.EffectiveOutDate IS NULL OR c.EffectiveOutDate>=@AsOf)
ORDER BY c.LineSequence,c.LineItemNo;";
            using (var cmd = new SqlCommand(sql, connection))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 20).Value = node.SiteCode;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = node.PartNo;
                cmd.Parameters.Add("@Revision", SqlDbType.NVarChar, 24).Value = node.EngChgLevel;
                cmd.Parameters.Add("@BomType", SqlDbType.NVarChar, 80).Value = node.BomTypeDb;
                cmd.Parameters.Add("@Alternative", SqlDbType.NVarChar, 80).Value = node.AlternativeNo;
                cmd.Parameters.Add("@AsOf", SqlDbType.DateTime2).Value = _asOf.Value.Date;
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        // ------------------------------------------------------------------
        // Where-Used (reverse BOM): from any part -> every structure that uses it
        // ------------------------------------------------------------------

        private bool _autoLoadingWhereUsed;

        /// <summary>Opening the Where-Used tab for the first time runs it for the Part currently selected in the filter.</summary>
        private void OnTabChanged()
        {
            if (_autoLoadingWhereUsed || _tabs.SelectedTab != _whereUsedTab || _whereUsedTable != null) return;
            string part = _partSiteLookup.SelectedPartNo;
            string site = _partSiteLookup.SelectedSiteCode;
            if (part.Length == 0 || site.Length == 0) return;
            _autoLoadingWhereUsed = true;
            try { LoadWhereUsed(site, part); }
            finally { _autoLoadingWhereUsed = false; }
        }

        private void BuildWhereUsedContextMenus()
        {
            // Right-click a node of the structure tree.
            var treeMenu = new ContextMenuStrip();
            var treeItem = new ToolStripMenuItem("Tra nơi sử dụng: mã hàng này đang được dùng ở đâu?");
            treeItem.Click += (s, e) =>
            {
                WhereUsedTag tag = TagOfNode(_tree.SelectedNode);
                if (tag != null) LoadWhereUsed(tag.Site, tag.Part);
            };
            treeMenu.Items.Add(treeItem);
            _tree.ContextMenuStrip = treeMenu;
            _tree.NodeMouseClick += (s, e) =>
            {
                if (e.Button == MouseButtons.Right) _tree.SelectedNode = e.Node;
            };

            // Right-click a component row of the structure grid.
            var gridMenu = new ContextMenuStrip();
            var gridItem = new ToolStripMenuItem("Tra nơi sử dụng linh kiện này");
            gridItem.Click += (s, e) =>
            {
                DataGridViewRow current = _components.CurrentRow;
                DataRowView view = current == null ? null : current.DataBoundItem as DataRowView;
                if (view == null) return;
                WhereUsedTag owner = TagOfNode(_tree.SelectedNode);
                string site = owner != null ? owner.Site : _partSiteLookup.SelectedSiteCode;
                LoadWhereUsed(site, Convert.ToString(view["ComponentPartNo"]));
            };
            gridMenu.Items.Add(gridItem);
            _components.ContextMenuStrip = gridMenu;
            _components.CellMouseDown += (s, e) =>
            {
                if (e.Button != MouseButtons.Right || e.RowIndex < 0) return;
                _components.ClearSelection();
                _components.Rows[e.RowIndex].Selected = true;
                _components.CurrentCell = _components.Rows[e.RowIndex].Cells[Math.Max(0, e.ColumnIndex)];
            };
        }

        private static WhereUsedTag TagOfNode(TreeNode node)
        {
            if (node == null) return null;
            var wu = node.Tag as WhereUsedTag;
            if (wu != null) return wu;
            var bom = node.Tag as BomNode;
            if (bom != null && !string.IsNullOrEmpty(bom.PartNo) && !string.IsNullOrEmpty(bom.SiteCode))
                return new WhereUsedTag { Site = bom.SiteCode, Part = bom.PartNo };
            return null;
        }

        private TabPage BuildWhereUsedTab()
        {
            var page = new TabPage("Nơi sử dụng");
            ConfigureWhereUsedGrid();

            var toolbar = new FlowLayoutPanel
            {
                Dock = DockStyle.Top,
                Height = 32,
                FlowDirection = FlowDirection.LeftToRight,
                WrapContents = false,
                Padding = new Padding(4, 4, 0, 0)
            };
            _topOnly.Text = "Chỉ hiện cấp gốc (thành phẩm / cấu trúc trên cùng)";
            _topOnly.AutoSize = true;
            _topOnly.CheckedChanged += (s, e) => ApplyWhereUsedFilter();
            var hint = new Label
            {
                Text = "Nhấp đúp vào một dòng (hoặc nút trên cây) để mở cấu trúc BOM của mã hàng đó.",
                AutoSize = true,
                ForeColor = Color.DimGray,
                Padding = new Padding(16, 3, 0, 0)
            };
            var lookupButton = new Button { Text = "Tra nơi sử dụng mã hàng đang chọn", AutoSize = true, Height = 24 };
            lookupButton.Click += (s, e) => LoadWhereUsed();
            toolbar.Controls.Add(lookupButton);
            toolbar.Controls.Add(_topOnly);
            toolbar.Controls.Add(hint);

            // Fill control first, Top-docked toolbar last (WinForms docking order).
            page.Controls.Add(_whereUsedGrid);
            page.Controls.Add(toolbar);
            return page;
        }

        private void ConfigureWhereUsedGrid()
        {
            _whereUsedGrid.Dock = DockStyle.Fill;
            _whereUsedGrid.ReadOnly = true;
            _whereUsedGrid.AllowUserToAddRows = false;
            _whereUsedGrid.AllowUserToDeleteRows = false;
            _whereUsedGrid.AllowUserToResizeRows = false;
            _whereUsedGrid.MultiSelect = false;
            _whereUsedGrid.SelectionMode = DataGridViewSelectionMode.FullRowSelect;
            _whereUsedGrid.AutoGenerateColumns = false;
            _whereUsedGrid.RowHeadersVisible = false;
            _whereUsedGrid.BackgroundColor = SystemColors.Window;
            AddWhereUsedColumn("Lvl", "Cấp", 45, null);
            AddWhereUsedColumn("ParentSite", "Site", 60, null);
            AddWhereUsedColumn("ParentPart", "Được dùng trong (cụm cha)", 170, null);
            AddWhereUsedColumn("ParentDescription", "Mô tả cụm cha", 240, null);
            AddWhereUsedColumn("EngChgLevel", "Phiên bản", 50, null);
            AddWhereUsedColumn("BomTypeDb", "Loại cấu trúc", 80, null);
            AddWhereUsedColumn("AlternativeNo", "Phương án", 75, null);
            AddWhereUsedColumn("ComponentPartNo", "Linh kiện (cấp trực tiếp)", 170, null);
            AddWhereUsedColumn("UnitMeas", "ĐVT", 55, null);
            AddWhereUsedColumn("QtyPerAssembly", "SL trên mỗi cụm", 100, "0.######");
            AddWhereUsedColumn("LineCount", "Số dòng", 60, null);
            AddWhereUsedColumn("OperationNo", "Công đoạn", 85, null);
            AddWhereUsedColumn("ComponentScrap", "Tỷ lệ hao hụt", 80, "0.######");
            AddWhereUsedColumn("EffectiveInDate", "Ngày hiệu lực từ", 90, "d");
            AddWhereUsedColumn("EffectiveOutDate", "Ngày hiệu lực đến", 90, "d");
            _whereUsedGrid.Columns.Add(new DataGridViewCheckBoxColumn
            {
                Name = "IsTopLevel",
                HeaderText = "Cấp gốc",
                DataPropertyName = "IsTopLevel",
                Width = 65,
                SortMode = DataGridViewColumnSortMode.Automatic
            });
            _whereUsedGrid.CellDoubleClick += (s, e) =>
            {
                if (e.RowIndex < 0) return;
                var view = _whereUsedGrid.Rows[e.RowIndex].DataBoundItem as DataRowView;
                if (view == null) return;
                OpenStructureOf(new WhereUsedTag
                {
                    Site = Convert.ToString(view["ParentSite"]),
                    Part = Convert.ToString(view["ParentPart"])
                });
            };
        }

        private void AddWhereUsedColumn(string name, string title, int width, string format)
        {
            var column = new DataGridViewTextBoxColumn
            {
                Name = name,
                HeaderText = title,
                DataPropertyName = name,
                Width = width,
                SortMode = DataGridViewColumnSortMode.Automatic
            };
            if (!string.IsNullOrEmpty(format)) column.DefaultCellStyle.Format = format;
            _whereUsedGrid.Columns.Add(column);
        }

        private void OnTreeSelect(TreeNode node)
        {
            var wu = node == null ? null : node.Tag as WhereUsedTag;
            if (wu != null)
            {
                if (!string.Equals(wu.Path, BomWhereUsedQuery.RootPath(_whereUsedSite, _whereUsedPart), StringComparison.Ordinal))
                    SelectWhereUsedRow(wu.Path);
                return;
            }
            LoadComponents(node == null ? null : node.Tag as BomNode);
        }

        private void LoadWhereUsed()
        {
            if (string.IsNullOrWhiteSpace(_connectionString))
            {
                MessageBox.Show("Thiếu cấu hình kết nối FVN_PCTP.", "Nơi sử dụng", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            string part = _partSiteLookup.SelectedPartNo;
            string site = _partSiteLookup.SelectedSiteCode;
            if (part.Length == 0 || site.Length == 0)
            {
                MessageBox.Show("Vui lòng nhập mã hàng và Site. Site là bắt buộc, không tự mặc định.", "Nơi sử dụng",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            LoadWhereUsed(site, part);
        }

        /// <summary>Core Where-Used: independent from the Site/Part lookup so it can run for any tree node or grid row.</summary>
        private void LoadWhereUsed(string site, string part)
        {
            if (string.IsNullOrWhiteSpace(_connectionString))
            {
                MessageBox.Show("Thiếu cấu hình kết nối FVN_PCTP.", "Nơi sử dụng", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (string.IsNullOrWhiteSpace(site) || string.IsNullOrWhiteSpace(part)) return;

            Cursor previous = Cursor.Current;
            try
            {
                Cursor.Current = Cursors.WaitCursor;
                bool truncated;
                DataTable data = BomWhereUsedQuery.Fetch(_connectionString, site, part, _asOf.Value.Date,
                    MaxDepth, WhereUsedMaxRows, out truncated);

                _whereUsedTable = data;
                _whereUsedSite = site;
                _whereUsedPart = part;
                _whereUsedGrid.DataSource = data.DefaultView;
                ApplyWhereUsedFilter();
                BuildWhereUsedTree(site, part, data);
                _tabs.SelectedTab = _whereUsedTab;

                int topCount = new DataView(data, "IsTopLevel = true", string.Empty, DataViewRowState.CurrentRows)
                    .ToTable(true, "ParentSite", "ParentPart").Rows.Count;
                if (data.Rows.Count == 0)
                {
                    _summary.Text = "Nơi sử dụng  |  Site: " + site + "  |  Mã hàng: " + part +
                        "  |  Không có BOM hiệu lực nào đang dùng part này tại ngày " + _asOf.Value.ToString("d") + ".";
                }
                else
                {
                    _summary.Text = "Nơi sử dụng  |  Site: " + site + "  |  Mã hàng: " + part +
                        "  |  " + data.Rows.Count + " dòng sử dụng  |  " + topCount + " cấu trúc gốc" +
                        (truncated ? "  |  CẢNH BÁO: đã cắt ở " + WhereUsedMaxRows + " dòng" : string.Empty);
                }
                if (truncated)
                {
                    MessageBox.Show("Kết quả vượt " + WhereUsedMaxRows + " dòng nên chỉ hiển thị các cấp gần nhất. " +
                        "Hãy chọn mã hàng cụ thể hơn hoặc đổi ngày hiệu lực.", "Nơi sử dụng",
                        MessageBoxButtons.OK, MessageBoxIcon.Warning);
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show("Không thể tải nơi sử dụng: " + ex.Message, "Nơi sử dụng", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            finally { Cursor.Current = previous; }
        }

        private void BuildWhereUsedTree(string site, string part, DataTable data)
        {
            try
            {
                _tree.BeginUpdate();
                _tree.Nodes.Clear();
                _components.DataSource = null;
                _path.Clear();
                _treeGroup.Text = "Nơi sử dụng (các cụm cha)";

                string rootDescription = string.Empty;
                if (data.Rows.Count > 0) rootDescription = Convert.ToString(data.Rows[0]["ComponentDescription"]);
                var root = new TreeNode(part + (rootDescription.Length > 0 ? " - " + rootDescription : string.Empty) + "  [đang tra cứu]");
                root.Tag = new WhereUsedTag { Site = site, Part = part, Path = BomWhereUsedQuery.RootPath(site, part) };
                _tree.Nodes.Add(root);

                var map = new Dictionary<string, TreeNode>(StringComparer.Ordinal);
                map[BomWhereUsedQuery.RootPath(site, part)] = root;
                foreach (DataRow row in data.Rows) // already ordered by level
                {
                    string path = Convert.ToString(row["Path"]);
                    TreeNode parentNode;
                    if (!map.TryGetValue(BomWhereUsedQuery.ParentPathOf(path), out parentNode)) continue;

                    string parentPart = Convert.ToString(row["ParentPart"]);
                    string description = Convert.ToString(row["ParentDescription"]);
                    bool top = Convert.ToBoolean(row["IsTopLevel"], CultureInfo.InvariantCulture);
                    string qty = Convert.ToDecimal(row["QtyPerAssembly"], CultureInfo.InvariantCulture)
                        .ToString("0.######", CultureInfo.InvariantCulture);
                    string text = parentPart + (description.Length > 0 ? " - " + description : string.Empty) +
                        "   [SL " + qty + " | Phiên bản " + Convert.ToString(row["EngChgLevel"]) + "]" +
                        (top ? "   << CẤP GỐC" : string.Empty);
                    var node = new TreeNode(text);
                    node.Tag = new WhereUsedTag { Site = Convert.ToString(row["ParentSite"]), Part = parentPart, Path = path };
                    if (top) node.ForeColor = Color.DarkGreen;
                    parentNode.Nodes.Add(node);
                    map[path] = node;
                }

                if (data.Rows.Count <= 500) _tree.ExpandAll(); else root.Expand();
                _tree.SelectedNode = root;
            }
            finally { _tree.EndUpdate(); }
        }

        private void ApplyWhereUsedFilter()
        {
            if (_whereUsedTable == null) return;
            _whereUsedTable.DefaultView.RowFilter = _topOnly.Checked ? "IsTopLevel = true" : string.Empty;
        }

        private void SelectWhereUsedRow(string path)
        {
            if (string.IsNullOrEmpty(path) || _whereUsedGrid.Rows.Count == 0) return;
            foreach (DataGridViewRow gridRow in _whereUsedGrid.Rows)
            {
                var view = gridRow.DataBoundItem as DataRowView;
                if (view == null || !string.Equals(Convert.ToString(view["Path"]), path, StringComparison.Ordinal)) continue;
                _whereUsedGrid.ClearSelection();
                gridRow.Selected = true;
                if (gridRow.Visible && _whereUsedGrid.Columns.Count > 0)
                    _whereUsedGrid.CurrentCell = gridRow.Cells[0];
                return;
            }
        }

        /// <summary>Loads the downward structure of a part found by Where-Used.</summary>
        private void OpenStructureOf(WhereUsedTag tag)
        {
            if (tag == null || string.IsNullOrEmpty(tag.Part) || string.IsNullOrEmpty(tag.Site)) return;
            if (!string.Equals(_partSiteLookup.SelectedSiteCode, tag.Site, StringComparison.OrdinalIgnoreCase))
                _partSiteLookup.SiteEditor.EditValue = tag.Site;
            _partSiteLookup.PartEditor.EditValue = tag.Part;
            if (_partSiteLookup.SelectedPartNo.Length == 0)
            {
                MessageBox.Show("Không chọn được Part " + tag.Part + " / Site " + tag.Site + " trong bộ lọc.",
                    "BOM", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            LoadStructure();
            _tabs.SelectedIndex = 0;
        }

        private void ExportWhereUsed()
        {
            if (_whereUsedTable == null || _whereUsedTable.Rows.Count == 0)
            {
                MessageBox.Show("Chưa có dữ liệu nơi sử dụng. Hãy chọn mã hàng và bấm Nơi sử dụng trước.", "Xuất nơi sử dụng",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            AuthorizationGuard.DemandActionAndScope("MES.BOM_VIEW", "EXPORT", "SITE", _whereUsedSite, _whereUsedSite);

            using (var dialog = new SaveFileDialog())
            {
                dialog.Filter = "Tệp CSV dùng với Excel (*.csv)|*.csv";
                dialog.DefaultExt = "csv";
                dialog.AddExtension = true;
                dialog.FileName = "WHEREUSED_" + SafeFileName(_whereUsedPart) + "_" + SafeFileName(_whereUsedSite) + "_" +
                    _asOf.Value.ToString("yyyyMMdd") + ".csv";
                if (dialog.ShowDialog(this) != DialogResult.OK) return;

                try
                {
                    // Export exactly what is shown (respects the "chỉ cấp gốc" filter).
                    DataTable data = _whereUsedTable.DefaultView.ToTable();
                    if (data.Columns.Contains("Path")) data.Columns.Remove("Path");
                    using (var writer = new StreamWriter(dialog.FileName, false, new UTF8Encoding(true)))
                    {
                        for (int col = 0; col < data.Columns.Count; col++)
                        {
                            if (col > 0) writer.Write(",");
                            writer.Write(Csv(data.Columns[col].ColumnName));
                        }
                        writer.WriteLine();
                        foreach (DataRow row in data.Rows)
                        {
                            for (int col = 0; col < data.Columns.Count; col++)
                            {
                                if (col > 0) writer.Write(",");
                                writer.Write(Csv(Convert.ToString(row[col], CultureInfo.InvariantCulture)));
                            }
                            writer.WriteLine();
                        }
                    }
                    MessageBox.Show("Đã xuất " + data.Rows.Count + " dòng nơi sử dụng.\r\n" + dialog.FileName,
                        "Xuất nơi sử dụng", MessageBoxButtons.OK, MessageBoxIcon.Information);
                }
                catch (Exception ex)
                {
                    MessageBox.Show("Xuất nơi sử dụng thất bại: " + ex.Message, "Xuất nơi sử dụng",
                        MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
            }
        }

        /// <summary>
        /// Exports the synchronized BOM snapshot as UTF-8 CSV (Excel compatible).
        /// Site export includes every effective BOM component for the selected site;
        /// current export is limited to the BOM header selected in the structure tree.
        /// </summary>
        private void ExportBom(bool currentOnly)
        {
            string site = _partSiteLookup.SelectedSiteCode;
            AuthorizationGuard.DemandActionAndScope("MES.BOM_VIEW", "EXPORT", "SITE", site, site);
            if (string.IsNullOrWhiteSpace(_connectionString))
            {
                MessageBox.Show("Thiếu cấu hình kết nối FVN_PCTP.", "Xuất BOM", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (site.Length == 0)
            {
                MessageBox.Show("Vui lòng nhập Site trước khi xuất. Không tự mặc định Site.", "Xuất BOM", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }

            BomNode selected = currentOnly ? _tree.SelectedNode?.Tag as BomNode : null;
            if (currentOnly && (selected == null || string.IsNullOrWhiteSpace(selected.EngChgLevel)))
            {
                MessageBox.Show("Hãy chọn một đầu mục BOM trên cây cấu trúc trước khi xuất BOM đang xem.", "Xuất BOM", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            if (selected != null && !string.Equals(selected.SiteCode, site, StringComparison.OrdinalIgnoreCase))
            {
                MessageBox.Show("Site trên BOM đang chọn không khớp Site nhập ở bộ lọc.", "Xuất BOM", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }

            using (var dialog = new SaveFileDialog())
            {
                dialog.Filter = "Tệp CSV dùng với Excel (*.csv)|*.csv";
                dialog.DefaultExt = "csv";
                dialog.AddExtension = true;
                dialog.FileName = currentOnly
                    ? "BOM_" + SafeFileName(selected.PartNo) + "_" + SafeFileName(site) + ".csv"
                    : "BOM_ALL_" + SafeFileName(site) + "_" + _asOf.Value.ToString("yyyyMMdd") + ".csv";
                if (dialog.ShowDialog(this) != DialogResult.OK) return;

                try
                {
                    DataTable data;
                    using (var connection = new SqlConnection(_connectionString))
                    using (var command = new SqlCommand(@"
SELECT h.SiteCode, h.PartNo, ISNULL(parent.Description, iparent.Description) AS ParentDescription,
       h.EngChgLevel, h.BomTypeDb, ISNULL(a.AlternativeNo,'*') AS AlternativeNo,
       h.EffectiveInDate AS HeaderEffectiveIn, h.EffectiveOutDate AS HeaderEffectiveOut,
       c.LineItemNo, c.LineSequence, c.ComponentPartNo,
       ISNULL(child.Description, ichild.Description) AS ComponentDescription,
       ISNULL(ichild.UnitMeas,child.UnitCode) AS UnitMeas,
       c.QtyPerAssembly, c.OperationNo, c.ComponentScrap, c.ConsumptionItem,
       c.PhantomConsume, c.EffectiveInDate AS ComponentEffectiveIn,
       c.EffectiveOutDate AS ComponentEffectiveOut
FROM IFS.BomHeader h
LEFT JOIN IFS.BomAlternative a
  ON a.SiteCode=h.SiteCode AND a.PartNo=h.PartNo
 AND a.EngChgLevel=h.EngChgLevel AND a.BomTypeDb=h.BomTypeDb
LEFT JOIN IFS.BomComponent c
  ON c.SiteCode=h.SiteCode AND c.PartNo=h.PartNo
 AND c.EngChgLevel=h.EngChgLevel AND c.BomTypeDb=h.BomTypeDb
 AND c.AlternativeNo=ISNULL(a.AlternativeNo,'*')
 AND c.EffectiveInDate<=@AsOf
 AND (c.EffectiveOutDate IS NULL OR c.EffectiveOutDate>=@AsOf)
LEFT JOIN IFS.PartCatalog parent ON parent.PartNo=h.PartNo
LEFT JOIN IFS.InventoryPart iparent ON iparent.SiteCode=h.SiteCode AND iparent.PartNo=h.PartNo
LEFT JOIN IFS.PartCatalog child ON child.PartNo=c.ComponentPartNo
LEFT JOIN IFS.InventoryPart ichild ON ichild.SiteCode=h.SiteCode AND ichild.PartNo=c.ComponentPartNo
WHERE h.SiteCode=@SiteCode
  AND h.EffectiveInDate<=@AsOf
  AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate>=@AsOf)
  AND (@PartNo IS NULL OR (h.PartNo=@PartNo AND h.EngChgLevel=@Revision
       AND h.BomTypeDb=@BomType AND ISNULL(a.AlternativeNo,'*')=@Alternative))
ORDER BY h.PartNo,h.EngChgLevel,h.BomTypeDb,ISNULL(a.AlternativeNo,'*'),c.LineSequence,c.LineItemNo;", connection))
                    {
                        command.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 20).Value = site;
                        command.Parameters.Add("@AsOf", SqlDbType.DateTime2).Value = _asOf.Value.Date;
                        command.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value =
                            currentOnly ? (object)selected.PartNo : DBNull.Value;
                        command.Parameters.Add("@Revision", SqlDbType.NVarChar, 24).Value =
                            currentOnly ? (object)selected.EngChgLevel : DBNull.Value;
                        command.Parameters.Add("@BomType", SqlDbType.NVarChar, 80).Value =
                            currentOnly ? (object)selected.BomTypeDb : DBNull.Value;
                        command.Parameters.Add("@Alternative", SqlDbType.NVarChar, 80).Value =
                            currentOnly ? (object)selected.AlternativeNo : DBNull.Value;
                        using (var adapter = new SqlDataAdapter(command))
                        {
                            data = new DataTable();
                            adapter.Fill(data);
                        }
                    }

                    if (data.Rows.Count == 0)
                    {
                        MessageBox.Show("Không có dữ liệu BOM hiệu lực để xuất theo điều kiện đã chọn.", "Xuất BOM",
                            MessageBoxButtons.OK, MessageBoxIcon.Information);
                        return;
                    }

                    using (var writer = new StreamWriter(dialog.FileName, false, new UTF8Encoding(true)))
                    {
                        for (int col = 0; col < data.Columns.Count; col++)
                        {
                            if (col > 0) writer.Write(",");
                            writer.Write(Csv(data.Columns[col].ColumnName));
                        }
                        writer.WriteLine();
                        foreach (DataRow row in data.Rows)
                        {
                            for (int col = 0; col < data.Columns.Count; col++)
                            {
                                if (col > 0) writer.Write(",");
                                writer.Write(Csv(Convert.ToString(row[col], CultureInfo.InvariantCulture)));
                            }
                            writer.WriteLine();
                        }
                    }

                    MessageBox.Show("Đã xuất " + data.Rows.Count + " dòng BOM.\r\n" + dialog.FileName +
                        "\r\n\r\nTệp CSV UTF-8 có thể mở trực tiếp bằng Microsoft Excel.",
                        "Xuất BOM", MessageBoxButtons.OK, MessageBoxIcon.Information);
                }
                catch (Exception ex)
                {
                    MessageBox.Show("Xuất BOM thất bại: " + ex.Message, "Xuất BOM",
                        MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
            }
        }

        private static string Csv(string value)
        {
            if (value == null) return "";
            return "\"" + value.Replace("\"", "\"\"") + "\"";
        }

        private static string SafeFileName(string value)
        {
            if (string.IsNullOrWhiteSpace(value)) return "NA";
            foreach (char invalid in Path.GetInvalidFileNameChars())
                value = value.Replace(invalid, '_');
            return value;
        }

        private void LoadComponents(BomNode node)
        {
            if (node == null || string.IsNullOrWhiteSpace(node.EngChgLevel))
            {
                _components.DataSource = null;
                return;
            }
            try
            {
                using (var connection = new SqlConnection(_connectionString))
                {
                    connection.Open();
                    _components.DataSource = ReadComponents(connection, node);
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show("Không thể đọc linh kiện: " + ex.Message, "BOM", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }
    }
}
