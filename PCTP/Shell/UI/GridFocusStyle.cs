using System;
using System.Drawing;
using System.Runtime.CompilerServices;
using System.Windows.Forms;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Base;
using DevExpress.XtraGrid.Views.Grid;

namespace PCTP.Shell.UI
{
    /// <summary>
    /// Sửa toàn app: dòng / ô đang focus bị chữ trắng không đọc được.
    /// Nguyên nhân: skin Caramel vẽ chữ trắng cho dòng focus, nhưng nhiều form tự đặt BackColor nhạt trong RowCellStyle / RowStyle
    /// mà không đặt ForeColor. Ở đây gắn thêm một handler chạy SAU handler của form (đăng ký muộn hơn) để chọn ForeColor theo độ sáng
    /// của BackColor thực tế, và làm đậm nhẹ nền dòng focus để vẫn nhìn ra dòng đang chọn.
    /// Cài một lần ở Main_APP_Load: GridFocusStyle.Install().
    /// </summary>
    public static class GridFocusStyle
    {
        private static readonly ConditionalWeakTable<object, object> Seen = new ConditionalWeakTable<object, object>();
        private static bool _installed;

        public static void Install()
        {
            if (_installed) return;
            _installed = true;
            Application.Idle += (s, e) =>
            {
                foreach (Form form in Application.OpenForms) HookControl(form);
            };
        }

        private static void HookControl(Control control)
        {
            if (control == null || control.IsDisposed) return;
            object marker;
            if (Seen.TryGetValue(control, out marker)) return;
            Seen.Add(control, new object());

            var grid = control as GridControl;
            if (grid != null)
            {
                foreach (BaseView view in grid.Views) HookView(view);
                grid.ViewRegistered += (s, e) => HookView(e.View);
            }
            control.ControlAdded += (s, e) => HookControl(e.Control);
            foreach (Control child in control.Controls) HookControl(child);
        }

        private static void HookView(BaseView baseView)
        {
            var view = baseView as GridView;
            if (view == null) return;
            object marker;
            if (Seen.TryGetValue(view, out marker)) return;
            Seen.Add(view, new object());

            view.RowStyle += (s, e) => Fix((GridView)s, e.RowHandle, e.Appearance);
            view.RowCellStyle += (s, e) => Fix((GridView)s, e.RowHandle, e.Appearance);
        }

        private static void Fix(GridView view, int rowHandle, DevExpress.Utils.AppearanceObject appearance)
        {
            if (rowHandle < 0) return;
            bool focused = rowHandle == view.FocusedRowHandle || view.IsRowSelected(rowHandle);
            if (!focused || !appearance.Options.UseBackColor) return; // form không đổi nền => để skin tự lo
            Color back = appearance.BackColor;
            if (rowHandle == view.FocusedRowHandle) back = Blend(back, Color.FromArgb(120, 150, 200), 0.18);
            appearance.BackColor = back;
            appearance.ForeColor = Luminance(back) > 140 ? Color.Black : Color.White;
        }

        private static int Luminance(Color c)
        {
            return (int)(0.299 * c.R + 0.587 * c.G + 0.114 * c.B);
        }

        private static Color Blend(Color a, Color b, double t)
        {
            return Color.FromArgb(
                (int)(a.R + (b.R - a.R) * t),
                (int)(a.G + (b.G - a.G) * t),
                (int)(a.B + (b.B - a.B) * t));
        }
    }
}
