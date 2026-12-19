using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;

namespace PCTP.Security
{
    /// <summary>
    /// Đăng nhập / khởi tạo quản trị viên. Giao diện hai cột: bên trái là khối thương hiệu (gradient), bên phải là biểu mẫu
    /// phẳng; lỗi hiện ngay dưới biểu mẫu, có hiện/ẩn mật khẩu và "Ghi nhớ đăng nhập" (xem <see cref="LoginCredentialStore"/>).
    /// </summary>
    public sealed class LoginForm : XtraForm
    {
        private static readonly Color Navy = Color.FromArgb(18, 52, 94);
        private static readonly Color Blue = Color.FromArgb(35, 105, 165);
        private static readonly Color Ink = Color.FromArgb(32, 41, 56);
        private static readonly Color Muted = Color.FromArgb(110, 120, 135);

        private const int FormWidth = 780;
        private const int FormHeight = 480;
        private const int BrandWidth = 290;
        private new const int Margin = 44;

        private readonly AuthenticationService _authentication;
        private readonly Panel _brand = new Panel { Dock = DockStyle.Left, Width = BrandWidth };
        private readonly Panel _right = new Panel { Dock = DockStyle.Fill, BackColor = Color.White };
        private readonly TextEdit _userName = new TextEdit();
        private readonly TextEdit _displayName = new TextEdit();
        private readonly TextEdit _password = new TextEdit();
        private readonly TextEdit _confirm = new TextEdit();
        private readonly LabelControl _userLabel = new LabelControl { Text = "Tên đăng nhập" };
        private readonly LabelControl _displayNameLabel = new LabelControl { Text = "Họ tên hiển thị" };
        private readonly LabelControl _passwordLabel = new LabelControl { Text = "Mật khẩu" };
        private readonly LabelControl _confirmLabel = new LabelControl { Text = "Xác nhận mật khẩu" };
        private readonly LabelControl _heading = new LabelControl();
        private readonly LabelControl _subHeading = new LabelControl();
        private readonly LabelControl _hint = new LabelControl();
        private readonly LabelControl _error = new LabelControl();
        private readonly CheckEdit _showPassword = new CheckEdit { Text = "Hiện mật khẩu" };
        private readonly CheckEdit _remember = new CheckEdit { Text = "Ghi nhớ đăng nhập" };
        private readonly SimpleButton _submit = new SimpleButton();
        private readonly SimpleButton _close = new SimpleButton();
        private bool _bootstrap;

        public UserSession AuthenticatedSession { get; private set; }

        public LoginForm(AuthenticationService authentication)
        {
            _authentication = authentication ?? throw new ArgumentNullException(nameof(authentication));
            Text = "PCTP / MES - Đăng nhập";
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.None;
            MaximizeBox = false;
            MinimizeBox = false;
            ShowIcon = false;
            KeyPreview = true;
            ClientSize = new Size(FormWidth, FormHeight);
            Appearance.Font = new Font("Segoe UI", 9F);
            Build();
            Shown += InitializeMode;
            KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Escape) return;
                DialogResult = DialogResult.Cancel;
                Close();
            };
            Paint += (s, e) => e.Graphics.DrawRectangle(new Pen(Color.FromArgb(190, 198, 210)), 0, 0, Width - 1, Height - 1);
        }

        // ------------------------------------------------------------------ build
        private void Build()
        {
            Controls.Add(_right);
            Controls.Add(_brand);
            _brand.Paint += PaintBrand;
            _brand.MouseDown += (s, e) => BeginDrag();

            StyleHeadline(_heading, 22F, FontStyle.Bold, Navy);
            StyleHeadline(_subHeading, 8.5F, FontStyle.Bold, Muted);
            _heading.MouseDown += (s, e) => BeginDrag();
            _subHeading.MouseDown += (s, e) => BeginDrag();
            _right.MouseDown += (s, e) => BeginDrag();

            foreach (LabelControl caption in new[] { _userLabel, _displayNameLabel, _passwordLabel, _confirmLabel })
            {
                caption.Appearance.Font = new Font("Segoe UI", 9F, FontStyle.Bold);
                caption.Appearance.ForeColor = Ink;
                caption.Appearance.Options.UseForeColor = true;
            }
            foreach (TextEdit editor in new[] { _userName, _displayName, _password, _confirm })
            {
                editor.Properties.BorderStyle = BorderStyles.Simple;
                editor.Properties.AutoHeight = false;
                editor.Properties.Appearance.Font = new Font("Segoe UI", 10.5F);
                editor.Properties.Appearance.Options.UseFont = true;
                editor.Properties.NullValuePromptShowForEmptyValue = true;
            }
            _userName.Properties.NullValuePrompt = "Nhập tên đăng nhập";
            _displayName.Properties.NullValuePrompt = "Họ tên hiển thị";
            _password.Properties.NullValuePrompt = "Nhập mật khẩu";
            _confirm.Properties.NullValuePrompt = "Nhập lại mật khẩu";
            _password.Properties.UseSystemPasswordChar = true;
            _confirm.Properties.UseSystemPasswordChar = true;

            _showPassword.CheckedChanged += (s, e) =>
            {
                _password.Properties.UseSystemPasswordChar = !_showPassword.Checked;
                _confirm.Properties.UseSystemPasswordChar = !_showPassword.Checked;
            };
            _remember.Properties.Caption = "Ghi nhớ đăng nhập";
            _remember.ToolTip = "Lưu tên đăng nhập và mật khẩu (mã hoá theo tài khoản Windows của máy này) để lần sau tự điền sẵn.";

            _hint.Appearance.ForeColor = Muted;
            _hint.Appearance.Options.UseForeColor = true;
            _hint.AutoSizeMode = LabelAutoSizeMode.None;

            _error.Appearance.ForeColor = Color.Firebrick;
            _error.Appearance.Options.UseForeColor = true;
            _error.AutoSizeMode = LabelAutoSizeMode.None;

            _submit.Text = "ĐĂNG NHẬP";
            _submit.Appearance.Font = new Font("Segoe UI", 10F, FontStyle.Bold);
            _submit.Appearance.BackColor = Blue;
            _submit.Appearance.ForeColor = Color.White;
            _submit.Appearance.Options.UseFont = true;
            _submit.Appearance.Options.UseBackColor = true;
            _submit.Appearance.Options.UseForeColor = true;
            _submit.Click += Submit;
            AcceptButton = _submit;

            _close.Text = "✕";
            _close.Appearance.Font = new Font("Segoe UI", 10F);
            _close.Appearance.Options.UseFont = true;
            _close.ToolTip = "Thoát (Esc)";
            _close.Click += (s, e) => { DialogResult = DialogResult.Cancel; Close(); };

            foreach (Control control in new Control[]
            {
                _heading, _subHeading, _userLabel, _userName, _displayNameLabel, _displayName,
                _passwordLabel, _password, _confirmLabel, _confirm, _showPassword, _remember,
                _error, _submit, _hint, _close
            })
                _right.Controls.Add(control);
            LayoutRight();
        }

        private static void StyleHeadline(LabelControl label, float size, FontStyle style, Color color)
        {
            label.Appearance.Font = new Font("Segoe UI", size, style);
            label.Appearance.ForeColor = color;
            label.Appearance.Options.UseFont = true;
            label.Appearance.Options.UseForeColor = true;
            label.AutoSizeMode = LabelAutoSizeMode.None;
        }

        /// <summary>Xếp các ô theo thứ tự từ trên xuống, chỉ chừa chỗ cho ô đang hiển thị (không để khoảng trống khi đăng nhập thường).</summary>
        private void LayoutRight()
        {
            int width = FormWidth - BrandWidth - Margin * 2;
            _close.SetBounds(FormWidth - BrandWidth - 40, 8, 32, 28);
            _heading.SetBounds(Margin, 44, width, 40);
            _subHeading.SetBounds(Margin + 2, 86, width, 20);

            int top = 126;
            top = Row(_userLabel, _userName, top, width, true);
            top = Row(_displayNameLabel, _displayName, top, width, _bootstrap);
            top = Row(_passwordLabel, _password, top, width, true);
            top = Row(_confirmLabel, _confirm, top, width, _bootstrap);

            _showPassword.SetBounds(Margin, top, 130, 22);
            _remember.SetBounds(Margin + 140, top, 170, 22);
            _remember.Visible = !_bootstrap;
            top += 30;
            _error.SetBounds(Margin, top, width, 34);
            _submit.SetBounds(Margin, FormHeight - 112, width, 42);
            _hint.SetBounds(Margin, FormHeight - 56, width, 36);
        }

        private int Row(LabelControl caption, TextEdit editor, int top, int width, bool visible)
        {
            caption.Visible = visible;
            editor.Visible = visible;
            if (!visible) return top;
            caption.SetBounds(Margin, top, width, 20);
            editor.SetBounds(Margin, top + 22, width, 34);
            return top + 66;
        }

        // ------------------------------------------------------------------ brand panel
        private void PaintBrand(object sender, PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
            Rectangle rect = _brand.ClientRectangle;
            using (var brush = new LinearGradientBrush(rect, Navy, Color.FromArgb(40, 118, 190), LinearGradientMode.ForwardDiagonal))
                g.FillRectangle(brush, rect);

            // Hai vòng tròn mờ làm điểm nhấn.
            using (var soft = new SolidBrush(Color.FromArgb(22, 255, 255, 255)))
            {
                g.FillEllipse(soft, -80, rect.Height - 210, 300, 300);
                g.FillEllipse(soft, rect.Width - 120, -60, 220, 220);
            }

            using (var title = new Font("Segoe UI", 30F, FontStyle.Bold))
            using (var tag = new Font("Segoe UI", 10F))
            using (var small = new Font("Segoe UI", 8.5F))
            using (var white = new SolidBrush(Color.White))
            using (var pale = new SolidBrush(Color.FromArgb(205, 225, 245)))
            {
                g.DrawString("PCTP", title, white, 34, 110);
                g.DrawString("MES", title, pale, 34, 160);
                g.DrawString("Hệ thống quản lý\nsản xuất & giao hàng", tag, pale, 38, 232);
                string version = Assembly.GetExecutingAssembly().GetName().Version.ToString(3);
                g.DrawString("Phiên bản " + version, small, pale, 38, rect.Height - 40);
            }
        }

        // ------------------------------------------------------------------ mode / submit
        private void InitializeMode(object sender, EventArgs e)
        {
            try
            {
                _bootstrap = !_authentication.HasUsers();
                _heading.Text = _bootstrap ? "Khởi tạo quản trị viên" : "Chào mừng trở lại";
                _subHeading.Text = _bootstrap ? "THIẾT LẬP TÀI KHOẢN QUẢN TRỊ ĐẦU TIÊN" : "ĐĂNG NHẬP HỆ THỐNG PCTP / MES";
                _hint.Text = _bootstrap
                    ? "Tài khoản khởi tạo đầu tiên sẽ được gán vai trò SYSTEM_ADMIN."
                    : "Sử dụng tài khoản được quản lý trong cơ sở dữ liệu FVN_PCTP.";
                _submit.Text = _bootstrap ? "TẠO QUẢN TRỊ VIÊN" : "ĐĂNG NHẬP";
                LayoutRight();

                if (_bootstrap) { _userName.Focus(); return; }

                string savedUser, savedPassword;
                if (LoginCredentialStore.TryLoad(out savedUser, out savedPassword))
                {
                    _userName.Text = savedUser;
                    _password.Text = savedPassword ?? string.Empty;
                    _remember.Checked = true;
                    if (string.IsNullOrEmpty(_password.Text)) _password.Focus(); else _submit.Focus();
                }
                else _userName.Focus();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Không thể kết nối hệ thống xác thực.\r\n" + ex.Message,
                    Text, MessageBoxButtons.OK, MessageBoxIcon.Error);
                DialogResult = DialogResult.Abort;
                Close();
            }
        }

        private void Submit(object sender, EventArgs e)
        {
            _error.Text = string.Empty;
            try
            {
                string finalPassword = _password.Text;
                if (_bootstrap)
                {
                    if (!string.Equals(_password.Text, _confirm.Text, StringComparison.Ordinal))
                        throw new InvalidOperationException("Mật khẩu xác nhận không khớp.");
                    AuthenticatedSession = _authentication.InitializeFirstAdmin(
                        _userName.Text, _displayName.Text, _password.Text);
                }
                else
                {
                    AuthenticatedSession = _authentication.Authenticate(_userName.Text, _password.Text);
                    if (AuthenticatedSession.MustChangePassword)
                    {
                        using (var dialog = new ChangePasswordDialog(true))
                        {
                            if (dialog.ShowDialog(this) != DialogResult.OK)
                            {
                                AuthenticatedSession = null;
                                return;
                            }
                            _authentication.ChangePassword(AuthenticatedSession, null, dialog.NewPassword);
                            AuthenticatedSession = _authentication.Authenticate(_userName.Text, dialog.NewPassword);
                            finalPassword = dialog.NewPassword;
                        }
                    }
                }

                // Chỉ ghi nhớ SAU khi đăng nhập thành công; bỏ chọn thì xoá thông tin đã lưu.
                if (!_bootstrap)
                {
                    if (_remember.Checked) LoginCredentialStore.Save(_userName.Text, finalPassword);
                    else LoginCredentialStore.Clear();
                }

                UserSession.SignIn(AuthenticatedSession);
                DialogResult = DialogResult.OK;
                Close();
            }
            catch (Exception ex)
            {
                _error.Text = ex.Message;
                _password.Text = string.Empty;
                _confirm.Text = string.Empty;
                _password.Focus();
            }
        }

        // ------------------------------------------------------------------ drag window (form không viền)
        [DllImport("user32.dll")] private static extern bool ReleaseCapture();
        [DllImport("user32.dll")] private static extern IntPtr SendMessage(IntPtr hWnd, int msg, int wParam, int lParam);

        private void BeginDrag()
        {
            ReleaseCapture();
            SendMessage(Handle, 0xA1 /* WM_NCLBUTTONDOWN */, 2 /* HTCAPTION */, 0);
        }
    }
}
