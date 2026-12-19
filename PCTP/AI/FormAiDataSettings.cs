using System;
using System.Data.SqlClient;
using System.Drawing;
using System.IO;
using System.Text;
using System.Windows.Forms;
using Newtonsoft.Json.Linq;

namespace PCTP.AI
{
    /// <summary>Cấu hình kết nối SQL chỉ đọc và thư mục mã nguồn, mã hóa DPAPI theo user Windows.</summary>
    internal sealed class FormAiDataSettings : Form
    {
        private static readonly string SettingsPath = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PCTP", "AI", "data.bin");

        private readonly TextBox _server = new TextBox(), _database = new TextBox(), _user = new TextBox(),
            _password = new TextBox { UseSystemPasswordChar = true }, _source = new TextBox();
        private readonly Label _status = new Label { AutoSize = true, MaximumSize = new Size(520, 0) };

        /// <summary>Giá trị đã lưu; chưa lưu thì lấy biến môi trường.</summary>
        public static new void Load(out string connection, out string source)
        {
            connection = Environment.GetEnvironmentVariable("PCTP_AI_SQL_CONNECTION");
            source = Environment.GetEnvironmentVariable("PCTP_AI_SOURCE_DIR");
            try
            {
                if (!File.Exists(SettingsPath)) return;
                var json = JObject.Parse(Encoding.UTF8.GetString(AiSettingsStore.Unprotect(File.ReadAllBytes(SettingsPath))));
                connection = (string)json["connection"];
                source = (string)json["source"];
            }
            catch (Exception ex) { System.Diagnostics.Trace.TraceWarning("AI data settings: " + ex.Message); }
        }

        public FormAiDataSettings()
        {
            Text = "PCTP AI - Dữ liệu SQL và mã nguồn";
            StartPosition = FormStartPosition.CenterParent;
            AutoSize = true;
            AutoSizeMode = AutoSizeMode.GrowAndShrink;
            Font = new Font("Segoe UI", 9F);
            var layout = new TableLayoutPanel { AutoSize = true, ColumnCount = 2, Padding = new Padding(14) };
            AddRow(layout, "Server SQL", _server);
            AddRow(layout, "Database", _database);
            AddRow(layout, "User chỉ đọc", _user);
            AddRow(layout, "Mật khẩu", _password);
            AddRow(layout, "Thư mục mã nguồn", _source);
            var buttons = new FlowLayoutPanel { AutoSize = true };
            AddButton(buttons, "Chọn thư mục", (s, e) =>
            {
                using var dialog = new FolderBrowserDialog();
                if (dialog.ShowDialog(this) == DialogResult.OK) _source.Text = dialog.SelectedPath;
            });
            AddButton(buttons, "Kiểm tra", (s, e) => Check(false));
            AddButton(buttons, "Lưu", (s, e) => Check(true));
            layout.Controls.Add(buttons, 1, layout.RowCount++);
            layout.Controls.Add(_status, 1, layout.RowCount++);
            Controls.Add(layout);

            _database.Text = "FVN_PCTP";
            _user.Text = "pctp_ai";
            Load(out string connection, out string source);
            _source.Text = source;
            if (string.IsNullOrWhiteSpace(connection)) return;
            try
            {
                var builder = new SqlConnectionStringBuilder(connection);
                _server.Text = builder.DataSource;
                _database.Text = builder.InitialCatalog;
                _user.Text = builder.UserID;
                _password.Text = builder.Password;
            }
            catch (ArgumentException) { _status.Text = "Chuỗi kết nối đã lưu không hợp lệ."; }
        }

        private static void AddRow(TableLayoutPanel layout, string caption, TextBox box)
        {
            box.Width = 380;
            layout.Controls.Add(new Label { Text = caption, AutoSize = true, Anchor = AnchorStyles.Left }, 0, layout.RowCount);
            layout.Controls.Add(box, 1, layout.RowCount++);
        }

        private static void AddButton(FlowLayoutPanel panel, string text, EventHandler click)
        {
            var button = new Button { Text = text, AutoSize = true };
            button.Click += click;
            panel.Controls.Add(button);
        }

        private async void Check(bool save)
        {
            try
            {
                var builder = new SqlConnectionStringBuilder
                {
                    DataSource = _server.Text.Trim(), InitialCatalog = _database.Text.Trim(),
                    UserID = _user.Text.Trim(), Password = _password.Text,
                    TrustServerCertificate = true, ConnectTimeout = 10
                };
                _status.Text = "Đang kiểm tra...";
                using (var connection = new SqlConnection(builder.ConnectionString))
                {
                    await connection.OpenAsync();
                    // Từ chối tài khoản có quyền ghi (vd sa hoặc user của PCTP).
                    using var command = new SqlCommand("SELECT COUNT(*) FROM sys.fn_my_permissions(NULL, 'DATABASE') " +
                        "WHERE permission_name IN ('INSERT','UPDATE','DELETE','EXECUTE','ALTER','CONTROL')", connection);
                    if ((int)await command.ExecuteScalarAsync() > 0)
                    {
                        _status.Text = "Tài khoản này có quyền ghi/chạy lệnh. Hãy dùng user chỉ đọc (pctp_ai).";
                        return;
                    }
                }
                if (save)
                {
                    var json = new JObject { ["connection"] = builder.ConnectionString, ["source"] = _source.Text.Trim() };
                    Directory.CreateDirectory(Path.GetDirectoryName(SettingsPath));
                    File.WriteAllBytes(SettingsPath, AiSettingsStore.Protect(Encoding.UTF8.GetBytes(json.ToString())));
                }
                _status.Text = save ? "Đã lưu. Hỏi /data ngay được, không cần mở lại PCTP." : "Kết nối chỉ đọc thành công.";
            }
            catch (Exception ex) { _status.Text = "Lỗi: " + ex.Message; }
        }
    }
}
