using PCTP.Security;
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Net.Http;
using System.Diagnostics;
using System.Text;
using Newtonsoft.Json.Linq;
using PCTP.Modules.MesBom;
using PCTP.Modules.NhapKho.ComponentReceiving;
using PCTP.Shared.Helpers;
using PCTP.Shell.Navigation;
using System.Data;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace PCTP.AI
{
    internal sealed class FormAiAssistant : Form
    {
        private AiProviderRouter _router = new AiProviderRouter();
        private readonly List<AiChatMessage> _history = new List<AiChatMessage>();
        private readonly TextBox _conversation = new TextBox();
        private readonly TextBox _question = new TextBox();
        private readonly Button _send = new Button();
        private readonly Label _status = new Label();
        private readonly Button _openFlow = new Button();
        private readonly Action<string> _showFlow;
        private string _flowKey;
        private readonly Button _openData = new Button();
        private AiReport _report;
        private readonly PctpAiLearning _learning = new PctpAiLearning();
        private List<AiFinding> _findings = new List<AiFinding>();
        private string _unanswered, _suggestedCommand, _offer, _offerCommand;
        private readonly Action<string> _openScreen;
        private string _bomPart;   // mã BOM vừa hỏi, cho câu "thành phẩm này"
        private (DateTime From, DateTime To)? _delivery;   // khoảng ngày giao vừa hỏi

        public FormAiAssistant(Action<string> showFlow = null, Action<string> openScreen = null)
        {
            _openScreen = openScreen;
            _showFlow = showFlow;
            Text = "PCTP AI Assistant";
            StartPosition = FormStartPosition.Manual;
            FormBorderStyle = FormBorderStyle.Sizable;
            ShowInTaskbar = false;
            MaximizeBox = false;
            MinimumSize = new Size(380, 420);
            Size = new Size(480, 620);
            Font = new Font("Segoe UI", 9F);
            BuildLayout();
            _status.Text = _router.ProviderStatus + " | Chế độ: chỉ phân tích và đề xuất.";
        }

        /// <summary>Ẩn nếu đang hiện; nếu đang ẩn thì hiện ở góc phải dưới cửa sổ chính.</summary>
        public void Toggle(Form owner)
        {
            if (Visible) { Hide(); return; }
            Rectangle area = Rectangle.Intersect(owner.Bounds, Screen.FromControl(owner).WorkingArea);
            Size = new Size(Math.Min(Width, area.Width), Math.Min(Height, area.Height - 60));
            Location = new Point(area.Right - Width - 12, area.Bottom - Height - 56);
            Show(owner);
            _question.Focus();
        }

        /// <summary>Nạp lại model sau khi đổi cấu hình từ menu hệ thống.</summary>
        public void ReloadSettings()
        {
            _router = new AiProviderRouter();
            _status.Text = _router.ProviderStatus;
        }

        // Bấm X hoặc Esc chỉ ẩn, giữ nguyên hội thoại.
        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; Hide(); }
            base.OnFormClosing(e);
        }

        protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
        {
            if (keyData == Keys.Escape) { Hide(); return true; }
            return base.ProcessCmdKey(ref msg, keyData);
        }

        private void ClearConversation()
        {
            // Đang trả lời thì chưa xóa, tránh câu trả lời cũ chen vào hội thoại mới.
            if (!_send.Enabled)
            {
                _status.Text = "Đợi AI trả lời xong rồi xóa.";
                return;
            }
            if (_history.Count == 0) return;
            if (MessageBox.Show(this, "Xóa toàn bộ cuộc trò chuyện này?", "PCTP AI",
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            _history.Clear();
            _conversation.Clear();
            _report = null;
            _bomPart = null;
            _delivery = null;
            _flowKey = null;
            _openData.Visible = false;
            _openFlow.Visible = false;
            _status.Text = "Đã xóa cuộc trò chuyện.";
            _question.Focus();
        }

        private void BuildLayout()
        {
            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, Padding = new Padding(12) };
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 42));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 112));
            var header = new Panel { Dock = DockStyle.Fill };
            _status.Dock = DockStyle.Fill;
            _status.TextAlign = ContentAlignment.MiddleLeft;
            _status.AutoEllipsis = true;
            header.Controls.Add(_status);
            var clear = new Button { Text = "Xóa chat", Dock = DockStyle.Right, Width = 84 };
            clear.Click += (s, e) => ClearConversation();
            header.Controls.Add(clear);
            _openFlow.Text = "Mở sơ đồ chức năng";
            _openFlow.Dock = DockStyle.Right;
            _openFlow.Width = 150;
            _openFlow.Visible = false;
            _openFlow.Click += (s, e) => _showFlow?.Invoke(_flowKey);
            header.Controls.Add(_openFlow);
            _openData.Text = "Bảng && biểu đồ";
            _openData.Dock = DockStyle.Right;
            _openData.Width = 130;
            _openData.Visible = false;
            _openData.Click += (s, e) => ShowReport();
            header.Controls.Add(_openData);
            layout.Controls.Add(header, 0, 0);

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
            _question.PlaceholderText = "Enter để gửi, Shift+Enter xuống dòng";
            _question.KeyDown += async (s, e) =>
            {
                if (e.KeyCode != Keys.Enter || e.Shift) return;
                e.SuppressKeyPress = true;
                if (_send.Enabled) await SendQuestionAsync();
            };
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

        private async Task AnswerWithDataAsync(string question, AiReportKind kind)
        {
            _status.Text = "Đang đọc dữ liệu PCTP...";
            try
            {
                string answer;
                if (kind == AiReportKind.UnsupportedPeriod)
                    answer = "Tôi chưa lọc được số liệu theo ngày / tuần / tháng cụ thể." + Environment.NewLine +
                        "Hỏi được: linh kiện đang nhập; thống kê PO theo nhà cung cấp; theo tháng.";
                else
                {
                    _report = await Task.Run(() => BuildReport(kind));
                    answer = _report.Text + Environment.NewLine + "Số liệu lúc " + DateTime.Now.ToString("HH:mm dd/MM/yyyy") +
                        " (PO trong phạm vi Site của bạn).";
                    _openData.Visible = true;
                }
                _conversation.AppendText(answer + Environment.NewLine + Environment.NewLine);
                // Không đưa số liệu vào lịch sử chat để không gửi dữ liệu nghiệp vụ cho model.
                _history.Add(new AiChatMessage { role = "assistant", content = "(Đã hiển thị báo cáo số liệu cho người dùng.)" });
                if (_history.Count > 12) _history.RemoveAt(0);
                _status.Text = "Trả lời từ dữ liệu PCTP (chỉ đọc).";
                AiAuditWriter.Record("DATA:" + kind, "SUCCESS");
                string q = PctpAiGuides.Normalize(question);
                if (_openData.Visible && q.Contains("bieu do")) ShowReport();
            }
            catch (Exception ex)
            {
                _conversation.AppendText("Không đọc được dữ liệu: " + ex.Message + Environment.NewLine + Environment.NewLine);
                _status.Text = "Không đọc được dữ liệu PCTP.";
                AiAuditWriter.Record("DATA:" + kind, "FAILED");
            }
            finally
            {
                _send.Enabled = true;
                _question.Focus();
            }
        }

        /// <summary>"mở &lt;tên màn hình&gt;": mở qua đúng đường menu nên quyền vẫn được kiểm như khi bấm.</summary>

        private async Task<bool> TryLearningCommandAsync(string question)
        {
            string q = PctpAiGuides.Normalize(question);
            string offer = _offer, command = _offerCommand;
            _offer = _offerCommand = null;
            try
            {
                string reply;
                if (q == "dung" && offer != null)
                    reply = _learning.Teach(offer, command) ? "Đã ghi nhớ câu hỏi." : "Không lưu được câu đích.";
                else if (q.StartsWith("day ") && question.Contains(':') && question.Contains('='))
                {
                    string[] pair = question.Substring(question.IndexOf(':') + 1).Split(new[] { '=' }, 2);
                    reply = pair.Length == 2 && _learning.Teach(pair[0], pair[1].Trim()) ? "Đã học câu hỏi này." : "Câu đích chưa được hỗ trợ.";
                }
                else if (q.StartsWith("quen ") && question.Contains(':'))
                    reply = _learning.Forget(question.Substring(question.IndexOf(':') + 1)) ? "Đã quên." : "Chưa học câu này.";
                else if (q.StartsWith("bo qua ") && question.Contains(':'))
                {
                    string[] words = q.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
                    string reason = question.Substring(question.IndexOf(':') + 1).Trim();
                    if (words.Length < 3 || !int.TryParse(words[2], out int no) || no < 1 || no > _findings.Count || reason.Length == 0)
                        reply = "Cú pháp: bỏ qua <số>: <lý do>";
                    else
                    {
                        _learning.Dismiss(_findings[no - 1], UserSession.Current?.UserName, reason);
                        reply = "Đã ghi nhận cảnh báo là bình thường.";
                    }
                }
                else if (q == "cap nhat du bao" || q == "du bao tieu hao" || (q.StartsWith("du bao tieu hao ") && question.Contains(':')))
                {
                    bool refresh = q == "cap nhat du bao";
                    string part = !refresh && question.Contains(':') ? question.Substring(question.IndexOf(':') + 1).Trim() : "";
                    _status.Text = refresh ? "Đang cập nhật dự báo..." : "Đang đọc dự báo...";
                    reply = await Task.Run(() => PctpAiForecast.Run(part, refresh));
                    AiAuditWriter.Record("DATA:FORECAST", "SUCCESS");
                }
                else if (PctpAiForecast.TryParseQuestion(question, out string asked))
                {
                    _status.Text = "Đang đọc dự báo...";
                    reply = await Task.Run(() => PctpAiForecast.Run(asked, false)) + Environment.NewLine +
                        "Tính theo mức dùng đã qua, chưa xét kế hoạch sản xuất.";
                    AiAuditWriter.Record("DATA:FORECAST", "SUCCESS");
                }
                else if (q == "kiem tra du lieu")
                {
                    _status.Text = "Đang kiểm tra dữ liệu...";
                    var result = await Task.Run(() => PctpAiDataCheck.Run(_learning));
                    _findings = result.Findings;
                    reply = _findings.Count == 0 ? "Không thấy điểm bất thường theo các luật đã chạy." :
                        _findings.Count + " điểm cần xem (chưa chắc là sai):" + Environment.NewLine +
                        string.Join(Environment.NewLine, _findings.Take(20).Select((f, i) => (i + 1) + ". " + f.Rule + " | " + f.PartNo + " | " + f.Detail)) +
                        Environment.NewLine + "Gõ: bỏ qua <số>: <lý do> để ghi nhận cảnh báo bình thường.";
                    if (result.Skipped.Count > 0) reply += Environment.NewLine + "Không kiểm được: " + string.Join("; ", result.Skipped);
                    AiAuditWriter.Record("DATA:CHECK", "SUCCESS");
                }
                else return false;
                _conversation.AppendText(reply + Environment.NewLine + Environment.NewLine);
                _status.Text = "Xong.";
            }
            catch (Exception ex)
            {
                _conversation.AppendText("Lỗi: " + ex.Message + Environment.NewLine + Environment.NewLine);
                _status.Text = "Không thực hiện được.";
            }
            _send.Enabled = true;
            _question.Focus();
            return true;
        }

        private bool TryOpenScreen(string question)
        {
            string q = PctpAiGuides.Normalize(question);
            if (_openScreen == null || !q.StartsWith("mo ")) return false;
            string name = (" " + q.Substring(3) + " ").Replace(" man hinh ", " ").Trim();
            if (name.Length < 4) return false;
            var stages = ModuleFlowCatalog.All.SelectMany(m => m.Lanes).SelectMany(l => l.Stages)
                .GroupBy(s => s.ItemName).Select(g => g.First()).ToList();
            var matches = stages.Where(s => PctpAiGuides.Normalize(s.Caption) == name).ToList();
            if (matches.Count == 0)
                matches = stages.Where(s => (" " + PctpAiGuides.Normalize(s.Caption) + " ").Contains(" " + name + " ")).ToList();
            if (matches.Count == 0) return false;
            _send.Enabled = true;
            if (matches.Count > 1)
            {
                _conversation.AppendText("Có nhiều màn hình khớp, hãy gõ rõ hơn:" + Environment.NewLine +
                    string.Join(Environment.NewLine, matches.Select(s => "- mở " + s.Caption)) +
                    Environment.NewLine + Environment.NewLine);
                return true;
            }
            _conversation.AppendText("Mở màn hình: " + matches[0].Caption + Environment.NewLine + Environment.NewLine);
            _openScreen(matches[0].ItemName);
            return true;
        }

        private async Task AnswerWithNgRiskAsync(string question)
        {
            _status.Text = "Đang đọc tỷ lệ NG và kế hoạch sản xuất...";
            try
            {
                _report = await Task.Run(() => PctpAiNgRisk.Find());
                _conversation.AppendText(_report.Text + Environment.NewLine + Environment.NewLine);
                _openData.Visible = _report.Table.Rows.Count > 0;
                if (_openData.Visible) ShowReport();
                _status.Text = "Trả lời từ lịch sử LOT sản xuất và kế hoạch BOM.";
                AiAuditWriter.Record("DATA:NG_RISK", "SUCCESS");
            }
            catch (Exception ex)
            {
                _conversation.AppendText("Không đọc được rủi ro NG: " + ex.Message + Environment.NewLine + Environment.NewLine);
                _status.Text = "Không đọc được dữ liệu NG.";
                AiAuditWriter.Record("DATA:NG_RISK", "FAILED");
            }
            finally
            {
                _send.Enabled = true;
            }
        }

        private async Task AnswerWithDeliveryAsync(string question)
        {
            _status.Text = "Đang đọc yêu cầu giao, tồn kho và sản xuất...";
            try
            {
                if (PctpAiDelivery.IsLateRiskQuestion(question))
                {
                    _report = await Task.Run(() => PctpAiDelivery.LateRisk());
                    _delivery = null;
                }
                else
                {
                    var period = PctpAiDelivery.Period(question, _delivery ?? (DateTime.Today, DateTime.Today));
                    bool components = PctpAiDelivery.WantsComponents(question);
                    _report = await Task.Run(() => PctpAiDelivery.Find(period.From, period.To, components));
                    _delivery = period;
                }
                _conversation.AppendText(_report.Text + Environment.NewLine + Environment.NewLine);
                _openData.Visible = _report.Table.Rows.Count > 0;
                if (_openData.Visible) ShowReport();
                _status.Text = "Trả lời từ dữ liệu PCTP (chỉ đọc).";
                AiAuditWriter.Record("DATA:DELIVERY", "SUCCESS");
            }
            catch (Exception ex)
            {
                _conversation.AppendText("Không đọc được dữ liệu: " + ex.Message + Environment.NewLine + Environment.NewLine);
                _status.Text = "Không đọc được dữ liệu giao hàng.";
                AiAuditWriter.Record("DATA:DELIVERY", "FAILED");
            }
            finally
            {
                _send.Enabled = true;
            }
        }

        private async Task AnswerWithBomAsync(string question, bool detail)
        {
            _status.Text = "Đang đọc BOM...";
            try
            {
                string lastPart = _bomPart;
                PctpAiBom.Result bom = await Task.Run(() => PctpAiBom.Find(question, detail, lastPart));
                _conversation.AppendText(bom.Text + Environment.NewLine + Environment.NewLine);
                _delivery = null;
                if (bom.PartNo != null) _bomPart = bom.PartNo;
                if (bom.Report != null)
                {
                    _report = bom.Report;
                    _openData.Visible = true;
                    ShowReport();
                }
                else if (bom.PartNo != null && !detail)
                    FormWindowManager.ShowSingle(Owner,
                        () => new FormProductStructureGraphic(bom.Site, bom.PartNo),
                        "AI_BOM|" + bom.Site + "|" + bom.PartNo);
                _status.Text = "Trả lời từ dữ liệu BOM (chỉ đọc).";
                AiAuditWriter.Record("DATA:BOM", "SUCCESS");
            }
            catch (Exception ex)
            {
                _conversation.AppendText("Không đọc được BOM: " + ex.Message + Environment.NewLine + Environment.NewLine);
                _status.Text = "Không đọc được BOM.";
                AiAuditWriter.Record("DATA:BOM", "FAILED");
            }
            finally
            {
                _send.Enabled = true;
            }
        }

        private async Task AnswerWithStatisticsAsync(string question, List<AiStatKind> kinds)
        {
            var plan = PctpAiToolCatalog.Plan(PctpAiGuides.Normalize(question), kinds);
            if (plan.Rejection != null)
            {
                _status.Text = "Đang tìm công cụ gần nhất...";
                string suggestion = null;
                try { suggestion = await PctpAiAgent.SuggestToolAsync(question); }
                catch (Exception ex) { System.Diagnostics.Trace.TraceWarning("AI suggest: " + ex.Message); }
                _unanswered = question;
                _suggestedCommand = suggestion;
                _conversation.AppendText(plan.Rejection + Environment.NewLine +
                    (suggestion == null ? "" : "Gần nhất (chưa chắc đúng ý bạn), gõ: " + suggestion + Environment.NewLine) +
                    Environment.NewLine);
                _status.Text = "Chưa hỗ trợ yêu cầu này.";
                AiAuditWriter.Record("DATA:STATISTICS", "REJECTED");
                _send.Enabled = true;
                return;
            }
            _status.Text = "Đang thống kê...";
            try
            {
                var period = PctpAiStatisticsParser.Period(question, PctpAiGuides.Normalize(question), DateTime.Today);
                var reports = await Task.Run(() => PctpAiStatistics.Build(plan.Requests, period.From, period.To));
                _conversation.AppendText(string.Join(Environment.NewLine + Environment.NewLine, reports.Select(r => r.Text)) +
                    Environment.NewLine + Environment.NewLine);
                _delivery = null;
                if (reports.Count == 1)
                {
                    _report = reports[0];
                    _openData.Visible = true;
                    ShowReport();
                }
                else new FormAiDashboard(reports).Show(this);
                _status.Text = "Trả lời từ dữ liệu PCTP (chỉ đọc).";
                AiAuditWriter.Record("DATA:STATISTICS", "SUCCESS");
                if (_unanswered != null && _suggestedCommand != null &&
                    PctpAiGuides.Normalize(question) == PctpAiGuides.Normalize(_suggestedCommand))
                {
                    _offer = _unanswered;
                    _offerCommand = question;
                    _unanswered = _suggestedCommand = null;
                    _conversation.AppendText("Nếu đây là điều bạn muốn khi hỏi " + _offer +
                        ", gõ: đúng" + Environment.NewLine + Environment.NewLine);
                }
            }
            catch (Exception ex)
            {
                _conversation.AppendText("Không thống kê được: " + ex.Message + Environment.NewLine + Environment.NewLine);
                _status.Text = "Không đọc được dữ liệu thống kê.";
                AiAuditWriter.Record("DATA:STATISTICS", "FAILED");
            }
            finally
            {
                _send.Enabled = true;
            }
        }

        private async Task AnswerWithTimelineAsync(string lot, string part)
        {
            _status.Text = "Đang truy vết LOT...";
            try
            {
                var result = await Task.Run(() => PctpAiTimeline.FindAsync(lot, part));
                _conversation.AppendText(result.Summary + Environment.NewLine + Environment.NewLine);
                if (result.Nodes.Count > 0) new FormAiTimelineView("Timeline LOT " + lot, result.Nodes).Show(this);
                _status.Text = "Trả lời từ dữ liệu truy xuất (chỉ đọc).";
                AiAuditWriter.Record("DATA:TIMELINE", "SUCCESS");
            }
            catch (Exception ex)
            {
                _conversation.AppendText("Không truy vết được: " + ex.Message + Environment.NewLine + Environment.NewLine);
                _status.Text = "Không truy vết được LOT.";
                AiAuditWriter.Record("DATA:TIMELINE", "FAILED");
            }
            finally
            {
                _send.Enabled = true;
            }
        }

        private static AiReport BuildReport(AiReportKind kind)
        {
            // Dịch vụ tự kiểm quyền WAREHOUSE.COMPONENT_RECEIPT/VIEW và phạm vi Site.
            var service = new ComponentReceivingQueryService(new ComponentReceivingQueryRepository());
            DataTable requests = service.ListRequests();
            if (kind != AiReportKind.ReceivingByPart) return PctpAiDataReports.PoSummary(requests, kind);

            var open = requests.Rows.Cast<DataRow>().Where(PctpAiDataReports.IsOpen).ToList();
            if (open.Count > 200)
                throw new InvalidOperationException("Có hơn 200 PO đang mở, hãy xem ở màn Kiểm kê hàng về.");
            DataTable lots = null;
            foreach (DataRow request in open)
            {
                DataTable part = service.ListLots(Convert.ToInt64(request["PurchaseOrderId"]));
                if (lots == null) lots = part; else lots.Merge(part);
            }
            return PctpAiDataReports.ReceivingByPart(lots ?? new DataTable(), open.Count);
        }

        private void ShowReport()
        {
            if (_report != null) new FormAiDataView(_report).Show(this);
        }

        private async Task SendQuestionAsync()
        {
            string question = _question.Text.Trim();
            if (question.Length == 0) return;
            _send.Enabled = false;
            _question.Clear();
            _conversation.AppendText("Bạn: " + question + Environment.NewLine + Environment.NewLine);
            _history.Add(new AiChatMessage { role = "user", content = question });
            if (_history.Count > 12) _history.RemoveAt(0);
            _openFlow.Visible = false;
            _conversation.AppendText("PCTP AI:" + Environment.NewLine);
            _openData.Visible = false;
            if (await TryLearningCommandAsync(question)) return;
            if (_suggestedCommand != null && PctpAiGuides.Normalize(question) != PctpAiGuides.Normalize(_suggestedCommand))
                _unanswered = _suggestedCommand = null;
            string approvedAnswer = null;
            try { approvedAnswer = PctpAiQuestionBacklog.FindApproved(question); }
            catch (Exception ex) { System.Diagnostics.Trace.TraceWarning("AI approved Q&A: " + ex.Message); }
            if (!string.IsNullOrWhiteSpace(approvedAnswer))
            {
                _conversation.AppendText("Trả lời đã được quản trị viên xác nhận:" + Environment.NewLine +
                    approvedAnswer + Environment.NewLine + Environment.NewLine);
                _status.Text = "Trả lời từ kho kiến thức đã duyệt.";
                _send.Enabled = true;
                _question.Focus();
                return;
            }
            string learned = null;
            try { learned = _learning.Find(question); }
            catch (Exception ex) { System.Diagnostics.Trace.TraceWarning("AI learning: " + ex.Message); }
            if (learned != null)
            {
                _conversation.AppendText("Hiểu là (đã học): " + learned + Environment.NewLine);
                question = learned;
            }
            if (TryOpenScreen(question)) return;
            // Đứng trước nhánh giao hàng: "truy xuất giao hàng LOT ..." là câu hỏi truy vết.
            if (PctpAiTimeline.TryParse(question, out string lot, out string part))
            {
                await AnswerWithTimelineAsync(lot, part);
                return;
            }
            if (!question.StartsWith("/"))
            {
                var kinds = PctpAiStatisticsParser.Detect(PctpAiGuides.Normalize(question));
                if (kinds.Count > 0)
                {
                    await AnswerWithStatisticsAsync(question, kinds);
                    return;
                }
            }
            if (!question.StartsWith("/") && PctpAiNgRisk.IsQuestion(question))
            {
                await AnswerWithNgRiskAsync(question);
                return;
            }
            if (!question.StartsWith("/") && PctpAiDelivery.IsQuestion(question, _delivery != null))
            {
                await AnswerWithDeliveryAsync(question);
                return;
            }
            bool detail = PctpAiBom.IsComponentQuestion(question, _bomPart != null);
            if (!question.StartsWith("/") && (detail || PctpAiBom.IsBomQuestion(question)))
            {
                await AnswerWithBomAsync(question, detail);
                return;
            }
            bool prefixed = question.StartsWith("/data ", StringComparison.OrdinalIgnoreCase);
            bool data = prefixed || PctpAiQueries.Find(question) != null;
            if (data || question.StartsWith("/code ", StringComparison.OrdinalIgnoreCase))
            {
                _status.Text = data ? "Đang đọc dữ liệu..." : "Đang đọc mã nguồn...";
                try
                {
                    string answer;
                    if (data)
                    {
                        _report = await Task.Run(() => PctpAiAgent.DataAsync(prefixed ? question.Substring(6) : question));
                        answer = _report.Text;
                        _openData.Visible = true;
                        ShowReport();
                    }
                    else answer = await Task.Run(() => PctpAiAgent.CodeAsync(question.Substring(6)));
                    _conversation.AppendText(answer.Replace("\r", "").Replace("\n", Environment.NewLine) + Environment.NewLine + Environment.NewLine);
                    _status.Text = "Xong (chỉ đọc).";
                    AiAuditWriter.Record(data ? "AGENT:DATA" : "AGENT:CODE", "SUCCESS");
                }
                catch (Exception ex)
                {
                    PctpAiQuestionBacklog.Record(question, data ? "DATA_QUERY_FAILED" : "CODE_QUERY_FAILED", ex.Message);
                    _conversation.AppendText("Lỗi: " + ex.Message + Environment.NewLine + Environment.NewLine);
                    _status.Text = "Không thực hiện được.";
                    AiAuditWriter.Record(data ? "AGENT:DATA" : "AGENT:CODE", "FAILED");
                }
                finally { _send.Enabled = true; }
                return;
            }
            AiReportKind kind = PctpAiDataReports.Detect(question);
            if (kind != AiReportKind.None)
            {
                await AnswerWithDataAsync(question, kind);
                return;
            }
            PctpAiGuides.Guide guide = null;
            try { guide = PctpAiGuides.Find(question); }
            catch (Exception ex) { System.Diagnostics.Trace.TraceWarning("AI guide: " + ex.Message); }
            if (guide != null)
            {
                _history.Add(new AiChatMessage { role = "assistant", content = guide.Body });
                if (_history.Count > 12) _history.RemoveAt(0);
                _conversation.AppendText(guide.Body + Environment.NewLine + Environment.NewLine);
                _flowKey = guide.FlowKey;
                _openFlow.Visible = _showFlow != null && !string.IsNullOrEmpty(_flowKey);
                _status.Text = "Trả lời từ tài liệu quy trình PCTP.";
                _send.Enabled = true;
                _question.Focus();
                return;
            }
            // Xin số liệu mà không công cụ nào nhận: không để model chat tự trả lời.
            if (PctpAiToolCatalog.WantsStatistics(PctpAiGuides.Normalize(question)))
            {
                _status.Text = "Đang tìm công cụ gần nhất...";
                string suggestion = null;
                try { suggestion = await PctpAiAgent.SuggestToolAsync(question); }
                catch (Exception ex) { System.Diagnostics.Trace.TraceWarning("AI suggest: " + ex.Message); }
                _unanswered = question;
                _suggestedCommand = suggestion;
                PctpAiQuestionBacklog.Record(question, "UNSUPPORTED_STATISTICS");
                _conversation.AppendText("Chưa có báo cáo cho yêu cầu này." + Environment.NewLine +
                    (suggestion == null ? PctpAiToolCatalog.Help() : "Gần nhất (chưa chắc đúng ý bạn), gõ: " + suggestion) +
                    Environment.NewLine + Environment.NewLine);
                _status.Text = "Chưa hỗ trợ yêu cầu này.";
                _send.Enabled = true;
                _question.Focus();
                return;
            }
            _status.Text = "Đang chờ AI tạo token đầu tiên...";
            // Progress<T> captures the WinForms UI SynchronizationContext, so each
            // token is appended on the UI thread as soon as Ollama emits it.
            IProgress<string> progress = new Progress<string>(token =>
            {
                _conversation.AppendText(token.Replace("\r", string.Empty).Replace("\n", Environment.NewLine));
                _conversation.SelectionStart = _conversation.TextLength;
                _conversation.ScrollToCaret();
                _status.Text = "AI đang trả lời...";
            });
            try
            {
                string answer = await _router.AskAsync(_history, progress, CancellationToken.None);
                _history.Add(new AiChatMessage { role = "assistant", content = answer });
                if (_history.Count > 12) _history.RemoveAt(0);
                _conversation.AppendText(Environment.NewLine + Environment.NewLine);
                AiAuditWriter.Record(_router.ProviderStatus, "SUCCESS");
                _status.Text = _router.ProviderStatus + " | Advisory";
            }
            catch (Exception ex)
            {
                PctpAiQuestionBacklog.Record(question, "MODEL_RESPONSE_FAILED", ex.Message);
                _conversation.AppendText(Environment.NewLine + "Không thể hoàn tất câu trả lời: " + ex.Message +
                    Environment.NewLine + Environment.NewLine);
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

namespace PCTP.AI
{
    internal sealed class FormAiSettings : Form
    {
        private static readonly HttpClient Http = new HttpClient { Timeout = TimeSpan.FromSeconds(8) };
        private readonly TextBox _endpoint = new TextBox();
        private readonly ComboBox _model = new ComboBox();
        private readonly Label _status = new Label();

        public FormAiSettings()
        {
            Text = "Cấu hình PCTP AI - Ollama nội bộ";
            StartPosition = FormStartPosition.CenterParent;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            ShowInTaskbar = false;
            ClientSize = new Size(600, 280);
            Font = new Font("Segoe UI", 9F);
            BuildLayout();

            string endpoint;
            string model;
            AiSettingsStore.LoadOllama(out endpoint, out model);
            _endpoint.Text = string.IsNullOrWhiteSpace(endpoint) ? "http://127.0.0.1:11434" : endpoint;
            if (!string.IsNullOrWhiteSpace(model)) _model.Text = model;
        }

        private void BuildLayout()
        {
            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(14), ColumnCount = 2, RowCount = 5 };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 125));
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 42));

            var intro = new Label
            {
                Text = "AI chạy nội bộ trên máy tính. Không cần API key và không gửi nội dung chat lên cloud khi dùng model local.",
                Dock = DockStyle.Fill,
                AutoSize = false
            };
            layout.Controls.Add(intro, 0, 0);
            layout.SetColumnSpan(intro, 2);

            layout.Controls.Add(new Label { Text = "Ollama endpoint", Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft }, 0, 1);
            _endpoint.Dock = DockStyle.Fill;
            _endpoint.Text = "http://127.0.0.1:11434";
            layout.Controls.Add(_endpoint, 1, 1);

            layout.Controls.Add(new Label { Text = "Model local", Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft }, 0, 2);
            var modelPanel = new Panel { Dock = DockStyle.Fill };
            _model.Dock = DockStyle.Fill;
            _model.DropDownStyle = ComboBoxStyle.DropDown;
            modelPanel.Controls.Add(_model);
            var refresh = new Button { Text = "Tải model", Dock = DockStyle.Right, Width = 100 };
            refresh.Click += async (s, e) => await RefreshModelsAsync();
            modelPanel.Controls.Add(refresh);
            layout.Controls.Add(modelPanel, 1, 2);

            _status.Dock = DockStyle.Fill;
            _status.TextAlign = ContentAlignment.MiddleLeft;
            _status.ForeColor = Color.DimGray;
            layout.Controls.Add(_status, 0, 3);
            layout.SetColumnSpan(_status, 2);

            var buttons = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft };
            var save = new Button { Text = "Lưu cấu hình", Width = 112 };
            save.Click += (s, e) => SaveSettings();
            var test = new Button { Text = "Kiểm tra kết nối", Width = 132 };
            test.Click += async (s, e) => await RefreshModelsAsync();
            var cancel = new Button { Text = "Đóng", Width = 84, DialogResult = DialogResult.Cancel };
            buttons.Controls.Add(save);
            buttons.Controls.Add(test);
            buttons.Controls.Add(cancel);
            layout.Controls.Add(buttons, 0, 4);
            layout.SetColumnSpan(buttons, 2);
            Controls.Add(layout);
            AcceptButton = save;
            CancelButton = cancel;
        }

        private async Task RefreshModelsAsync()
        {
            string endpoint = _endpoint.Text.Trim().TrimEnd('/');
            if (!Uri.TryCreate(endpoint, UriKind.Absolute, out Uri uri) ||
                uri.Scheme != Uri.UriSchemeHttp ||
                !(string.Equals(uri.Host, "localhost", StringComparison.OrdinalIgnoreCase) ||
                  string.Equals(uri.Host, "127.0.0.1", StringComparison.OrdinalIgnoreCase)))
            {
                _status.Text = "Chỉ chấp nhận Ollama chạy local tại localhost/127.0.0.1.";
                return;
            }

            _status.Text = "Đang kiểm tra Ollama...";
            try
            {
                string json = await Http.GetStringAsync(endpoint + "/api/tags");
                JObject result = JObject.Parse(json);
                var models = result["models"] as JArray;
                if (models == null) throw new InvalidOperationException("Ollama không trả về danh sách model.");
                string selected = _model.Text;
                _model.Items.Clear();
                foreach (JToken item in models)
                {
                    string name = (string)item["name"];
                    if (!string.IsNullOrWhiteSpace(name)) _model.Items.Add(name);
                }
                if (!string.IsNullOrWhiteSpace(selected)) _model.Text = selected;
                else if (_model.Items.Count > 0) _model.SelectedIndex = 0;
                _status.Text = "Kết nối Ollama thành công. Model đã cài: " + _model.Items.Count + ".";
            }
            catch (Exception ex)
            {
                _status.Text = "Không kết nối được Ollama: " + ex.Message +
                    " | Hãy mở Ollama và tải model bằng lệnh ollama pull.";
            }
        }

        private void SaveSettings()
        {
            try
            {
                string endpoint = _endpoint.Text.Trim().TrimEnd('/');
                string model = _model.Text.Trim();
                if (string.IsNullOrWhiteSpace(model))
                {
                    _status.Text = "Hãy chọn hoặc nhập tên model đã cài trên Ollama.";
                    return;
                }
                if (!Uri.TryCreate(endpoint, UriKind.Absolute, out Uri uri) ||
                    uri.Scheme != Uri.UriSchemeHttp ||
                    !(string.Equals(uri.Host, "localhost", StringComparison.OrdinalIgnoreCase) ||
                      string.Equals(uri.Host, "127.0.0.1", StringComparison.OrdinalIgnoreCase)))
                {
                    _status.Text = "Endpoint phải là localhost hoặc 127.0.0.1 để bảo đảm chế độ local.";
                    return;
                }
                AiSettingsStore.SaveOllama(endpoint, model);
                DialogResult = DialogResult.OK;
                Close();
            }
            catch (Exception ex)
            {
                _status.Text = "Không lưu được cấu hình: " + ex.Message;
            }
        }
    }
}
