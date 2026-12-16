using PCTP.Shell.Navigation;
using System.Linq;
using System.Text;

namespace PCTP.AI
{
    /// <summary>
    /// Bản đồ menu cho model, lấy từ ModuleFlowCatalog (cùng nguồn với màn "Sơ đồ chức năng").
    /// Không xác nhận quyền hay cấu hình của người đang dùng.
    /// </summary>
    internal static class AiCapabilityRegistry
    {
        public static string BuildPromptSection()
        {
            var text = new StringBuilder("MENU (theo thứ tự nghiệp vụ; có thể bị ẩn theo quyền):\n");
            foreach (var module in ModuleFlowCatalog.All)
                foreach (var lane in module.Lanes)
                    text.Append("- ").Append(module.Title).Append(" / ").Append(lane.Title).Append(": ")
                        .AppendLine(string.Join(" > ", lane.Stages.Select(x => x.Caption)));
            return text.ToString();
        }
    }
}
