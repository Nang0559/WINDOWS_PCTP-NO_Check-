using System;
using System.Configuration;
using System.Threading;
using PCTP.Modules.CustomerOrderPart.Ifs;

namespace PCTP.IfsOutboxWorker
{
    /// <summary>
    /// Tiến trình nền gửi MOVE PART → FG sang IFS từ MES.FVN_CustomerOrderPartIfsMoveOutbox.
    /// Chạy:  PCTP.IfsOutboxWorker.exe          (vòng lặp liên tục, Ctrl+C để dừng)
    ///        PCTP.IfsOutboxWorker.exe --once   (một lượt rồi thoát; dùng cho Task Scheduler)
    /// Cấu hình (App.config): connectionStrings FVN_PCTP; appSettings IFS_MOVE_URL, IFS_MOVE_TOKEN,
    /// IFS_MOVE_ID_FIELD (mặc định transactionId), IFS_MOVE_TIMEOUT_MS, IFS_MOVE_IDLE_SECONDS.
    /// Có thể chạy nhiều bản cùng lúc: claim dùng UPDLOCK/READPAST + lease.
    /// </summary>
    internal static class Program
    {
        private static int Main(string[] args)
        {
            try
            {
                string cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
                string url = ConfigurationManager.AppSettings["IFS_MOVE_URL"];
                string token = ConfigurationManager.AppSettings["IFS_MOVE_TOKEN"];
                string idField = ConfigurationManager.AppSettings["IFS_MOVE_ID_FIELD"];
                int timeout = ParseInt(ConfigurationManager.AppSettings["IFS_MOVE_TIMEOUT_MS"], 30000);
                int idle = ParseInt(ConfigurationManager.AppSettings["IFS_MOVE_IDLE_SECONDS"], 10);

                var worker = new CustomerOrderPartIfsOutboxWorker(
                    new SqlIfsMoveOutbox(cs), new IfsHttpMoveClient(url, token, idField, timeout),
                    s => Console.WriteLine(DateTime.UtcNow.ToString("u") + " " + s));

                if (Array.IndexOf(args, "--once") >= 0)
                {
                    Console.WriteLine("Processed: " + worker.RunOnce());
                    return 0;
                }
                using (var cts = new CancellationTokenSource())
                {
                    Console.CancelKeyPress += (s, e) => { e.Cancel = true; cts.Cancel(); };
                    worker.Run(cts.Token, TimeSpan.FromSeconds(idle));
                }
                return 0;
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine("FATAL: " + ex.Message);
                return 1;
            }
        }

        private static int ParseInt(string s, int fallback) { int v; return int.TryParse(s, out v) && v > 0 ? v : fallback; }
    }
}
