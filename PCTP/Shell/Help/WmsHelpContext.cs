using System;
using System.Diagnostics;
using System.Reflection;
using System.Windows.Forms;

namespace PCTP.Shell.Help
{
    internal static class WmsHelpContext
    {
        internal static string Resolve(Control control)
        {
            for (Control current = control; current != null; current = current.Parent)
            {
                string explicitKey = ReadExplicitKey(current);
                string canonical;
                if (TryCanonical(explicitKey, out canonical)) return canonical;

                string name = current.Name ?? string.Empty;
                string type = current.GetType().Name ?? string.Empty;
                string key = ResolveKnownForm(name, type);
                if (key != null) return key;
            }

            string unresolved = GetDiagnosticContext(control);
            Trace.TraceWarning("WMS Help: no topic route. {0}", unresolved);
            return "Help.NotMapped";
        }

        private static string GetDiagnosticContext(Control control)
        {
            Control form = control == null ? null : (Control)control.FindForm() ?? control;
            string formType = form == null ? "<null>" : form.GetType().FullName;
            string routeKey = ReadNamedValue(form, "RouteKey", "FormKey", "HelpKey");
            string contextId = ReadNamedValue(form, "ContextId");
            return string.Format("FormType={0}; RouteKey={1}; ContextId={2}; showing safe nearest-topic prompt.",
                formType, string.IsNullOrWhiteSpace(routeKey) ? "<empty>" : routeKey,
                string.IsNullOrWhiteSpace(contextId) ? "<empty>" : contextId);
        }

        private static string ReadNamedValue(Control control, params string[] names)
        {
            if (control == null) return null;
            string tag = control.Tag as string;
            if (!string.IsNullOrWhiteSpace(tag))
            {
                foreach (string name in names)
                {
                    string prefix = name + "=";
                    if (tag.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return tag.Substring(prefix.Length).Trim();
                }
            }
            foreach (string name in names)
            {
                try
                {
                    PropertyInfo property = control.GetType().GetProperty(name,
                        BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
                    if (property == null || property.GetIndexParameters().Length != 0) continue;
                    string value = Convert.ToString(property.GetValue(control, null));
                    if (!string.IsNullOrWhiteSpace(value)) return value.Trim();
                }
                catch (Exception ex)
                {
                    Trace.TraceWarning("WMS Help: could not read diagnostic property {0} from {1}: {2}", name, control.GetType().FullName, ex.Message);
                }
            }
            return null;
        }

        private static string ReadExplicitKey(Control control)
        {
            string tag = control.Tag as string;
            if (!string.IsNullOrWhiteSpace(tag))
            {
                const string prefix = "HelpKey=";
                if (tag.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return tag.Substring(prefix.Length).Trim();
                if (tag.StartsWith("FormKey=", StringComparison.OrdinalIgnoreCase)) return tag.Substring(8).Trim();
                if (tag.StartsWith("RouteKey=", StringComparison.OrdinalIgnoreCase)) return tag.Substring(9).Trim();
                if (tag.StartsWith("ContextId=", StringComparison.OrdinalIgnoreCase)) return tag.Substring(10).Trim();
            }

            foreach (string propertyName in new[] { "HelpKey", "FormKey", "RouteKey", "ContextId" })
            {
                try
                {
                    PropertyInfo property = control.GetType().GetProperty(propertyName,
                        BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
                    if (property == null || property.GetIndexParameters().Length != 0) continue;
                    object value = property.GetValue(control, null);
                    string text = Convert.ToString(value);
                    if (!string.IsNullOrWhiteSpace(text)) return text.Trim();
                }
                catch (Exception ex)
                {
                    Trace.TraceWarning("WMS Help: could not read {0} from {1}: {2}", propertyName, control.GetType().FullName, ex.Message);
                }
            }
            return null;
        }

        private static bool TryCanonical(string candidate, out string key)
        {
            key = null;
            if (string.IsNullOrWhiteSpace(candidate)) return false;
            foreach (WmsHelpTopic topic in WmsHelpCatalog.GetAll())
            {
                if (string.Equals(candidate, topic.Key, StringComparison.OrdinalIgnoreCase))
                {
                    key = topic.Key;
                    return true;
                }
            }
            Trace.TraceWarning("WMS Help: explicit key '{0}' does not match a catalog topic; trying form mapping.", candidate);
            return false;
        }

        private static string ResolveKnownForm(string name, string type)
        {
            if (IsAny(name, type, "Main_APP")) return "Dashboard";
            if (IsAny(name, type, "FormMesProductionControlTower")) return "MES.ProductionFlow";
            if (IsAny(name, type, "FormModuleFlow")) return "System.Configuration";
            if (IsAny(name, type, "FormCustomerOrderPart")) return "MES.CORQ";
            if (IsAny(name, type, "FormMesComponentControlTower") || IsAny(name, type, "FormComponentRequestBoard") ||
                IsAny(name, type, "FormComponentDemandReviewDialog") || IsAny(name, type, "FormComponentSupplierReplacement") ||
                IsAny(name, type, "FormYeuCauVaXuatLinhKien") || IsAny(name, type, "FormXuatLinhKienSanXuat") ||
                IsAny(name, type, "FormChungTuKhoLinhKien") || IsAny(name, type, "FormLapChungTuKhoLinhKien") ||
                IsAny(name, type, "FormLotPlanPicking") || IsAny(name, type, "FormGhepLotLinhKien") ||
                IsAny(name, type, "FormDoiSoatTonLinhKien") || IsAny(name, type, "FormTachTemLinhKien") ||
                IsAny(name, type, "FormTruyXuatLinhKien")) return "MES.Components";
            if (IsAny(name, type, "FormUploadKeHoachSanXuat") || IsAny(name, type, "FormProductionPlanWorkflow") ||
                IsAny(name, type, "FormManualBomManagement")) return "MES.Planning";
            if (IsAny(name, type, "FormIfsMapCenter") || IsAny(name, type, "FormFvnPackagingSpec") ||
                IsAny(name, type, "FormProductionLineSetup") || IsAny(name, type, "FormProductionPartTrackingPolicy") ||
                IsAny(name, type, "FormShiftGearSetup") || IsAny(name, type, "FormProductionLinePart") ||
                IsAny(name, type, "FormSiteSetup") || IsAny(name, type, "FormWorkCenterDepartmentLink") ||
                IsAny(name, type, "FormLineCodeCrossRef") || IsAny(name, type, "FormDepartmentCodeCrossRef") ||
                IsAny(name, type, "FormCustomerIfsMap") || IsAny(name, type, "FormSalesPartInventoryVariant") ||
                IsAny(name, type, "FormSalesPartManagement") || IsAny(name, type, "FormWarehouseIfsMap") ||
                IsAny(name, type, "FormWarehouseAreaSetup") || IsAny(name, type, "FormIfsSync")) return "MES.MasterData";
            if (IsAny(name, type, "FormSecurityAdministration") || IsAny(name, type, "DocumentDesignerForm") ||
                IsAny(name, type, "UiDataSourceForm") || IsAny(name, type, "UiMenuDesignerForm") ||
                IsAny(name, type, "FormLotCodeRuleAdmin") || IsAny(name, type, "FormLotNoLayoutAdmin") ||
                IsAny(name, type, "FormUnifiedHistory") || IsAny(name, type, "FormDataLifecycleAdmin") ||
                IsAny(name, type, "FormLabelCenter") || IsAny(name, type, "FormFvnLabelInspector") ||
                IsAny(name, type, "UF_CHANGETIME") || IsAny(name, type, "FrmImageControl") ||
                IsAny(name, type, "ChangePasswordDialog")) return "System.Configuration";
            if (IsAny(name, type, "FormAiAssistant") || IsAny(name, type, "FormAiSettings") ||
                IsAny(name, type, "FormAiDataSettings") || IsAny(name, type, "FormAiKnowledgeAdmin")) return "PCTP.AI";
            if (IsAny(name, type, "FormDieuHanhSanXuat") || IsAny(name, type, "FormProductionWorkflowTimeline") ||
                IsAny(name, type, "FormProductionOutputExecutionPicker")) return "MES.Execution";
            if (IsAny(name, type, "FormMesFgControlTower") || IsAny(name, type, "FormMesFgFlowConsole") ||
                IsAny(name, type, "FormProductionOutputDistribution") || IsAny(name, type, "FormProductionOutputWarehouseReceiving") ||
                IsAny(name, type, "FormHandlingUnitPacking") || IsAny(name, type, "FormProductionOutputSupplement") ||
                IsAny(name, type, "FormProductionOutputDestinationRule") || IsAny(name, type, "TONKHOTP") ||
                IsAny(name, type, "FormDieuChinhTonKhoLot") || IsAny(name, type, "FormChuyenHangNoiBo") ||
                IsAny(name, type, "FormThuHoiHangNoiBo")) return "MES.FinishedGoods";
            if (IsAny(name, type, "FormKhoLinhKien") || IsAny(name, type, "FormComponentPurchaseOrderDetail") ||
                IsAny(name, type, "FormComponentPoShortfall") || IsAny(name, type, "FormComponentPackSpec") ||
                IsAny(name, type, "FormGhepHuLinhKien") || IsAny(name, type, "FormGhepHaiLotHu") ||
                IsAny(name, type, "FormComponentHuLabelReprint") || IsAny(name, type, "FormKiemKeHangVe") ||
                IsAny(name, type, "FormComponentHuLifecycle")) return "WMS.Components";
            if (IsAny(name, type, "FormMesStocktake") || IsAny(name, type, "FormKiemKeHangVeScan") ||
                IsAny(name, type, "FormMesStocktakeFlowConsole") || IsAny(name, type, "FormKiemKeHangVeList")) return "WMS.Stocktake";
            if (IsAny(name, type, "FormWarehouseRackArea") || IsAny(name, type, "FormSlotMesLocation") ||
                IsAny(name, type, "MainStockSV")) return "WMS.Storage";
            if (IsAny(name, type, "FormBaoCaoTraceability") || IsAny(name, type, "FormBaoCaoStockHistory") ||
                IsAny(name, type, "FormBaoCaoQualityHistory") || IsAny(name, type, "FormBaoCao") ||
                IsAny(name, type, "FormHandlingUnitLabelHistory")) return "BaoCao.TraCuu";
            if (IsAny(name, type, "HVN_PGH") || IsAny(name, type, "Edit_DH") || IsAny(name, type, "FRM_CHON_LOT_KHO") ||
                IsAny(name, type, "FormCustomerOrderUploadCenter") || IsAny(name, type, "FormCustomerOrderImportHistory") ||
                IsAny(name, type, "FormDeliveryCustomerPicker") || IsAny(name, type, "FormItemFifoConfig") ||
                IsAny(name, type, "FormTachLotGiaoHang") || IsAny(name, type, "FormGhepLotThuCong") ||
                IsAny(name, type, "FormHuLifecycle") || IsAny(name, type, "FormFgHuLifecycle") ||
                IsAny(name, type, "FormHangChoGiao")) return "GiaoHang.HVN";
            if (IsAny(name, type, "YMVN_PGH") || IsAny(name, type, "GIAOHANGYMN")) return "GiaoHang.YMVN";
            if (IsAny(name, type, "NhapKho")) return "NhapKho.QR";
            if (IsAny(name, type, "HangLoi") || IsAny(name, type, "FormQCXacNhanCuoi") ||
                IsAny(name, type, "FormQCDinhHuong") || IsAny(name, type, "FormInitialQC") ||
                IsAny(name, type, "FormGhiNhanScrap") || IsAny(name, type, "FormReworkProcess") ||
                IsAny(name, type, "FormGiaoBuNG") || IsAny(name, type, "FormNhapLaiHangNG")) return "XuLyHangLoi";
            if (IsAny(name, type, "QR.MachineSwitch") || IsAny(name, type, "FormQuanLyMayDocQR")) return "QR.MachineSwitch";
            return null;
        }

        private static bool IsAny(string name, string type, string token)
        {
            return name.IndexOf(token, StringComparison.OrdinalIgnoreCase) >= 0 ||
                   type.IndexOf(token, StringComparison.OrdinalIgnoreCase) >= 0;
        }
    }
}
