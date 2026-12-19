using System;
using System.Data;
using System.Data.SqlClient;
using PCTP.ClassSQL;

namespace PCTP.Shared.Labels
{
    /// <summary>Allocator thật: gọi MES.usp_FVN_Label_Allocate (migration 374). Chỉ cấp ID; QR do <see cref="FvnLabelIssuer"/> dựng ở C#.</summary>
    public sealed class SqlLabelIdAllocator : ILabelIdAllocator
    {
        public string Allocate(string siteCode, string labelCategory, string labelType, string idempotencyKey, string actorCode)
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand("MES.usp_FVN_Label_Allocate", cn) { CommandType = CommandType.StoredProcedure })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@LabelCategory", SqlDbType.VarChar, 10).Value = labelCategory;
                cmd.Parameters.Add("@LabelType", SqlDbType.VarChar, 8).Value = labelType;
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 180).Value = idempotencyKey;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = actorCode;
                SqlParameter id = cmd.Parameters.Add("@LabelId", SqlDbType.VarChar, 36);
                id.Direction = ParameterDirection.Output;
                cn.Open();
                cmd.ExecuteNonQuery();
                string labelId = id.Value as string;
                if (string.IsNullOrEmpty(labelId)) throw new InvalidOperationException("usp_FVN_Label_Allocate không trả LabelId.");
                return labelId;
            }
        }
    }
}
