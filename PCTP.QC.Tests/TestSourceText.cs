using System.Text;
using System.Text.RegularExpressions;

namespace PCTP.QC.Tests;

/// <summary>Bỏ comment trước các assert "không được chứa", để ghi chú như "không CREATE OR ALTER" không làm test đỏ.</summary>
internal static class TestSourceText
{
    public static string SqlCode(string sql)
    {
        var code = new StringBuilder(sql.Length);
        int i = 0, n = sql.Length;
        while (i < n)
        {
            if (sql[i] == '\'')
            {
                int end = sql.IndexOf('\'', i + 1);
                end = end < 0 ? n - 1 : end;
                code.Append(sql, i, end - i + 1);
                i = end + 1;
            }
            else if (i + 1 < n && sql[i] == '-' && sql[i + 1] == '-')
            {
                int end = sql.IndexOf('\n', i);
                i = end < 0 ? n : end;
            }
            else if (i + 1 < n && sql[i] == '/' && sql[i + 1] == '*')
            {
                int depth = 1;
                i += 2;
                while (i < n && depth > 0)
                {
                    if (i + 1 < n && sql[i] == '/' && sql[i + 1] == '*') { depth++; i += 2; }
                    else if (i + 1 < n && sql[i] == '*' && sql[i + 1] == '/') { depth--; i += 2; }
                    else i++;
                }
            }
            else code.Append(sql[i++]);
        }
        return code.ToString();
    }

    /// <summary>Chỉ bỏ các dòng C# bắt đầu bằng //.</summary>
    public static string CsCode(string source) => Regex.Replace(source, @"(?m)^[ \t]*//.*$", string.Empty);
}
