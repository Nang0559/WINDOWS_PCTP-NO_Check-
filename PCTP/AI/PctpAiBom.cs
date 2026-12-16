using PCTP.Infrastructure.Security;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data.SqlClient;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace PCTP.AI
{
    /// <summary>Câu hỏi nội dung BOM: tra IFS snapshot (chỉ đọc), không qua model.</summary>
    internal static class PctpAiBom
    {
        internal sealed class Result
        {
            public string Site, PartNo, Text;   // PartNo != null: mở cây BOM của mã này
        }

        public static bool IsBomQuestion(string question)
        {
            string q = " " + PctpAiGuides.Normalize(question) + " ";
            bool Has(params string[] words) => words.Any(w => q.Contains(" " + w + " "));
            // Hỏi cách thao tác, báo lỗi, thống kê thì để luồng cũ xử lý.
            return Has("bom", "cau truc san pham") &&
                !Has("quy trinh", "cach", "lam sao", "lam the nao", "huong dan", "tao", "loi", "thong ke", "bao nhieu");
        }

        public static Result Find(string question)
        {
            AuthorizationGuard.Demand("MES.BOM_VIEW", "VIEW");
            string site = AppSettingsSiteContext.Default.SiteCode;
            string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");

            const string effective = " h.SiteCode = @site AND h.EffectiveInDate <= @today" +
                " AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate >= @today)";
            using var connection = new SqlConnection(cs);
            connection.Open();

            // 1. Câu hỏi có chứa đúng một mã cha nào không (lấy mã dài nhất).
            var found = new List<string>();
            using (var command = new SqlCommand("SELECT DISTINCT h.PartNo FROM IFS.BomHeader h WHERE" + effective +
                " AND CHARINDEX(h.PartNo, @question) > 0", connection))
            {
                command.Parameters.AddWithValue("@site", site);
                command.Parameters.AddWithValue("@today", DateTime.Today);
                command.Parameters.AddWithValue("@question", question);
                using var reader = command.ExecuteReader();
                while (reader.Read()) found.Add(reader.GetString(0));
            }
            // Mã phải đứng riêng, tránh khớp một đoạn của mã khác.
            string part = found.OrderByDescending(p => p.Length).FirstOrDefault(p => Regex.IsMatch(question,
                @"(?<![\w\-./])" + Regex.Escape(p) + @"(?![\w\-]|[./]\w)", RegexOptions.IgnoreCase));
            if (part != null)
                return new Result { Site = site, PartNo = part, Text = "Đã mở cây BOM của " + part + " (Site " + site + ")." };

            // 2. Không có mã: liệt kê các mã có BOM để người dùng chọn.
            bool assy = (" " + PctpAiGuides.Normalize(question) + " ").Contains(" assy ");
            var text = new StringBuilder();
            int count = 0;
            using (var command = new SqlCommand(
                "SELECT TOP (31) h.PartNo, MAX(ISNULL(pc.Description, ip.Description)) FROM IFS.BomHeader h " +
                "LEFT JOIN IFS.PartCatalog pc ON pc.PartNo = h.PartNo " +
                "LEFT JOIN IFS.InventoryPart ip ON ip.SiteCode = h.SiteCode AND ip.PartNo = h.PartNo WHERE" + effective +
                (assy ? " AND (pc.Description LIKE '%ASSY%' OR ip.Description LIKE '%ASSY%' OR h.PartNo LIKE '%ASSY%')" : "") +
                " GROUP BY h.PartNo ORDER BY h.PartNo", connection))
            {
                command.Parameters.AddWithValue("@site", site);
                command.Parameters.AddWithValue("@today", DateTime.Today);
                using var reader = command.ExecuteReader();
                while (reader.Read())
                    if (++count <= 30) text.AppendLine("- " + reader.GetString(0) + "  " + Convert.ToString(reader.GetValue(1)));
            }
            string label = assy ? " Assy" : "";
            return new Result
            {
                Site = site,
                Text = count == 0
                    ? "Không tìm thấy mã" + label + " nào có BOM hiệu lực ở Site " + site + "."
                    : "Các mã" + label + " có BOM ở Site " + site + (count > 30 ? " (30 mã đầu)" : "") + ":" + Environment.NewLine +
                        text + "Gõ \"BOM <mã>\" để mở cây BOM."
            };
        }
    }
}
