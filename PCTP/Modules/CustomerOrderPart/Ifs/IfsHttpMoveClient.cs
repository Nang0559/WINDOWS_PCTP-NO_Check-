using System;
using System.Globalization;
using System.Net;
using System.Text;

namespace PCTP.Modules.CustomerOrderPart.Ifs
{
    /// <summary>
    /// Gửi MOVE tới endpoint IFS/integration API do công ty cung cấp (URL, token, tên trường trả về lấy từ cấu hình).
    /// KHÔNG tự bịa hợp đồng API IFS: JSON dưới đây là hợp đồng nội bộ PCTP; endpoint (API gateway / IFS projection)
    /// phải nhận đúng JSON này hoặc được map lại ở phía tích hợp. Header Idempotency-Key = EventKey.
    /// 2xx + có mã giao dịch → thành công. 408/429/5xx/timeout/lỗi mạng → thử lại. 4xx khác → DEAD (cần người xem).
    /// </summary>
    public sealed class IfsHttpMoveClient : IIfsMoveClient
    {
        private readonly string _url, _bearerToken, _idField;
        private readonly int _timeoutMs;

        public IfsHttpMoveClient(string url, string bearerToken, string transactionIdField = "transactionId", int timeoutMs = 30000)
        {
            if (string.IsNullOrWhiteSpace(url)) throw new ArgumentException("Thiếu IFS_MOVE_URL.");
            _url = url; _bearerToken = bearerToken; _idField = string.IsNullOrWhiteSpace(transactionIdField) ? "transactionId" : transactionIdField;
            _timeoutMs = timeoutMs;
        }

        public static string BuildPayload(IfsMoveEvent e)
        {
            return "{" +
                "\"eventKey\":" + Q(e.EventKey) + "," +
                "\"eventUid\":" + Q(e.EventUid.ToString("D")) + "," +
                "\"site\":" + Q(e.SiteCode) + "," +
                "\"partNo\":" + Q(e.PartNo) + "," +
                "\"lotNo\":" + Q(e.LotNo) + "," +
                "\"quantity\":" + e.Quantity.ToString(CultureInfo.InvariantCulture) + "," +
                "\"uom\":" + Q(e.UomCode) + "," +
                "\"fromLocation\":" + Q(e.FromLocationNo) + "," +
                "\"toLocation\":" + Q(e.ToLocationNo) + "," +
                "\"movementType\":\"MOVE\"}";
        }

        public IfsMoveResult Move(IfsMoveEvent e)
        {
            try
            {
                var req = (HttpWebRequest)WebRequest.Create(_url);
                req.Method = "POST"; req.ContentType = "application/json; charset=utf-8"; req.Timeout = _timeoutMs;
                req.Headers["Idempotency-Key"] = e.EventKey;
                if (!string.IsNullOrWhiteSpace(_bearerToken)) req.Headers["Authorization"] = "Bearer " + _bearerToken;
                byte[] body = Encoding.UTF8.GetBytes(BuildPayload(e));
                req.ContentLength = body.Length;
                using (var s = req.GetRequestStream()) s.Write(body, 0, body.Length);
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var rd = new System.IO.StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                    return Parse(rd.ReadToEnd());
            }
            catch (WebException ex)
            {
                var resp = ex.Response as HttpWebResponse;
                if (resp == null) return IfsMoveResult.Fail("Mạng/timeout: " + ex.Message, true);
                int code = (int)resp.StatusCode;
                string text = string.Empty;
                try { using (var rd = new System.IO.StreamReader(resp.GetResponseStream(), Encoding.UTF8)) text = rd.ReadToEnd(); } catch { }
                if (text.Length > 500) text = text.Substring(0, 500);
                return IfsMoveResult.Fail("HTTP " + code + ": " + text, code == 408 || code == 429 || code >= 500);
            }
        }

        /// <summary>Lấy giá trị chuỗi của trường mã giao dịch trong JSON phẳng; không phụ thuộc thư viện JSON.</summary>
        public IfsMoveResult Parse(string json)
        {
            string id = ReadStringField(json, _idField);
            return string.IsNullOrWhiteSpace(id) ? new IfsMoveResult { Success = true, ExternalTransactionId = null } : IfsMoveResult.Ok(id);
        }

        internal static string ReadStringField(string json, string field)
        {
            if (string.IsNullOrEmpty(json)) return null;
            string needle = "\"" + field + "\"";
            int i = json.IndexOf(needle, StringComparison.Ordinal);
            if (i < 0) return null;
            i = json.IndexOf(':', i + needle.Length);
            if (i < 0) return null;
            i++;
            while (i < json.Length && char.IsWhiteSpace(json[i])) i++;
            if (i >= json.Length) return null;
            if (json[i] == '"')
            {
                int j = i + 1; var sb = new StringBuilder();
                while (j < json.Length && json[j] != '"') { if (json[j] == '\\' && j + 1 < json.Length) j++; sb.Append(json[j]); j++; }
                return sb.ToString();
            }
            int k = i;
            while (k < json.Length && json[k] != ',' && json[k] != '}' && !char.IsWhiteSpace(json[k])) k++;
            string v = json.Substring(i, k - i);
            return v == "null" ? null : v;
        }

        private static string Q(string s)
        {
            var sb = new StringBuilder("\"");
            foreach (char c in s ?? string.Empty)
            {
                if (c == '"' || c == '\\') sb.Append('\\').Append(c);
                else if (c < 0x20) sb.Append("\\u").Append(((int)c).ToString("x4"));
                else sb.Append(c);
            }
            return sb.Append('"').ToString();
        }
    }
}
