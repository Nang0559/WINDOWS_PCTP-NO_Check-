using DevExpress.XtraEditors;
using PCTP.Shell.Help;
using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Windows.Forms;

internal sealed class FormWmsHelp : XtraForm
{
    private readonly WmsHelpService _service;
    private readonly ListBoxControl _topics;
    private readonly DevExpress.XtraEditors.TextEdit _search;
    private readonly IList<WmsHelpTopic> _allTopics;
    private readonly LabelControl _title;
    private readonly RichTextBox _content;
    private readonly GroupControl _diagramGroup;
    private readonly PictureBox _screenshotView;
    private readonly LabelControl _screenshotStatus;
    private readonly SplitContainerControl _rightSplit;   // ← mới: chia trên/dưới trong panel phải

    internal FormWmsHelp(WmsHelpTopic topic, WmsHelpService service)
        : this(topic, service, null)
    {
    }

    internal FormWmsHelp(WmsHelpTopic topic, WmsHelpService service, string warningBanner)
    {
        _service = service;
        Text = "WMS - Hướng dẫn sử dụng";
        StartPosition = FormStartPosition.CenterParent;
        Width = 1100;
        Height = 720;
        MinimizeBox = true;
        MaximizeBox = true;

        var split = new SplitContainerControl
        {
            Dock = DockStyle.Fill,
            Horizontal = true,                                   // trái/phải
            FixedPanel = DevExpress.XtraEditors.SplitFixedPanel.None,
            SplitterPosition = 340
        };

        _topics = new ListBoxControl
        {
            Dock = DockStyle.Fill,
            HorizontalScrollbar = true,
            DisplayMember = nameof(WmsHelpTopic.DisplayTitle)
        };
        _topics.SelectedIndexChanged += Topics_SelectedIndexChanged;
        _search = new DevExpress.XtraEditors.TextEdit { Dock = DockStyle.Top, Height = 34 };
        _search.Properties.NullValuePrompt = "Tìm theo phân hệ hoặc tên nghiệp vụ";
        _search.Properties.NullValuePromptShowForEmptyValue = true;
        _search.EditValueChanged += Search_EditValueChanged;
        var topicPanel = new PanelControl { Dock = DockStyle.Fill, BorderStyle = DevExpress.XtraEditors.Controls.BorderStyles.NoBorder };
        topicPanel.Controls.Add(_topics);
        topicPanel.Controls.Add(_search);
        split.Panel1.Controls.Add(topicPanel);

        var right = new PanelControl
        {
            Dock = DockStyle.Fill,
            BorderStyle = DevExpress.XtraEditors.Controls.BorderStyles.NoBorder
        };

        _title = new LabelControl
        {
            Dock = DockStyle.Top,
            Height = 52,
            Padding = new Padding(12, 10, 12, 6),
            Appearance = { Font = new Font("Segoe UI", 12F, FontStyle.Bold), Options = { UseFont = true } }
        };

        // ── Panel phải, phần dưới tiêu đề: sơ đồ (trên) / chi tiết (dưới), kéo được ──
        _rightSplit = new SplitContainerControl
        {
            Dock = DockStyle.Fill,
            Horizontal = false,                                  // trên/dưới
            FixedPanel = DevExpress.XtraEditors.SplitFixedPanel.None,
            SplitterPosition = 300                                // vị trí splitter ban đầu, kéo lại được
        };

        _diagramGroup = new GroupControl
        {
            Text = "Ảnh giao diện thật",
            Dock = DockStyle.Fill,
            Padding = new Padding(8)
        };
        _screenshotView = new PictureBox { Dock = DockStyle.Fill, SizeMode = PictureBoxSizeMode.Zoom, BackColor = Color.FromArgb(245, 247, 250) };
        _screenshotStatus = new LabelControl
        {
            Dock = DockStyle.Fill,
            AutoSizeMode = LabelAutoSizeMode.None,
            Appearance = { TextOptions = { HAlignment = DevExpress.Utils.HorzAlignment.Center, VAlignment = DevExpress.Utils.VertAlignment.Center, WordWrap = DevExpress.Utils.WordWrap.Wrap } }
        };
        _screenshotView.Controls.Add(_screenshotStatus);
        _diagramGroup.Controls.Add(_screenshotView);
        _rightSplit.Panel1.Controls.Add(_diagramGroup);           // trên = sơ đồ

        _content = new RichTextBox
        {
            Dock = DockStyle.Fill,
            ReadOnly = true,
            BackColor = Color.White,
            Font = new Font("Segoe UI", 10F),
            BorderStyle = BorderStyle.None
        };
        _rightSplit.Panel2.Controls.Add(_content);                // dưới = chi tiết mô tả

        // Tránh kéo splitter làm 1 trong 2 phần biến mất hoàn toàn
        _rightSplit.Panel1.MinSize = 120;
        _rightSplit.Panel2.MinSize = 120;

        right.Controls.Add(_rightSplit);
        if (!string.IsNullOrWhiteSpace(warningBanner))
        {
            var banner = new LabelControl
            {
                Dock = DockStyle.Top,
                AutoSizeMode = LabelAutoSizeMode.None,
                Height = 42,
                Padding = new Padding(12, 8, 12, 6),
                Text = warningBanner,
                Appearance = { BackColor = Color.FromArgb(255, 244, 214), ForeColor = Color.FromArgb(112, 74, 0), Options = { UseBackColor = true, UseForeColor = true } }
            };
            right.Controls.Add(banner);
        }
        right.Controls.Add(_title);
        split.Panel2.Controls.Add(right);
        Controls.Add(split);

        _allTopics = _service.GetAll();
        foreach (WmsHelpTopic item in _allTopics)
            _topics.Items.Add(item);

        SelectTopic(topic);
    }
    private void Topics_SelectedIndexChanged(object sender, EventArgs e)
    {
        WmsHelpTopic topic = FindSelectedTopic();
        if (topic != null)
            Render(topic);
    }

    private void Search_EditValueChanged(object sender, EventArgs e)
    {
        string selectedKey = FindSelectedTopic()?.Key;
        string query = Convert.ToString(_search.EditValue)?.Trim() ?? string.Empty;
        IEnumerable<WmsHelpTopic> matches = _allTopics.Where(item =>
            string.IsNullOrEmpty(query) || item.Title.IndexOf(query, StringComparison.CurrentCultureIgnoreCase) >= 0 ||
            item.Group.IndexOf(query, StringComparison.CurrentCultureIgnoreCase) >= 0 ||
            item.Purpose.IndexOf(query, StringComparison.CurrentCultureIgnoreCase) >= 0);
        _topics.BeginUpdate();
        try
        {
            _topics.Items.Clear();
            foreach (WmsHelpTopic item in matches) _topics.Items.Add(item);
            SelectTopicByKey(selectedKey);
        }
        finally { _topics.EndUpdate(); }
    }

    private void SelectTopic(WmsHelpTopic topic)
    {
        SelectTopicByKey(topic?.Key);
    }

    private void SelectTopicByKey(string key)
    {
        for (int i = 0; i < _topics.Items.Count; i++)
        {
            WmsHelpTopic item = _topics.Items[i] as WmsHelpTopic;
            if (item != null && string.Equals(item.Key, key, StringComparison.OrdinalIgnoreCase))
            {
                _topics.SelectedIndex = i;
                return;
            }
        }
        if (_topics.Items.Count > 0)
            _topics.SelectedIndex = 0;
    }

    private WmsHelpTopic FindSelectedTopic()
    {
        return _topics.SelectedItem as WmsHelpTopic;
    }

    private void Render(WmsHelpTopic topic)
    {
        _title.Text = topic.Title;

        _content.Clear();
        AppendHeading("1. Mục đích", topic.Purpose);
        AppendHeading("2. Điều kiện trước khi thực hiện", topic.Preconditions);
        AppendHeading("3. Các bước thao tác", topic.Steps);
        AppendHeading("4. Điều kiện xác nhận", topic.Confirmation);
        AppendHeading("5. Lỗi thường gặp", topic.CommonErrors);
        AppendHeading("6. Cách xử lý", topic.Troubleshooting);
        _content.SelectionStart = 0;
        _content.SelectionLength = 0;

        RenderScreenshot(topic);
    }

    private void RenderScreenshot(WmsHelpTopic topic)
    {
        Image previous = _screenshotView.Image;
        _screenshotView.Image = null;
        if (previous != null) previous.Dispose();

        if (string.IsNullOrWhiteSpace(topic.ScreenshotFileName))
        {
            _screenshotStatus.Text = "Chưa có ảnh giao diện thật được gắn cho bài này.";
            return;
        }

        string path = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "HelpAssets", topic.ScreenshotFileName);
        if (!File.Exists(path))
        {
            _screenshotStatus.Text = "Chưa có ảnh PNG thật cho bài này: " + topic.ScreenshotFileName + ". Chụp theo HelpKey bằng tools\\capture_help_ui.ps1 -Interactive.";
            return;
        }

        using (Image source = Image.FromFile(path)) _screenshotView.Image = new Bitmap(source);
        _screenshotStatus.Text = string.Empty;
    }

    private void AppendHeading(string heading, string body)
    {
        _content.SelectionFont = new Font("Segoe UI", 10F, FontStyle.Bold);
        _content.AppendText(heading + Environment.NewLine);
        _content.SelectionFont = new Font("Segoe UI", 10F, FontStyle.Regular);
        _content.AppendText(body + Environment.NewLine + Environment.NewLine);
    }

}
