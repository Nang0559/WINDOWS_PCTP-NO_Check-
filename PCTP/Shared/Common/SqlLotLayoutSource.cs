using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Common
{
    /// <summary>
    /// Nguồn layout LOT thật từ MES: PUBLISHED + RETIRED (LOT cũ vẫn phải đọc được bằng layout cũ). DRAFT không đọc.
    /// </summary>
    public sealed class SqlLotLayoutSource : ILotLayoutSource
    {
        private readonly string _connectionString;

        public SqlLotLayoutSource(string connectionString = null)
        {
            // Không ném ở constructor: nguồn này được tạo lúc khởi động; thiếu cấu hình chỉ làm Load lỗi (catalog dùng V1).
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
        }

        public IList<LotNoLayout> Load(string siteCode, string lotType)
        {
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            var layouts = new Dictionary<long, LotNoLayout>();
            using (var cn = new SqlConnection(_connectionString))
            {
                cn.Open();
                using (var cmd = new SqlCommand(@"SELECT LayoutId,SiteCode,LotType,VersionNo,LayoutMode,LayoutStatus,
                           EffectiveFrom,MaxLotLength,RetiredAtUtc
                    FROM MES.FVN_LotNoLayout
                    WHERE SiteCode=@SiteCode AND LotType=@LotType AND LayoutStatus IN ('PUBLISHED','RETIRED');", cn))
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                    cmd.Parameters.Add("@LotType", SqlDbType.VarChar, 12).Value = lotType;
                    using (var r = cmd.ExecuteReader())
                    {
                        while (r.Read())
                        {
                            var layout = new LotNoLayout
                            {
                                LayoutId = Convert.ToInt64(r["LayoutId"]),
                                SiteCode = Convert.ToString(r["SiteCode"]),
                                LotType = Convert.ToString(r["LotType"]),
                                VersionNo = Convert.ToInt32(r["VersionNo"]),
                                LayoutMode = Convert.ToString(r["LayoutMode"]),
                                Status = Convert.ToString(r["LayoutStatus"]),
                                EffectiveFrom = Convert.ToDateTime(r["EffectiveFrom"]),
                                MaxLotLength = Convert.ToInt32(r["MaxLotLength"]),
                                RetiredAtUtc = r["RetiredAtUtc"] == DBNull.Value ? (DateTime?)null : Convert.ToDateTime(r["RetiredAtUtc"])
                            };
                            layouts[layout.LayoutId] = layout;
                        }
                    }
                }

                if (layouts.Count == 0) return new List<LotNoLayout>();

                using (var cmd = new SqlCommand(@"SELECT s.LayoutId,s.SequenceNo,s.SegmentCode,s.SegmentLength,s.ValueSource,
                           s.SourceParameter,s.FormatCode,s.IsRequired
                    FROM MES.FVN_LotNoLayoutSegment s
                    JOIN MES.FVN_LotNoLayout l ON l.LayoutId=s.LayoutId
                    WHERE l.SiteCode=@SiteCode AND l.LotType=@LotType AND l.LayoutStatus IN ('PUBLISHED','RETIRED')
                    ORDER BY s.LayoutId,s.SequenceNo;", cn))
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                    cmd.Parameters.Add("@LotType", SqlDbType.VarChar, 12).Value = lotType;
                    using (var r = cmd.ExecuteReader())
                    {
                        while (r.Read())
                        {
                            LotNoLayout layout;
                            if (!layouts.TryGetValue(Convert.ToInt64(r["LayoutId"]), out layout)) continue;
                            layout.Segments.Add(new LotNoLayoutSegment
                            {
                                SequenceNo = Convert.ToInt32(r["SequenceNo"]),
                                SegmentCode = Convert.ToString(r["SegmentCode"]),
                                Length = Convert.ToInt32(r["SegmentLength"]),
                                ValueSource = Convert.ToString(r["ValueSource"]),
                                SourceParameter = r["SourceParameter"] == DBNull.Value ? null : Convert.ToString(r["SourceParameter"]),
                                FormatCode = r["FormatCode"] == DBNull.Value ? null : Convert.ToString(r["FormatCode"]),
                                IsRequired = Convert.ToBoolean(r["IsRequired"])
                            });
                        }
                    }
                }
            }
            return new List<LotNoLayout>(layouts.Values);
        }
    }

    /// <summary>Tra MES.FVN_MaterialLot: LOT này có được lưu với layout EXTERNAL không (theo LotLayoutId, không đoán từ chuỗi).</summary>
    public sealed class SqlExternalLotLookup : IExternalLotLookup
    {
        private readonly string _connectionString;

        public SqlExternalLotLookup(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
        }

        public bool IsExternalLot(string siteCode, string lotNo)
        {
            if (string.IsNullOrWhiteSpace(_connectionString)) return false;
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT TOP (1) 1
                FROM MES.FVN_MaterialLot ml
                JOIN MES.FVN_LotNoLayout l ON l.LayoutId=ml.LotLayoutId
                WHERE ml.LotNo=@LotNo AND l.LayoutMode='EXTERNAL'
                  AND (@SiteCode IS NULL OR ml.SiteCode=@SiteCode);", cn))
            {
                cmd.Parameters.Add("@LotNo", SqlDbType.NVarChar, 120).Value = lotNo;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value =
                    string.IsNullOrWhiteSpace(siteCode) ? (object)DBNull.Value : siteCode.Trim().ToUpperInvariant();
                cn.Open();
                return cmd.ExecuteScalar() != null;
            }
        }
    }
}
