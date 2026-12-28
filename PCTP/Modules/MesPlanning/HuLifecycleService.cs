using System;
using System.Data;
using System.Data.SqlClient;
using PCTP.ClassSQL;
using PCTP.Shared;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Sổ vòng đời HU THEO MIỀN (thành phẩm / linh kiện): cùng ba tập dữ liệu (HU hiện tại, sự kiện append-only, cạnh lineage nguồn -> đầu ra),
    /// chỉ khác loại LOT (FG / RAW). Một nơi duy nhất, thay cho truy vấn riêng của từng miền.
    /// </summary>
    public static class HuLifecycleService
    {
        /// <summary>Ba truy vấn dùng tham số @SiteCode và @LotType. Tách ra hàm thuần để kiểm thử nội dung mà không cần SQL.</summary>
        public static string BuildSql()
        {
            return @"
SELECT v.HandlingUnitId,v.QrPayload,v.ContainerCode,v.HandlingUnitStatus,v.LifecycleState,
       v.StateChangedAtUtc,v.PartNo,v.LotCount,v.EffectiveQty,
       STUFF
       (
           (
               SELECT N', '+x.LotNo
               FROM
               (
                   SELECT DISTINCT ml.LotNo
                   FROM MES.FVN_HandlingUnitContent c
                   JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
                   WHERE c.HandlingUnitId=v.HandlingUnitId AND ml.LotType=@LotType
               ) x
               ORDER BY x.LotNo
               FOR XML PATH(N''),TYPE
           ).value('.','nvarchar(max)'),1,2,N''
       ) AS LotChain
FROM MES.vw_FVN_HandlingUnitCurrent v
WHERE v.SiteCode=@SiteCode AND v.HandlingUnitType='BOX'
  AND EXISTS
  (
      SELECT 1 FROM MES.FVN_HandlingUnitContent c
      JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
      WHERE c.HandlingUnitId=v.HandlingUnitId AND ml.LotType=@LotType
  )
ORDER BY v.HandlingUnitId DESC;

SELECT e.LifecycleEventId,e.HandlingUnitId,h.QrPayload,e.EventType,e.FromState,e.ToState,
       e.QuantityBefore,e.QuantityAfter,e.OperationId,e.ActorCode,e.OccurredAtUtc
FROM MES.FVN_HandlingUnitLifecycleEvent e
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=e.HandlingUnitId
WHERE h.SiteCode=@SiteCode
  AND EXISTS
  (
      SELECT 1 FROM MES.FVN_HandlingUnitContent c
      JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
      WHERE c.HandlingUnitId=h.HandlingUnitId AND ml.LotType=@LotType
  )
ORDER BY e.OccurredAtUtc DESC,e.LifecycleEventId DESC;

SELECT DISTINCT s.HandlingUnitId AS SourceHandlingUnitId,sh.QrPayload AS SourceQr,
       o.HandlingUnitId AS OutputHandlingUnitId,oh.QrPayload AS OutputQr
FROM MES.FVN_HandlingUnitOperation op
JOIN MES.FVN_HandlingUnitOperationLine s ON s.OperationId=op.OperationId AND s.LineRole='SOURCE'
JOIN MES.FVN_HandlingUnitOperationLine o ON o.OperationId=op.OperationId AND o.LineRole='OUTPUT'
JOIN MES.FVN_HandlingUnit sh ON sh.HandlingUnitId=s.HandlingUnitId
JOIN MES.FVN_HandlingUnit oh ON oh.HandlingUnitId=o.HandlingUnitId
WHERE op.SiteCode=@SiteCode
  AND op.OperationStatus='POSTED'
  AND
  (
      EXISTS
      (
          SELECT 1 FROM MES.FVN_HandlingUnitContent c
          JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
          WHERE c.HandlingUnitId=s.HandlingUnitId AND ml.LotType=@LotType
      )
      OR EXISTS
      (
          SELECT 1 FROM MES.FVN_HandlingUnitContent c
          JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
          WHERE c.HandlingUnitId=o.HandlingUnitId AND ml.LotType=@LotType
      )
  )
ORDER BY SourceHandlingUnitId,OutputHandlingUnitId;";
        }

        public static DataSet Load(string site, HuDomain domain)
        {
            if (string.IsNullOrWhiteSpace(site)) throw new ArgumentException("Thiếu Site.", nameof(site));
            HuDomainProfile profile = HuDomainProfile.For(domain);
            var data = new DataSet();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(BuildSql(), cn) { CommandType = CommandType.Text, CommandTimeout = 90 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site.Trim();
                cmd.Parameters.Add("@LotType", SqlDbType.VarChar, 8).Value = profile.LotType;
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(data);
            }
            if (data.Tables.Count != 3)
                throw new InvalidOperationException("Không tải đủ ba tập dữ liệu sổ HU, sự kiện và lineage " + profile.Title + ".");
            data.Tables[0].TableName = "HUs";
            data.Tables[1].TableName = "Events";
            data.Tables[2].TableName = "Lineage";
            return data;
        }
    }
}
