using System;
using PCTP.Framework.Documents;

namespace PCTP.Framework.UiLayout
{
    /// <summary>
    /// Composition root of the UI Layout framework (Bravo-style "Khai báo cơ sở dữ liệu / Khai báo layout").
    /// The shell asks this class for services; nothing here grants access: every call is re-checked by RBAC in C#
    /// and again inside SQL (usp_FVN_UiScreen_* / usp_FVN_UiDataSource_*).
    /// </summary>
    public static partial class UiLayoutModule
    {
        /// <summary>Designer service: VIEW to open, EDIT to save a layout, APPROVE to declare data sources / create screens.</summary>
        public static UiLayoutDesignerService CreateDesigner()
        {
            return new UiLayoutDesignerService(new SqlUiLayoutStore(), new SessionDocumentDesignerAuthorizer());
        }

        /// <summary>Menu profile designer (Bravo "Tùy chọn các mục trình đơn"): VIEW to open, EDIT to save.</summary>
        public static UiMenuDesignerService CreateMenuDesigner()
        {
            return new UiMenuDesignerService(new SqlUiMenuStore(), new SessionDocumentDesignerAuthorizer());
        }

        /// <summary>Reads the menu profile that applies to the signed-in user (empty = standard shell menu).</summary>
        public static IUiMenuStore CreateMenuStore()
        {
            return new SqlUiMenuStore();
        }

        /// <summary>Approved screens the signed-in user may open (drives the dynamic shell menu and "open by code").</summary>
        public static UiScreenCatalog CreateCatalog()
        {
            return new UiScreenCatalog(new SqlUiLayoutStore(), () => new SessionDocumentDesignerAuthorizer().ActorUserId);
        }

        /// <summary>Read-only runtime that draws a screen from its approved layout.</summary>
        public static UiScreenRuntime CreateRuntime()
        {
            return UiScreenRuntime.CreateDefault();
        }

        /// <summary>Runtime form for <paramref name="screenCode"/>, wired with the designer so right-click declaration works.</summary>
        public static UiScreenRuntimeForm CreateScreenForm(string screenCode, string siteCode)
        {
            return CreateScreenForm(screenCode, siteCode, null);
        }

        /// <summary>Same, with extra toolbar actions supplied by the owning module (for example the PO Excel upload).</summary>
        public static UiScreenRuntimeForm CreateScreenForm(string screenCode, string siteCode,
            System.Collections.Generic.IEnumerable<UiScreenAction> actions)
        {
            if (string.IsNullOrWhiteSpace(screenCode)) throw new ArgumentException("ScreenCode là bắt buộc.", "screenCode");
            return new UiScreenRuntimeForm(CreateRuntime(), screenCode, siteCode, CreateDesigner, actions);
        }
    }
}
