using System;
using System.Drawing;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace PCTP.AI
{
    internal sealed class FormAiAssistant : Form
    {
        private readonly AiProviderRouter _router = new AiProviderRouter();
        private readonly TextBox _conversation = new TextBox();
        private readonly TextBox _question = new TextBox();
        private readonly Button _send = new Button();
        private readonly Label _status = new Label();

        public FormAiAssistant()
        {
            Text = "PCTP AI Assistant";
            StartPosition = FormStartPosition.CenterParent;
            MinimumSize = new Size(760, 560);
            Size = new Size(920, 680);
            Font = new Font("Segoe UI", 9F);
            BuildLayout();
            _status.Text = _router.ProviderStatus + " | Chế độ: chỉ phân tích và đề xuất.";
        }

        private void BuildLayout()
        {
            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, Padding = new Padding(12) };
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 42));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 112));
            _status.Dock = DockStyle.Fill;
            _status.TextAlign = ContentAlignment.MiddleLeft;
            _status.AutoEllipsis = true;
            layout.Controls.Add(_status, 0, 0);

            _conversation.Dock = DockStyle.Fill;
            _conversation.Multiline = true;
            _conversation.ReadOnly = true;
            _conversation.ScrollBars = ScrollBars.Vertical;
            _conversation.Font = new Font("Segoe UI", 10F);
            _conversation.BackColor = SystemColors.Window;
            layout.Controls.Add(_conversation, 0, 1);

            var inputPanel = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 2 };
            inputPanel.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            inputPanel.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 120));
            inputPanel.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            inputPanel.RowStyles.Add(new RowStyle(SizeType.Absolute, 28));
            _question.Dock = DockStyle.Fill;
            _question.Multiline = true;
            _question.ScrollBars = ScrollBars.Vertical;
            _question.PlaceholderText = "Nhập câu hỏi về PCTP...";
            inputPanel.Controls.Add(_question, 0, 0);
            _send.Text = "Gửi câu hỏi";
            _send.Dock = DockStyle.Fill;
            _send.Click += async (s, e) => await SendQuestionAsync();
            inputPanel.Controls.Add(_send, 1, 0);
            var note = new Label
            {
                Text = "AI chỉ tư vấn. Không thực hiện giao dịch hoặc thay đổi dữ liệu nghiệp vụ.",
                Dock = DockStyle.Fill,
                ForeColor = Color.DimGray,
                TextAlign = ContentAlignment.MiddleLeft
            };
            inputPanel.Controls.Add(note, 0, 1);
            inputPanel.SetColumnSpan(note, 2);
            layout.Controls.Add(inputPanel, 0, 2);
            Controls.Add(layout);
        }

        private async Task SendQuestionAsync()
        {
            string question = _question.Text.Trim();
            if (question.Length == 0) return;
            _send.Enabled = false;
            _question.Clear();
            _conversation.AppendText("Bạn: " + question + Environment.NewLine + Environment.NewLine);
            _status.Text = "Đang kết nối AI...";
            try
            {
                string answer = await _router.AskAsync(question, CancellationToken.None);
                _conversation.AppendText("PCTP AI: " + answer + Environment.NewLine + Environment.NewLine);
                AiAuditWriter.Record(_router.ProviderStatus, "SUCCESS");
                _status.Text = _router.ProviderStatus + " | Advisory";
            }
            catch (Exception ex)
            {
                _conversation.AppendText("PCTP AI: Không thể xử lý yêu cầu. " + ex.Message + Environment.NewLine + Environment.NewLine);
                AiAuditWriter.Record(_router.ProviderStatus, "FAILED");
                _status.Text = "AI chưa phản hồi thành công. Kiểm tra cấu hình/kết nối.";
            }
            finally
            {
                _send.Enabled = true;
                _question.Focus();
            }
        }
    }
}
