namespace PCTP.Framework.UiLayout
{
    public static partial class UiLayoutModule
    {
        /// <summary>Screen seeded by migration 056. Only screens listed here have a shell menu entry.</summary>
        public const string ComponentPoScreenCode = "COMPONENT_PO";

        /// <summary>RBAC function that owns the VIEW right of the COMPONENT_PO views (see migrations 044 and 056).</summary>
        public const string ComponentPoFunctionCode = "WAREHOUSE.COMPONENT_PO";
    }
}
