using System.Collections.Generic;

namespace PCTP.Shared.Workflow
{
    public enum FvnStepStatus { Pending, Current, Done, Skipped, Blocked, Cancelled }

    public sealed class FvnStepView
    {
        public FvnStepView(int number, string key, string title, FvnStepStatus status)
        {
            Number = number; Key = key; Title = title; Status = status;
        }

        public int Number { get; }
        public string Key { get; }
        public string Title { get; }
        public FvnStepStatus Status { get; }
        public string Caption { get { return Number + ". " + Title; } }
    }

    public sealed class FvnActionState
    {
        private FvnActionState(bool enabled, bool visible, string reason)
        {
            Enabled = enabled; Visible = visible; DisabledReason = reason;
        }

        public bool Enabled { get; }
        public bool Visible { get; }
        public string DisabledReason { get; }

        public static FvnActionState Allow() { return new FvnActionState(true, true, null); }
        public static FvnActionState Deny(string reason) { return new FvnActionState(false, true, reason); }
        public static FvnActionState Hide() { return new FvnActionState(false, false, null); }
        public static FvnActionState When(bool allowed, string reason) { return allowed ? Allow() : Deny(reason); }
    }

    public sealed class FvnWorkflowState<TAction>
    {
        private readonly List<FvnStepView> _steps = new List<FvnStepView>();

        public IReadOnlyList<FvnStepView> Steps { get { return _steps; } }
        public IDictionary<TAction, FvnActionState> Actions { get; } = new Dictionary<TAction, FvnActionState>();
        public string Hint { get; set; }
        /// <summary>null = cho nhập / quét.</summary>
        public string InputLockReason { get; set; }

        /// <summary>Số bước sinh theo thứ tự thêm, không gõ tay ở form.</summary>
        public void AddStep(string key, string title, FvnStepStatus status)
        {
            _steps.Add(new FvnStepView(_steps.Count + 1, key, title, status));
        }
    }

    public interface IFvnStatePolicy<in TContext, TAction>
    {
        FvnWorkflowState<TAction> Evaluate(TContext context);
    }
}
