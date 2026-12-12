using System.Configuration;

namespace PCTP.Modules.CustomerOrderPart
{
    /// <summary>
    /// Cấu hình CORQ trong App.config (appSettings).
    /// IFS_OUTBOX_ENABLED (mặc định false): khi tắt, màn CORQ ẩn tab / cột / nút IFS. Procedure SQL vẫn ghi event vào outbox
    /// (nằm PENDING, không ảnh hưởng tồn kho); worker PCTP.IfsOutboxWorker chỉ cần chạy khi bật cờ và đã có API IFS.
    /// </summary>
    public static class CustomerOrderPartSettings
    {
        public const string IfsOutboxKey = "IFS_OUTBOX_ENABLED";
        public static bool IfsOutboxEnabled { get { return CustomerOrderPartUi.ParseFlag(ConfigurationManager.AppSettings[IfsOutboxKey]); } }
    }
}
