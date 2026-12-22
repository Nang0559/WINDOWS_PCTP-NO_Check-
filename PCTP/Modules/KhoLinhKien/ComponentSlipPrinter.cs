using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Windows.Forms;
using DevExpress.XtraReports.UI;
using PCTP.Modules.KhoLinhKien.Reports;

namespace PCTP.Modules.KhoLinhKien
{
    /// <summary>
    /// In 2 phiếu kho Linh kiện bằng XtraReport, mã QR = số chứng từ:
    ///  1) Danh sách phiếu yêu cầu linh kiện (sản xuất in mỗi ngày theo chuyền, gửi kho).
    ///  2) Phiếu xuất linh kiện (thay cho phiếu bàn giao dạng text cũ).
    /// Ngày/số luôn định dạng InvariantCulture ở đây, nên không phụ thuộc Regional Settings của máy.
    /// </summary>
    public static class ComponentSlipPrinter
    {
        private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

        private static string Cs()
        {
            string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            return cs;
        }

        private static string Qty(object v)
        {
            if (v == null || v == DBNull.Value) return string.Empty;
            return Convert.ToDecimal(v, Inv).ToString("#,##0.###", Inv);
        }

        private static string Day(object utc)
        {
            if (utc == null || utc == DBNull.Value) return string.Empty;
            DateTime d = Convert.ToDateTime(utc, Inv);
            return DateTime.SpecifyKind(d, DateTimeKind.Utc).ToLocalTime().ToString("dd/MM/yyyy", Inv);
        }

        private static string Str(object v) { return v == null || v == DBNull.Value ? string.Empty : Convert.ToString(v, Inv).Trim(); }

        // ───────────────────────── 1) Danh sách phiếu yêu cầu ─────────────────────────

        public static void PrintDailyRequestList(IWin32Window owner, string site, DateTime fromDay, DateTime toDay, string productionLineCode, string printedBy)
        {
            try
            {
                if (toDay < fromDay) throw new InvalidOperationException("Đến ngày phải lớn hơn hoặc bằng Từ ngày.");
                DataTable data = PrepareRequestList(site, fromDay, toDay, productionLineCode);
                if (data.Rows.Count == 0)
                    throw new InvalidOperationException("Không có phiếu yêu cầu linh kiện nào trong khoảng ngày đã chọn.");
                string head = "Site " + site + "   |   Ngày yêu cầu: " + fromDay.ToString("dd/MM/yyyy", Inv) +
                              (toDay.Date == fromDay.Date ? string.Empty : " - " + toDay.ToString("dd/MM/yyyy", Inv)) +
                              (string.IsNullOrWhiteSpace(productionLineCode) ? "   |   Tất cả chuyền" : "   |   Chuyền " + productionLineCode.Trim());
                using (var report = new ComponentRequestDailyListReport(data, head, printedBy ?? string.Empty))
                    new ReportPrintTool(report).ShowPreviewDialog();
            }
            catch (Exception ex)
            {
                MessageBox.Show(owner, ex.Message, "In danh sách phiếu yêu cầu linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        public static DataTable PrepareRequestList(string site, DateTime fromDay, DateTime toDay, string productionLineCode)
        {
            // Mốc ngày theo giờ máy → UTC (cột RequestedAtUtc lưu UTC)
            DateTime fromUtc = DateTime.SpecifyKind(fromDay.Date, DateTimeKind.Local).ToUniversalTime();
            DateTime toUtc = DateTime.SpecifyKind(toDay.Date.AddDays(1), DateTimeKind.Local).ToUniversalTime();
            const string sql = @"
SELECT r.RequestNo, r.NeededAtUtc, pl.ProductionLineCode, pl.ProductPartNo, ip.Description AS ProductDescription, pl.PlannedQty,
       ISNULL(map.DepartmentCode, pl.ProductionLineCode) AS DepartmentCode, rcv.LastIssuedAtUtc, pp.ModelCode
FROM MES.FVN_ComponentRequest r
JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId = r.ProductionPlanLineId
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = pl.SiteCode AND ip.PartNo = pl.ProductPartNo
LEFT JOIN MES.FVN_ProductionLotCodeMap map ON map.SiteCode = pl.SiteCode AND map.PlanProductionLineCode = pl.ProductionLineCode AND map.IsActive = 1
LEFT JOIN dbo.FVN_PartOperationalProfile pp ON pp.SiteCode = pl.SiteCode AND pp.PartNo = pl.ProductPartNo
OUTER APPLY (SELECT MAX(i.IssuedAtUtc) AS LastIssuedAtUtc FROM MES.FVN_ComponentIssue i
             WHERE i.ComponentDemandId = r.ComponentDemandId AND i.Status = 'POSTED') rcv
WHERE r.SiteCode = @SiteCode AND r.Status <> 'CANCELLED'
  AND r.RequestedAtUtc >= @FromUtc AND r.RequestedAtUtc < @ToUtc
  AND (@Line IS NULL OR pl.ProductionLineCode = @Line)
ORDER BY pl.ProductionLineCode, r.RequestedAtUtc, r.ComponentRequestId;";
            var raw = new DataTable();
            using (var cn = new SqlConnection(Cs()))
            using (var cmd = new SqlCommand(sql, cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = (site ?? string.Empty).Trim();
                cmd.Parameters.Add("@FromUtc", SqlDbType.DateTime2).Value = fromUtc;
                cmd.Parameters.Add("@ToUtc", SqlDbType.DateTime2).Value = toUtc;
                cmd.Parameters.Add("@Line", SqlDbType.NVarChar, 30).Value =
                    string.IsNullOrWhiteSpace(productionLineCode) ? (object)DBNull.Value : productionLineCode.Trim();
                using (var da = new SqlDataAdapter(cmd)) da.Fill(raw);
            }

            var t = new DataTable("RequestList");
            foreach (string c in new[] { "Seq", "DepartmentCode", "ProductionLineCode", "ModelCode", "RequestNo", "ProductPartNo",
                                         "ProductDescription", "NeededDate", "PlannedQtyText", "ReceivedDate" })
                t.Columns.Add(c, typeof(string));
            string lastLine = null; int seq = 0;
            foreach (DataRow r in raw.Rows)
            {
                string line = Str(r["ProductionLineCode"]);
                if (!string.Equals(line, lastLine, StringComparison.Ordinal)) { seq = 0; lastLine = line; }   // STT chạy lại theo chuyền
                seq++;
                t.Rows.Add(seq.ToString(Inv), Str(r["DepartmentCode"]), line, Str(r["ModelCode"]),
                    Str(r["RequestNo"]), Str(r["ProductPartNo"]), Str(r["ProductDescription"]),
                    Day(r["NeededAtUtc"]), Qty(r["PlannedQty"]), Day(r["LastIssuedAtUtc"]));
            }
            return t;
        }

        // ───────────────────────── 2) Phiếu xuất linh kiện ─────────────────────────

        public static void PrintIssueSlip(IWin32Window owner, string site, string issueNo)
        {
            try
            {
                issueNo = (issueNo ?? string.Empty).Trim();
                if (issueNo.Length == 0) throw new InvalidOperationException("Chưa có số phiếu xuất để in.");
                DataTable raw = LoadIssueRaw(site, issueNo);
                if (raw.Rows.Count == 0)
                    throw new InvalidOperationException("Phiếu chưa có dòng bàn giao đã ghi sổ để in.");
                ComponentIssueSlipHeader h;
                DataTable rows = PrepareIssueRows(raw, out h);
                using (var report = new ComponentIssueSlipReport(rows, h))
                    new ReportPrintTool(report).ShowPreviewDialog();
            }
            catch (Exception ex)
            {
                MessageBox.Show(owner, ex.Message, "In phiếu xuất linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private static DataTable LoadIssueRaw(string site, string issueNo)
        {
            const string sql = @"
SELECT i.IssueNo, i.IssuedAtUtc, i.IssuedBy, pl.ProductPartNo, pip.Description AS ProductDescription, pl.PlannedQty,
       pl.ProductionLineCode, sh.ShiftName, ISNULL(map.DepartmentCode, pl.ProductionLineCode) AS DepartmentCode,
       STUFF((SELECT N', ' + r.RequestNo FROM MES.FVN_ComponentRequest r
              WHERE r.ComponentDemandId = i.ComponentDemandId AND r.Status <> 'CANCELLED'
              ORDER BY r.ComponentRequestId FOR XML PATH(N''), TYPE).value(N'.', N'nvarchar(max)'), 1, 2, N'') AS RequestNos,
       rq.RequestedBy, rq.NeededAtUtc,
       il.ComponentIssueLineId, il.PartNo, cip.Description AS ComponentDescription,
       dl.RequiredQty, dl.NetRequiredQty, lot.LotNo, q.LotQty, pp.ModelCode,
       ISNULL(sup.SupplierName, ISNULL(NULLIF(lot.SupplierCode, N''), ps.SupplierCode)) AS SupplierName
FROM MES.FVN_ComponentIssue i
JOIN MES.FVN_ComponentDemandHeader h ON h.ComponentDemandId = i.ComponentDemandId
JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId = h.ProductionPlanLineId
JOIN MES.FVN_ComponentIssueLine il ON il.ComponentIssueId = i.ComponentIssueId
JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandLineId = il.ComponentDemandLineId
JOIN MES.FVN_MaterialLot lot ON lot.MaterialLotId = il.MaterialLotId
CROSS APPLY (SELECT SUM(ev.Quantity) AS LotQty FROM MES.FVN_HandlingUnitMaterialEvent ev
             WHERE ev.ComponentIssueLineId = il.ComponentIssueLineId AND ev.EventType = 'ISSUE_TO_WIP') q
LEFT JOIN IFS.FVN_InventoryPart pip ON pip.SiteCode = pl.SiteCode AND pip.PartNo = pl.ProductPartNo
LEFT JOIN IFS.FVN_InventoryPart cip ON cip.SiteCode = i.SiteCode AND cip.PartNo = il.PartNo
LEFT JOIN MES.FVN_ProductionShift sh ON sh.SiteCode = pl.SiteCode AND sh.ShiftCode = pl.ShiftCode
LEFT JOIN dbo.FVN_PartOperationalProfile pp ON pp.SiteCode = pl.SiteCode AND pp.PartNo = pl.ProductPartNo
-- Nhà cung cấp: ưu tiên NCC của chính LOT đã xuất; thiếu thì lấy quy cách đóng gói đang dùng của mã. Tên lấy từ IFS.FVN_Supplier (đã đồng bộ IFS).
OUTER APPLY (SELECT TOP (1) s.SupplierCode FROM MES.FVN_PackagingSpec s
             WHERE s.SiteCode = i.SiteCode AND s.PartNo = il.PartNo AND s.LabelCategory='COMPONENT'
               AND s.IsActive = 1 AND NULLIF(s.SupplierCode, N'') IS NOT NULL
               AND s.EffectiveFromUtc<=SYSUTCDATETIME()
               AND (s.EffectiveToUtc IS NULL OR s.EffectiveToUtc>SYSUTCDATETIME())
             ORDER BY s.EffectiveFromUtc DESC,s.PackagingSpecId DESC) ps
LEFT JOIN IFS.FVN_Supplier sup ON sup.SupplierCode = ISNULL(NULLIF(lot.SupplierCode, N''), ps.SupplierCode)
LEFT JOIN MES.FVN_ProductionLotCodeMap map ON map.SiteCode = pl.SiteCode AND map.PlanProductionLineCode = pl.ProductionLineCode AND map.IsActive = 1
OUTER APPLY (SELECT TOP (1) r.RequestedBy, r.NeededAtUtc FROM MES.FVN_ComponentRequest r
             WHERE r.ComponentDemandId = i.ComponentDemandId AND r.Status <> 'CANCELLED' ORDER BY r.ComponentRequestId) rq
WHERE i.SiteCode = @SiteCode AND i.IssueNo = @IssueNo AND i.Status = 'POSTED' AND q.LotQty IS NOT NULL
ORDER BY il.PartNo, lot.LotNo, il.ComponentIssueLineId;";
            var dt = new DataTable();
            using (var cn = new SqlConnection(Cs()))
            using (var cmd = new SqlCommand(sql, cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = (site ?? string.Empty).Trim();
                cmd.Parameters.Add("@IssueNo", SqlDbType.NVarChar, 80).Value = issueNo;
                using (var da = new SqlDataAdapter(cmd)) da.Fill(dt);
            }
            return dt;
        }

        public static DataTable PrepareIssueRows(DataTable raw, out ComponentIssueSlipHeader header)
        {
            DataRow f = raw.Rows[0];
            header = new ComponentIssueSlipHeader
            {
                IssueNo = Str(f["IssueNo"]),
                RequestNos = Str(f["RequestNos"]),
                Model = Str(f["ModelCode"]),
                ProductPartNo = Str(f["ProductPartNo"]),
                ProductName = Str(f["ProductDescription"]),
                Quantity = Qty(f["PlannedQty"]),
                Department = Str(f["DepartmentCode"]),
                Requester = Str(f["RequestedBy"]),
                IssuedDate = Day(f["IssuedAtUtc"]),
                NeededDate = Day(f["NeededAtUtc"]),
                Shift = Str(f["ShiftName"]),
                IssuedBy = Str(f["IssuedBy"])
            };
            decimal planned = f["PlannedQty"] == DBNull.Value ? 0m : Convert.ToDecimal(f["PlannedQty"], Inv);

            var t = new DataTable("IssueRows");
            foreach (string c in new[] { "ComponentPartNo", "ComponentName", "Supplier", "Factor", "RequiredQtyText", "TotalQtyText",
                                         "Seq", "LotNo", "LotQtyText", "Note" })
                t.Columns.Add(c, typeof(string));
            var suppliers = new System.Collections.Generic.Dictionary<string, System.Collections.Generic.List<string>>(StringComparer.Ordinal);
            foreach (DataRow r in raw.Rows)
            {
                string pn = Str(r["PartNo"]), sn = Str(r["SupplierName"]);
                System.Collections.Generic.List<string> list;
                if (!suppliers.TryGetValue(pn, out list)) { list = new System.Collections.Generic.List<string>(); suppliers[pn] = list; }
                if (sn.Length > 0 && !list.Contains(sn)) list.Add(sn);
            }
            string lastPart = null; int seq = 0;
            foreach (DataRow r in raw.Rows)
            {
                string part = Str(r["PartNo"]);
                bool first = !string.Equals(part, lastPart, StringComparison.Ordinal);
                if (first) { seq = 0; lastPart = part; }
                seq++;
                decimal req = Convert.ToDecimal(r["RequiredQty"], Inv);
                string factor = planned > 0 ? Math.Round(req / planned, 4).ToString("0.####", Inv) : string.Empty;
                t.Rows.Add(first ? part : string.Empty, first ? Str(r["ComponentDescription"]) : string.Empty,
                    first ? string.Join("; ", suppliers[part]) : string.Empty, first ? factor : string.Empty,
                    first ? Qty(r["RequiredQty"]) : string.Empty, first ? Qty(r["NetRequiredQty"]) : string.Empty,
                    seq.ToString(Inv), Str(r["LotNo"]), Qty(r["LotQty"]), string.Empty);
            }
            return t;
        }
        // ───────────────────────── 3) Chứng từ kho linh kiện (NO_TRACK / cấp bổ sung / trả thừa) ─────────────────────────

        /// <summary>
        /// In chứng từ kho Linh kiện theo cùng mẫu Phiếu xuất linh kiện (QR = số chứng từ).
        /// ds = kết quả MES.usp_FVN_WhVoucher_GetPrint: [0] đầu chứng từ, [1] dòng linh kiện, [2] các thùng đã ghi nhận.
        /// </summary>
        public static void PrintWarehouseVoucher(IWin32Window owner, DataSet ds, string title)
        {
            if (ds == null || ds.Tables.Count < 3 || ds.Tables[0].Rows.Count == 0)
                throw new InvalidOperationException("Không nhận đủ dữ liệu in chứng từ.");
            ComponentIssueSlipHeader h;
            DataTable rows = PrepareVoucherRows(ds.Tables[0], ds.Tables[1], ds.Tables[2], title, out h);
            using (var report = new ComponentIssueSlipReport(rows, h))
                new ReportPrintTool(report).ShowPreviewDialog();
        }

        private static DataRow TryRow(string sql, string site, string a, string b)
        {
            try
            {
                var dt = new DataTable();
                using (var cn = new SqlConnection(Cs()))
                using (var cmd = new SqlCommand(sql, cn))
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site ?? string.Empty;
                    cmd.Parameters.Add("@A", SqlDbType.NVarChar, 100).Value = a ?? string.Empty;
                    cmd.Parameters.Add("@B", SqlDbType.NVarChar, 120).Value = b ?? string.Empty;
                    using (var da = new SqlDataAdapter(cmd)) da.Fill(dt);
                }
                return dt.Rows.Count > 0 ? dt.Rows[0] : null;
            }
            catch { return null; }   // thiếu thông tin phụ (NCC/Model) không được làm hỏng việc in chứng từ
        }

        public static DataTable PrepareVoucherRows(DataTable header, DataTable lines, DataTable postings, string title, out ComponentIssueSlipHeader h)
        {
            DataRow hd = header.Rows[0];
            string site = Str(hd["SiteCode"]), product = Str(hd["ProductPartNo"]), lineCode = Str(hd["ProductionLineCode"]);
            string voucherNo = Str(hd["VoucherNo"]), receiver = Str(hd["ReceiverName"]);

            string productName = string.Empty, model = string.Empty, dept = string.Empty;
            if (product.Length > 0)
            {
                DataRow p = TryRow(@"SELECT ip.Description AS Name, pp.ModelCode AS Model FROM IFS.FVN_InventoryPart ip
LEFT JOIN dbo.FVN_PartOperationalProfile pp ON pp.SiteCode = ip.SiteCode AND pp.PartNo = ip.PartNo
WHERE ip.SiteCode = @SiteCode AND ip.PartNo = @A", site, product, null);
                if (p != null) { productName = Str(p["Name"]); model = Str(p["Model"]); }
            }
            if (lineCode.Length > 0)
            {
                DataRow d = TryRow(@"SELECT TOP (1) DepartmentCode FROM MES.FVN_ProductionLotCodeMap
WHERE SiteCode = @SiteCode AND PlanProductionLineCode = @A AND IsActive = 1", site, lineCode, null);
                dept = d != null ? Str(d["DepartmentCode"]) : lineCode;
            }

            string planText = Str(hd["PlanNo"]);
            if (lineCode.Length > 0) planText = (planText.Length > 0 ? planText + " / " : string.Empty) + "Chuyền " + lineCode;
            h = new ComponentIssueSlipHeader
            {
                Title = string.IsNullOrWhiteSpace(title) ? "CHỨNG TỪ KHO LINH KIỆN" : title,
                IssueNo = voucherNo,
                Model = model,
                ProductPartNo = product,
                ProductName = productName,
                Quantity = string.Empty,
                Department = dept,
                IssuedBy = Str(hd["CreatedBy"]),
                IssuedDate = Day(hd.Table.Columns.Contains("LastPostedAtUtc") && hd["LastPostedAtUtc"] != DBNull.Value ? hd["LastPostedAtUtc"] : hd["CreatedAtUtc"]),
                NeededDate = Day(hd["CreatedAtUtc"]),
                Shift = string.Empty,
                RightLabels = new[] { "Số chứng từ:", "Lý do:", "Người nhận:", planText.Length > 0 ? "Kế hoạch / Chuyền:" : "Ghi chú:" },
                RightValues = new[] { voucherNo, Str(hd["Reason"]), receiver, planText.Length > 0 ? planText : Str(hd["Note"]) },
                SignTitles = new[] { "Người lập", "Thủ kho (đã xuất / nhận)", "Người nhận", "Trưởng kho duyệt" },
                SignDepts = new[] { "Kho Linh kiện", "Kho Linh kiện", string.IsNullOrEmpty(dept) ? "Sản xuất" : dept, "Kho Linh kiện" }
            };

            var supplierCache = new System.Collections.Generic.Dictionary<string, string>(StringComparer.Ordinal);
            Func<string, string, string> supplierOf = (part, lot) =>
            {
                string key = part + "\u0001" + lot, v;
                if (supplierCache.TryGetValue(key, out v)) return v;
                DataRow r = TryRow(@"SELECT TOP (1) ISNULL(sup.SupplierName, ISNULL(NULLIF(lot.SupplierCode, N''), ps.SupplierCode)) AS SupplierName
FROM MES.FVN_MaterialLot lot
OUTER APPLY (SELECT TOP (1) s.SupplierCode FROM MES.FVN_PackagingSpec s
             WHERE s.SiteCode = lot.SiteCode AND s.PartNo = lot.PartNo AND s.LabelCategory='COMPONENT'
               AND s.IsActive = 1 AND NULLIF(s.SupplierCode, N'') IS NOT NULL
               AND s.EffectiveFromUtc<=SYSUTCDATETIME()
               AND (s.EffectiveToUtc IS NULL OR s.EffectiveToUtc>SYSUTCDATETIME())
             ORDER BY s.EffectiveFromUtc DESC,s.PackagingSpecId DESC) ps
LEFT JOIN IFS.FVN_Supplier sup ON sup.SupplierCode = ISNULL(NULLIF(lot.SupplierCode, N''), ps.SupplierCode)
WHERE lot.SiteCode = @SiteCode AND lot.PartNo = @A AND lot.LotNo = @B", site, part, lot);
                v = r != null ? Str(r["SupplierName"]) : string.Empty;
                supplierCache[key] = v;
                return v;
            };

            var t = new DataTable("VoucherRows");
            foreach (string c in new[] { "ComponentPartNo", "ComponentName", "Supplier", "Factor", "RequiredQtyText", "TotalQtyText",
                                         "Seq", "LotNo", "LotQtyText", "Note" })
                t.Columns.Add(c, typeof(string));

            // Gom theo mã linh kiện: dòng trên chứng từ trước, rồi các mã chỉ có thùng ghi nhận (nếu có)
            var order = new System.Collections.Generic.List<string>();
            var lineByPart = new System.Collections.Generic.Dictionary<string, DataRow>(StringComparer.Ordinal);
            foreach (DataRow l in lines.Rows)
            {
                string pn = Str(l["PartNo"]);
                if (!lineByPart.ContainsKey(pn)) { lineByPart[pn] = l; order.Add(pn); }
            }
            foreach (DataRow pr in postings.Rows)
            {
                string pn = Str(pr["PartNo"]);
                if (!order.Contains(pn)) order.Add(pn);
            }
            foreach (string pn in order)
            {
                DataRow line; lineByPart.TryGetValue(pn, out line);
                var lots = new System.Collections.Generic.List<DataRow>();
                foreach (DataRow pr in postings.Rows) if (string.Equals(Str(pr["PartNo"]), pn, StringComparison.Ordinal)) lots.Add(pr);

                var names = new System.Collections.Generic.List<string>();
                foreach (DataRow pr in lots)
                {
                    string sn = supplierOf(pn, Str(pr["LotNo"]));
                    if (sn.Length > 0 && !names.Contains(sn)) names.Add(sn);
                }
                string note = string.Empty;
                if (line != null)
                {
                    string sn = Str(line["ShortageNote"]);
                    bool enough = Str(line["Completeness"]) == "DU";
                    note = enough ? sn : ("Giao bù: " + sn).Trim();
                }
                int n = Math.Max(1, lots.Count);
                for (int i = 0; i < n; i++)
                {
                    bool first = i == 0;
                    DataRow pr = i < lots.Count ? lots[i] : null;
                    t.Rows.Add(first ? pn : string.Empty,
                        first ? (line != null ? Str(line["PartDescription"]) : string.Empty) : string.Empty,
                        first ? string.Join("; ", names) : string.Empty,
                        string.Empty,
                        first && line != null ? Qty(line["PlannedQty"]) : string.Empty,
                        first && line != null ? Qty(line["PostedQty"]) : string.Empty,
                        pr != null ? (i + 1).ToString(Inv) : string.Empty,
                        pr != null ? Str(pr["LotNo"]) : string.Empty,
                        pr != null ? Qty(pr["Quantity"]) : string.Empty,
                        first ? note : string.Empty);
                }
            }
            return t;
        }
    }
}
