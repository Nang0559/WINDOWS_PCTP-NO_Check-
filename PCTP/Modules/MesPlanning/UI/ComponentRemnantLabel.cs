using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Labels;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Tem lẻ cho thùng linh kiện dùng dở ở 30-WIP: cùng HU, đổi LabelId/QR theo số còn lại (migration 447).
    /// In, in tiếp và in lại đi qua ComponentTemLabelPrinter như tem thùng linh kiện khác.
    /// </summary>
    internal static class ComponentRemnantLabel
    {
        private const string Title = "Tem lẻ linh kiện";

        /// <summary>Gọi sau khi tiêu hao ĐÃ ghi sổ. Lỗi ở đây không được làm người dùng tưởng tiêu hao thất bại.</summary>
        public static void AfterConsume(IWin32Window owner, IEnumerable<DataTable> consumeResults, long productionLotId)
        {
            try
            {
                var ids = new List<long>();
                foreach (DataTable result in consumeResults)
                {
                    if (result == null || result.Rows.Count == 0 ||
                        !result.Columns.Contains("HandlingUnitId") || !result.Columns.Contains("WipRemainingQty")) continue;
                    DataRow row = result.Rows[0];
                    if (Convert.ToDecimal(row["WipRemainingQty"], CultureInfo.InvariantCulture) <= 0m) continue; // dùng hết: không sinh tem
                    ids.Add(Convert.ToInt64(row["HandlingUnitId"], CultureInfo.InvariantCulture));
                }
                EnsureAndPrint(owner, ids.Distinct().ToList(), productionLotId);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(owner,
                    "Tiêu hao ĐÃ ghi nhận (không quét lại để ghi lần nữa).\nChưa in được tem lẻ: " + ex.Message +
                    "\nDùng nút TEM LẺ / IN LẠI để in.",
                    Title, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        public static void AfterConsume(IWin32Window owner, DataTable consumeResult, long productionLotId)
        {
            AfterConsume(owner, new[] { consumeResult }, productionLotId);
        }

        /// <summary>Sinh tem lẻ cho từng thùng rồi in gộp một lượt. Thùng lỗi không chặn các thùng còn lại.</summary>
        public static void EnsureAndPrint(IWin32Window owner, IList<long> handlingUnitIds, long productionLotId)
        {
            DataTable batch = null;
            var errors = new List<string>();
            foreach (long id in handlingUnitIds)
            {
                try
                {
                    DataTable one = Ensure(id, productionLotId);
                    if (one == null) continue;
                    if (batch == null) batch = one.Clone();
                    foreach (DataRow row in one.Rows) batch.ImportRow(row);
                }
                catch (Exception ex) { errors.Add("HU " + id + ": " + ex.Message); }
            }
            if (batch != null && !ComponentTemLabelPrinter.PrintCartonBatch(owner, batch, Title))
                errors.Add("Tem lẻ chưa in xong. Dùng nút TEM LẺ / IN LẠI trước khi cất thùng.");
            if (errors.Count > 0)
                XtraMessageBox.Show(owner, string.Join(Environment.NewLine, errors.ToArray()), Title,
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }

        /// <summary>Dán lại tem (447) nếu cần và trả dữ liệu tem để in; null nếu thùng không cần tem lẻ.</summary>
        private static DataTable Ensure(long handlingUnitId, long productionLotId)
        {
            DataTable plan = Query("MES.usp_FVN_HandlingUnit_Relabel_Plan", cmd =>
                cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt).Value = handlingUnitId);
            if (plan.Rows.Count != 1 || !Convert.ToBoolean(plan.Rows[0]["Needed"])) return null;
            DataRow p = plan.Rows[0];
            string site = Convert.ToString(p["SiteCode"]);
            string qr = Convert.ToString(p["CurrentQr"]);

            if (!Convert.ToBoolean(p["AlreadyDone"]))
            {
                string actor = AuthorizationGuard.ActorCode;
                decimal remaining = Convert.ToDecimal(p["RemainingQty"], CultureInfo.InvariantCulture);
                string lotNo = Convert.ToString(p["LotNo"]);
                string uom = Convert.ToString(p["Uom"]);
                string key = "RELABEL:" + handlingUnitId.ToString(CultureInfo.InvariantCulture) + ":" +
                    Convert.ToString(p["CurrentLabelId"]) + ":" + remaining.ToString("0.######", CultureInfo.InvariantCulture);
                FvnIssuedLabel label = FvnLabelIssuer.Issue(new SqlLabelIdAllocator(), site,
                    FvnLabelCodec.CategoryComponent, FvnLabelCodec.TypeCarton, Convert.ToString(p["PartNo"]),
                    new[] { new FvnLabelContent(lotNo, remaining, uom) }, key, actor,
                    preferCompact: true); // tem lẻ ra FVN3C| (không dùng tham chiếu vì SQL đối chiếu nội dung QR)

                Query("MES.usp_FVN_HandlingUnit_Relabel_Apply", cmd =>
                {
                    cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt).Value = handlingUnitId;
                    cmd.Parameters.Add("@ExpectedOldQr", SqlDbType.NVarChar, FvnLabelCodec.MaxQrLength).Value = qr;
                    cmd.Parameters.Add("@NewLabelId", SqlDbType.VarChar, 36).Value = label.Snapshot.LabelId;
                    cmd.Parameters.Add("@NewQr", SqlDbType.NVarChar, FvnLabelCodec.MaxQrLength).Value = label.QrText;
                    var quantity = cmd.Parameters.Add("@ExpectedQty", SqlDbType.Decimal);
                    quantity.Precision = 19;
                    quantity.Scale = 6;
                    quantity.Value = remaining;
                    cmd.Parameters.Add("@Uom", SqlDbType.NVarChar, 20).Value = uom;
                    cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                    cmd.Parameters.Add("@LabelTemplateCode", SqlDbType.NVarChar, 80).Value = FvnLabelCatalog.CartonCode;
                    cmd.Parameters.Add("@LabelTemplateVersion", SqlDbType.NVarChar, 40).Value =
                        LabelLayoutStore.GetVersion(FvnLabelCatalog.CartonCode);
                    cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = actor;
                });
                qr = label.QrText;
            }

            DataTable labels = ComponentTemLabelPrinter.CollapseToOneRowPerHu(
                new ComponentDemandRepository().GetHandlingUnitLabels(site, qr));
            if (labels == null || labels.Rows.Count != 1)
                throw new InvalidOperationException("Không đọc được dữ liệu tem lẻ của thùng.");
            return labels;
        }

        /// <summary>Danh sách thùng dùng dở của LOT: chọn để in / in lại mà không cần quét tem.</summary>
        public static void ShowList(IWin32Window owner, long productionLotId)
        {
            using (var form = new XtraForm { Text = Title, Width = 820, Height = 420, StartPosition = FormStartPosition.CenterParent })
            {
                var grid = new GridControl { Dock = DockStyle.Fill };
                var view = FvnGridLocalizer.Attach(new GridView());
                grid.MainView = view;
                grid.ViewCollection.Add(view);
                view.OptionsBehavior.Editable = false;
                view.OptionsView.ShowGroupPanel = false;
                Action reload = () =>
                {
                    grid.DataSource = Query("MES.usp_FVN_HandlingUnit_Relabel_List", cmd =>
                        cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId);
                    view.PopulateColumns();
                    if (view.Columns["HandlingUnitId"] != null) view.Columns["HandlingUnitId"].Visible = false;
                    view.BestFitColumns();
                };
                var print = new SimpleButton { Text = "IN / IN LẠI TEM LẺ", Dock = DockStyle.Bottom, Height = 36 };
                print.Click += (s, e) =>
                {
                    try
                    {
                        DataRow row = view.GetFocusedDataRow();
                        if (row == null) return;
                        EnsureAndPrint(form, new[] { Convert.ToInt64(row["HandlingUnitId"]) }, productionLotId);
                        reload();
                    }
                    catch (Exception ex)
                    {
                        XtraMessageBox.Show(form, ex.Message, Title, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    }
                };
                var printAll = new SimpleButton { Text = "IN TẤT CẢ TEM CHỜ IN", Dock = DockStyle.Bottom, Height = 36 };
                printAll.Click += (s, e) =>
                {
                    try
                    {
                        var table = grid.DataSource as DataTable;
                        if (table == null) return;
                        List<long> ids = table.Rows.Cast<DataRow>()
                            .Where(x => !string.Equals(Convert.ToString(x["LabelState"]), "PRINTED", StringComparison.OrdinalIgnoreCase))
                            .Select(x => Convert.ToInt64(x["HandlingUnitId"])).ToList();
                        if (ids.Count == 0) { XtraMessageBox.Show(form, "Không còn tem lẻ chờ in.", Title); return; }
                        EnsureAndPrint(form, ids, productionLotId);
                        reload();
                    }
                    catch (Exception ex)
                    {
                        XtraMessageBox.Show(form, ex.Message, Title, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    }
                };
                form.Controls.Add(grid);
                form.Controls.Add(print);
                form.Controls.Add(printAll);
                form.Shown += (s, e) =>
                {
                    try { reload(); }
                    catch (Exception ex) { XtraMessageBox.Show(form, ex.Message, Title, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
                };
                form.ShowDialog(owner);
            }
        }

        private static DataTable Query(string procedure, Action<SqlCommand> bind)
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 90 })
            {
                bind(cmd);
                var set = new DataSet();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(set);
                // Apply gọi lồng usp_FVN_LabelPrint_Request nên kết quả cần lấy là bảng cuối.
                return set.Tables.Count == 0 ? new DataTable() : set.Tables[set.Tables.Count - 1];
            }
        }
    }
}
