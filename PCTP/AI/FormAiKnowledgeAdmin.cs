using System;
using System.Data;
using System.IO;
using System.Linq;
using System.Windows.Forms;

namespace PCTP.AI
{
    /// <summary>Local knowledge administration. Imported office documents are normalized to UTF-8 text.</summary>
    internal sealed class FormAiKnowledgeAdmin : Form
    {
        private readonly DataGridView _grid = new DataGridView();
        private readonly Label _status = new Label();

        public FormAiKnowledgeAdmin()
        {
            Text = "PCTP AI - Quản trị kiến thức";
            StartPosition = FormStartPosition.CenterParent;
            MinimumSize = new System.Drawing.Size(760, 480);
            Size = new System.Drawing.Size(900, 580);
            Font = new System.Drawing.Font("Segoe UI", 9F);
            BuildLayout();
            ReloadDocuments();
        }

        private void BuildLayout()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(12), ColumnCount = 1, RowCount = 3 };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 34));

            var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.LeftToRight };
            var add = new Button { Text = "Thêm tài liệu", Width = 120, Height = 32 };
            add.Click += (s, e) => ImportDocuments();
            var remove = new Button { Text = "Xóa tài liệu", Width = 110, Height = 32 };
            remove.Click += (s, e) => RemoveSelected();
            var refresh = new Button { Text = "Làm mới", Width = 90, Height = 32 };
            refresh.Click += (s, e) => ReloadDocuments();
            var folder = new Button { Text = "Mở thư mục", Width = 110, Height = 32 };
            folder.Click += (s, e) => OpenFolder();
            var scan = new Button { Text = "Quét mã nguồn", Width = 120, Height = 32 };
            scan.Click += (s, e) => ScanSource();
            actions.Controls.Add(add);
            actions.Controls.Add(remove);
            actions.Controls.Add(refresh);
            actions.Controls.Add(folder);
            actions.Controls.Add(scan);
            root.Controls.Add(actions, 0, 0);

            _grid.Dock = DockStyle.Fill;
            _grid.ReadOnly = true;
            _grid.AllowUserToAddRows = false;
            _grid.AllowUserToDeleteRows = false;
            _grid.AllowUserToResizeRows = false;
            _grid.MultiSelect = false;
            _grid.SelectionMode = DataGridViewSelectionMode.FullRowSelect;
            _grid.AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.Fill;
            _grid.RowHeadersVisible = false;
            _grid.Columns.Add("Name", "Tài liệu");
            _grid.Columns.Add("Type", "Định dạng");
            _grid.Columns.Add("Size", "Dung lượng");
            _grid.Columns.Add("Updated", "Cập nhật");
            _grid.Columns.Add("Path", "Đường dẫn");
            _grid.Columns["Name"].FillWeight = 28;
            _grid.Columns["Type"].FillWeight = 12;
            _grid.Columns["Size"].FillWeight = 12;
            _grid.Columns["Updated"].FillWeight = 20;
            _grid.Columns["Path"].FillWeight = 38;
            root.Controls.Add(_grid, 0, 1);

            _status.Dock = DockStyle.Fill;
            _status.TextAlign = System.Drawing.ContentAlignment.MiddleLeft;
            _status.ForeColor = System.Drawing.Color.DimGray;
            root.Controls.Add(_status, 0, 2);
            Controls.Add(root);
        }

        private void ImportDocuments()
        {
            using (var dialog = new OpenFileDialog
            {
                Title = "Chọn tài liệu nghiệp vụ PCTP",
                Filter = "Tài liệu hỗ trợ (*.md;*.txt;*.pdf;*.doc;*.docx)|*.md;*.txt;*.pdf;*.doc;*.docx",
                Multiselect = true,
                CheckFileExists = true
            })
            {
                if (dialog.ShowDialog(this) != DialogResult.OK) return;
                int imported = 0;
                var errors = new System.Text.StringBuilder();
                foreach (string file in dialog.FileNames)
                {
                    try
                    {
                        PctpAiKnowledge.ImportDocument(file);
                        imported++;
                    }
                    catch (Exception ex)
                    {
                        errors.AppendLine(Path.GetFileName(file) + ": " + ex.Message);
                    }
                }
                ReloadDocuments();
                string message = "Đã nhập " + imported + " tài liệu.";
                if (errors.Length > 0) message += Environment.NewLine + "Tài liệu chưa nhập được:" + Environment.NewLine + errors;
                MessageBox.Show(this, message, "PCTP AI", MessageBoxButtons.OK,
                    errors.Length > 0 ? MessageBoxIcon.Warning : MessageBoxIcon.Information);
            }
        }

        private void RemoveSelected()
        {
            if (_grid.SelectedRows.Count == 0) return;
            string path = Convert.ToString(_grid.SelectedRows[0].Cells["Path"].Value);
            if (string.IsNullOrWhiteSpace(path)) return;
            if (MessageBox.Show(this, "Xóa tài liệu khỏi Knowledge Base?\r\n" + Path.GetFileName(path),
                "Xác nhận", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            try
            {
                PctpAiKnowledge.DeleteKnowledgeDocument(path);
                ReloadDocuments();
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, "Không xóa được tài liệu: " + ex.Message, "PCTP AI",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void ScanSource()
        {
            using (var dialog = new FolderBrowserDialog
            {
                Description = "Chọn thư mục gốc repository PCTP hoặc thư mục PCTP chứa PCTP.Net10.csproj.",
                ShowNewFolderButton = false
            })
            {
                if (dialog.ShowDialog(this) != DialogResult.OK) return;
                try
                {
                    string result = PctpAiSourceScanner.Generate(dialog.SelectedPath);
                    ReloadDocuments();
                    MessageBox.Show(this, result, "PCTP AI - Quét mã nguồn",
                        MessageBoxButtons.OK, MessageBoxIcon.Information);
                }
                catch (Exception ex)
                {
                    MessageBox.Show(this, "Không thể tạo tài liệu từ mã nguồn: " + ex.Message,
                        "PCTP AI", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                }
            }
        }

        private void ReloadDocuments()
        {
            _grid.Rows.Clear();
            var files = PctpAiKnowledge.GetKnowledgeFiles();
            foreach (string path in files)
            {
                var info = new FileInfo(path);
                _grid.Rows.Add(info.Name, info.Extension.TrimStart('.').ToUpperInvariant(),
                    (info.Length / 1024.0).ToString("N1") + " KB", info.LastWriteTime.ToString("dd/MM/yyyy HH:mm"),
                    info.FullName);
            }
            _status.Text = "Knowledge Base: " + files.Length + " tài liệu | " +
                PctpAiKnowledge.GetKnowledgeDirectory() +
                " | PDF/Word được chuyển thành TXT để lập chỉ mục; bản gốc không bị sửa.";
        }

        private void OpenFolder()
        {
            try
            {
                System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo
                {
                    FileName = PctpAiKnowledge.GetKnowledgeDirectory(),
                    UseShellExecute = true
                });
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, ex.Message, "PCTP AI", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }
    }
}
