using System;
using System.Data;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Shared stage normalization and totals for the Control Tower grid and KPI cards.</summary>
    public static class ProductionFlowStageSummary
    {
        public sealed class Counts
        {
            public int Plan { get; internal set; }
            public int Components { get; internal set; }
            public int ComponentsFull { get; internal set; }
            public int ComponentsShort { get; internal set; }
            public int ComponentsWithoutDemand { get; internal set; }
            public int Order { get; internal set; }
            public int Production { get; internal set; }
            public int Done { get; internal set; }
        }

        /// <summary>Non-FIRM plans always belong to stage 01 regardless of an older SQL workflow code.</summary>
        public static void Normalize(DataTable dashboard)
        {
            if (dashboard == null || !dashboard.Columns.Contains("PlanStatus") ||
                !dashboard.Columns.Contains("FlowStage")) return;

            foreach (DataRow row in dashboard.Rows)
            {
                string planStatus = Text(row, "PlanStatus");
                if (!string.Equals(planStatus, "FIRM", StringComparison.OrdinalIgnoreCase))
                    row["FlowStage"] = "PLAN";
            }
        }

        /// <summary>Counts the same normalized rows that the stage filter displays.</summary>
        public static Counts Count(DataTable dashboard)
        {
            var counts = new Counts();
            if (dashboard == null || !dashboard.Columns.Contains("FlowStage")) return counts;

            Normalize(dashboard);
            foreach (DataRow row in dashboard.Rows)
            {
                switch (Text(row, "FlowStage"))
                {
                    case "PLAN": counts.Plan++; break;
                    case "COMPONENTS":
                        counts.Components++;
                        if (string.IsNullOrWhiteSpace(Text(row, "DemandStatus")))
                            counts.ComponentsWithoutDemand++;
                        else if (Decimal(row, "OutstandingComponentQty") > 0m)
                            counts.ComponentsShort++;
                        else
                            counts.ComponentsFull++;
                        break;
                    case "ORDER": counts.Order++; break;
                    case "PRODUCTION": counts.Production++; break;
                    case "DONE": counts.Done++; break;
                }
            }
            return counts;
        }

        private static string Text(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column)
                ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private static decimal Decimal(DataRow row, string column)
        {
            decimal value;
            return decimal.TryParse(Text(row, column), out value) ? value : 0m;
        }
    }
}
