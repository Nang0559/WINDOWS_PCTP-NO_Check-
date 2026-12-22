using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Windows.Forms;

namespace PCTP.Shell.Help
{
    internal sealed class WmsHelpService
    {
        private readonly IDictionary<string, WmsHelpTopic> _topics;

        internal WmsHelpService()
        {
            _topics = WmsHelpCatalog.GetAll()
                .ToDictionary(x => x.Key, StringComparer.OrdinalIgnoreCase);
        }

        internal void Show(Control owner, string topicKey)
        {
            Show(owner, topicKey, null);
        }

        private void Show(Control owner, string topicKey, string warningBanner)
        {
            WmsHelpTopic topic = Get(topicKey);
            FormWmsHelp form = new FormWmsHelp(topic, this, warningBanner);
            if (owner != null)
                form.Show(owner);
            else
                form.Show();
        }

        internal void ShowCurrent(Control owner)
        {
            string key = WmsHelpContext.Resolve(owner);
            string warning = string.Equals(key, "Help.NotMapped", StringComparison.OrdinalIgnoreCase)
                ? "Chưa có hướng dẫn riêng cho màn hình này. Hãy chọn bài gần nhất theo phân hệ ở danh sách bên trái."
                : null;
            Show(owner, key, warning);
        }

        internal WmsHelpTopic Get(string topicKey)
        {
            WmsHelpTopic topic;
            if (!string.IsNullOrWhiteSpace(topicKey) && _topics.TryGetValue(topicKey, out topic))
                return topic;

            Trace.TraceWarning("WMS Help: topic key '{0}' is missing; showing Help.NotMapped.", topicKey ?? "<null>");
            return _topics["Help.NotMapped"];
        }

        internal IList<WmsHelpTopic> GetAll()
        {
            return _topics.Values.Where(x => !string.Equals(x.Key, "Help.NotMapped", StringComparison.OrdinalIgnoreCase))
                .OrderBy(x => x.Group).ThenBy(x => x.Title).ToList();
        }
    }
}
