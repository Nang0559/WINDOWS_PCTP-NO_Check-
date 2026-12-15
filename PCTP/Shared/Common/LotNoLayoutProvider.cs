using System;
using System.Collections.Concurrent;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Common
{
    /// <summary>
    /// Loads the persisted LayoutId/GearCode snapshot from a canonical MaterialLot and caches
    /// immutable published layout definitions by LayoutId. Never guesses a layout from LotNo text.
    /// </summary>
    public sealed class LotNoLayoutProvider
    {
        private readonly string _connectionString;
        private readonly ConcurrentDictionary<long, LotNoLayout> _cache =
            new ConcurrentDictionary<long, LotNoLayout>();

        public LotNoLayoutProvider(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public LotNoLayout GetForMaterialLot(long materialLotId, out string lotNo, out string gearCode)
        {
            lotNo = string.Empty;
            gearCode = string.Empty;
            if (materialLotId <= 0) throw new ArgumentOutOfRangeException("materialLotId");

            long layoutId;
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT LotNo,LotLayoutId,GearCode
                FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId;", cn))
            {
                cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = materialLotId;
                cn.Open();
                using (var reader = cmd.ExecuteReader())
                {
                    if (!reader.Read()) throw new InvalidOperationException("Không tìm thấy MaterialLotId=" + materialLotId + ".");
                    lotNo = Convert.ToString(reader["LotNo"]);
                    if (reader["LotLayoutId"] == DBNull.Value)
                        throw new InvalidOperationException("MaterialLot chưa được gắn LotLayoutId. Kiểm tra migration 163.");
                    layoutId = Convert.ToInt64(reader["LotLayoutId"]);
                    gearCode = reader["GearCode"] == DBNull.Value ? string.Empty : Convert.ToString(reader["GearCode"]);
                }
            }
            return GetByLayoutId(layoutId);
        }

        public LotNoParts ReadForMaterialLot(long materialLotId, out string gearCode)
        {
            string lotNo;
            LotNoLayout layout = GetForMaterialLot(materialLotId, out lotNo, out gearCode);
            LotNoParts parts = LotNoLayoutReader.Read(layout, lotNo);
            if (!string.Equals(gearCode ?? string.Empty, parts.GearCode ?? string.Empty, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("GearCode snapshot không khớp segment GEAR của LayoutId=" + layout.LayoutId + ".");
            return parts;
        }

        public LotNoLayout GetForLot(string siteCode, string partNo, string lotNo, out long materialLotId, out string gearCode)
        {
            materialLotId = 0;
            gearCode = string.Empty;
            if (string.IsNullOrWhiteSpace(siteCode) || string.IsNullOrWhiteSpace(partNo) || string.IsNullOrWhiteSpace(lotNo))
                throw new ArgumentException("SiteCode, PartNo và LotNo là bắt buộc.");

            long layoutId;
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT MaterialLotId,LotLayoutId,GearCode
                FROM MES.FVN_MaterialLot
                WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND LotNo=@LotNo;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode.Trim().ToUpperInvariant();
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = partNo.Trim();
                cmd.Parameters.Add("@LotNo", SqlDbType.NVarChar, 120).Value = lotNo.Trim();
                cn.Open();
                using (var reader = cmd.ExecuteReader())
                {
                    if (!reader.Read()) throw new InvalidOperationException("Không tìm thấy LOT theo Site + PartNo + LotNo.");
                    materialLotId = Convert.ToInt64(reader["MaterialLotId"]);
                    if (reader["LotLayoutId"] == DBNull.Value)
                        throw new InvalidOperationException("MaterialLot chưa được gắn LotLayoutId. Kiểm tra migration 163.");
                    layoutId = Convert.ToInt64(reader["LotLayoutId"]);
                    gearCode = reader["GearCode"] == DBNull.Value ? string.Empty : Convert.ToString(reader["GearCode"]);
                }
            }
            return GetByLayoutId(layoutId);
        }

        public MaterialLotContext GetContextForMaterialLot(long materialLotId)
        {
            string lotNo;
            string gearCode;
            LotNoLayout layout = GetForMaterialLot(materialLotId, out lotNo, out gearCode);
            return MaterialLotContext.Create(materialLotId, lotNo, gearCode, layout);
        }

        public MaterialLotContext GetContextForLot(string siteCode, string partNo, string lotNo)
        {
            long materialLotId;
            string gearCode;
            LotNoLayout layout = GetForLot(siteCode, partNo, lotNo, out materialLotId, out gearCode);
            return MaterialLotContext.Create(materialLotId, lotNo, gearCode, layout);
        }

        public LotNoLayout GetByLayoutId(long layoutId)
        {
            if (layoutId <= 0) throw new ArgumentOutOfRangeException("layoutId");
            LotNoLayout cached;
            if (_cache.TryGetValue(layoutId, out cached)) return cached;

            var layout = new LotNoLayout();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT LayoutId,SiteCode,LotType,VersionNo,LayoutMode,EffectiveFrom,MaxLotLength
                FROM MES.FVN_LotNoLayout WHERE LayoutId=@LayoutId;", cn))
            {
                cmd.Parameters.Add("@LayoutId", SqlDbType.BigInt).Value = layoutId;
                cn.Open();
                using (var reader = cmd.ExecuteReader())
                {
                    if (!reader.Read()) throw new InvalidOperationException("Không tìm thấy LotNoLayoutId=" + layoutId + ".");
                    layout.LayoutId = Convert.ToInt64(reader["LayoutId"]);
                    layout.SiteCode = Convert.ToString(reader["SiteCode"]);
                    layout.LotType = Convert.ToString(reader["LotType"]);
                    layout.VersionNo = Convert.ToInt32(reader["VersionNo"]);
                    layout.LayoutMode = Convert.ToString(reader["LayoutMode"]);
                    layout.EffectiveFrom = Convert.ToDateTime(reader["EffectiveFrom"]);
                    layout.MaxLotLength = Convert.ToInt32(reader["MaxLotLength"]);
                }
            }

            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT SequenceNo,SegmentCode,SegmentLength,ValueSource,
                       SourceParameter,FormatCode,IsRequired
                FROM MES.FVN_LotNoLayoutSegment WHERE LayoutId=@LayoutId ORDER BY SequenceNo;", cn))
            {
                cmd.Parameters.Add("@LayoutId", SqlDbType.BigInt).Value = layoutId;
                cn.Open();
                using (var reader = cmd.ExecuteReader())
                {
                    while (reader.Read())
                    {
                        layout.Segments.Add(new LotNoLayoutSegment
                        {
                            SequenceNo = Convert.ToInt32(reader["SequenceNo"]),
                            SegmentCode = Convert.ToString(reader["SegmentCode"]),
                            Length = Convert.ToInt32(reader["SegmentLength"]),
                            ValueSource = Convert.ToString(reader["ValueSource"]),
                            SourceParameter = reader["SourceParameter"] == DBNull.Value ? null : Convert.ToString(reader["SourceParameter"]),
                            FormatCode = reader["FormatCode"] == DBNull.Value ? null : Convert.ToString(reader["FormatCode"]),
                            IsRequired = Convert.ToBoolean(reader["IsRequired"])
                        });
                    }
                }
            }
            layout.Validate();
            return _cache.GetOrAdd(layoutId, layout);
        }

        /// <summary>Published definitions are immutable; call after an admin publishes/retires a version.</summary>
        public void Refresh()
        {
            _cache.Clear();
        }
    }
}