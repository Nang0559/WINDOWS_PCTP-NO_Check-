using System;
using System.Collections.Generic;
using DevExpress.XtraEditors;
using PCTP.Shared.Workflow;

namespace PCTP.Shared.MesControls
{
    /// <summary>Đổ trạng thái của Policy lên nút. Không gắn Click: handler cũ của form giữ nguyên.</summary>
    public sealed class FvnActionBinder<TAction>
    {
        private readonly Dictionary<TAction, Tuple<SimpleButton, string>> _buttons =
            new Dictionary<TAction, Tuple<SimpleButton, string>>();

        public void Bind(TAction action, SimpleButton button)
        {
            if (button == null) throw new ArgumentNullException(nameof(button));
            _buttons[action] = Tuple.Create(button, button.ToolTip ?? string.Empty);
        }

        public void Apply(FvnWorkflowState<TAction> state)
        {
            if (state == null) throw new ArgumentNullException(nameof(state));
            foreach (var pair in _buttons)
            {
                FvnActionState action;
                if (!state.Actions.TryGetValue(pair.Key, out action))
                    action = FvnActionState.Deny(null);   // policy không nói gì thì khóa

                SimpleButton button = pair.Value.Item1;
                string tip = pair.Value.Item2;
                button.Visible = action.Visible;
                button.Enabled = action.Enabled;
                button.ToolTip = action.Enabled || string.IsNullOrEmpty(action.DisabledReason)
                    ? tip : tip + "\n⛔ Chưa dùng được: " + action.DisabledReason;
            }
        }
    }
}
