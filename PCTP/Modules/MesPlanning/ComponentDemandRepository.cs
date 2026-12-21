using System;
using System.Data;
using System.Data.SqlClient;
using System.Configuration;
namespace PCTP.Modules.MesPlanning
{
    public sealed class ComponentDemandRepository : IComponentDemandRepository
    {
        private readonly string _cs;
        public ComponentDemandRepository(string connectionString = null)
        {
            _cs=connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if(string.IsNullOrWhiteSpace(_cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }
        public DataTable GetPlanLines(string siteCode)
        {
            using(var cn=new SqlConnection(_cs))
            using(var cmd=new SqlCommand("MES.usp_FVN_ProductionPlan_List",cn))
            {
                cmd.CommandType=CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode",SqlDbType.NVarChar,30).Value=string.IsNullOrWhiteSpace(siteCode)?(object)DBNull.Value:siteCode.Trim();
                var dt=new DataTable(); using(var da=new SqlDataAdapter(cmd)) da.Fill(dt); return dt;
            }
        }
        public long GenerateDemand(long planLineId,string user)
        {
            using(var cn=new SqlConnection(_cs))
            using(var cmd=new SqlCommand("MES.usp_FVN_GenerateComponentDemandV2",cn))
            {
                cmd.CommandType=CommandType.StoredProcedure;
                cmd.Parameters.Add("@ProductionPlanLineId",SqlDbType.BigInt).Value=planLineId;
                cmd.Parameters.Add("@CreatedBy",SqlDbType.NVarChar,100).Value=user;
                cn.Open(); using(var rd=cmd.ExecuteReader())
                { if(!rd.Read()) throw new InvalidOperationException("Không nhận được mã yêu cầu linh kiện."); return Convert.ToInt64(rd["ComponentDemandId"]); }
            }
        }
        public DataTable GetDemandLines(long planLineId)
        {
            using(var cn=new SqlConnection(_cs))
            using(var cmd=new SqlCommand("MES.usp_FVN_ComponentDemand_ListV2",cn))
            {
                cmd.CommandType=CommandType.StoredProcedure; cmd.Parameters.Add("@ProductionPlanLineId",SqlDbType.BigInt).Value=planLineId;
                var dt=new DataTable(); using(var da=new SqlDataAdapter(cmd)) da.Fill(dt); return dt;
            }
        }
        public DataTable GetPartLots(string site,string partNo,string areaCode)
        {
            using(var cn=new SqlConnection(_cs))
            using(var cmd=new SqlCommand(@"
SELECT b.MaterialLotId,lot.LotNo,la.RepresentativeSlotId AS SlotId,
       CONCAT(lot.LotNo,N' | ',ISNULL(w.Name,b.LocationNo),N' | khả dụng ',CONVERT(nvarchar(40),b.OnHandQty-b.ReservedQty)) AS LotSlotDisplay,
       b.OnHandQty-b.ReservedQty AS AvailableQty
FROM MES.FVN_InventoryBalance b
JOIN MES.FVN_MaterialLot lot ON lot.MaterialLotId=b.MaterialLotId AND lot.SiteCode=b.SiteCode AND lot.PartNo=b.PartNo
JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=b.SiteCode AND la.LocationNo=b.LocationNo AND la.AreaCount=1 AND la.AreaCode=@AreaCode
 AND la.RepresentativeSlotId IS NOT NULL
LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=la.SiteCode AND w.WarehouseId=la.WarehouseId
WHERE b.SiteCode=@SiteCode AND b.PartNo=@PartNo
 AND b.StockState=CASE WHEN @AreaCode='WIP' THEN 'WIP' ELSE 'AVAILABLE' END
 AND b.OnHandQty>b.ReservedQty AND lot.LotStatus IN('AVAILABLE','RECEIVED')
ORDER BY lot.LotNo,la.RepresentativeSlotId;",cn))
            {
                cmd.Parameters.Add("@SiteCode",SqlDbType.NVarChar,30).Value=site;
                cmd.Parameters.Add("@PartNo",SqlDbType.NVarChar,100).Value=partNo;
                cmd.Parameters.Add("@AreaCode",SqlDbType.VarChar,8).Value=areaCode;
                var dt=new DataTable(); using(var da=new SqlDataAdapter(cmd)) da.Fill(dt); return dt;
            }
        }
        public DataTable GetWipSlots(string site)
        {
            using(var cn=new SqlConnection(_cs))
            using(var cmd=new SqlCommand(@"
SELECT s.SlotId,CONCAT(w.Name,N' / ',r.RackName,N' / Slot ',s.SlotNumber,N' / ',sm.LocationNo) AS SlotDisplay
FROM dbo.FVN_Slot s
JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId AND sm.IsPrimary=1 AND sm.IsActive=1
JOIN dbo.FVN_InventoryAreaSlot ar ON ar.SiteCode=s.SiteCode AND ar.SlotId=s.SlotId AND ar.AreaCode='WIP' AND ar.IsActive=1
WHERE s.SiteCode=@SiteCode AND s.IsActive=1 ORDER BY w.Name,r.RackName,s.SlotNumber;",cn))
            {
                cmd.Parameters.Add("@SiteCode",SqlDbType.NVarChar,30).Value=site;
                var dt=new DataTable(); using(var da=new SqlDataAdapter(cmd)) da.Fill(dt); return dt;
            }
        }
        public DataTable GetScannedLot(string site,string lotNo)
        {
            using(var cn=new SqlConnection(_cs))
            using(var cmd=new SqlCommand(@"
SELECT lot.MaterialLotId,lot.LotNo,lot.PartNo,ip.Description AS PartDescription,cl.IssuedQty AS LabelQty,
       lot.LotStatus,la.AreaCode,b.StockState,b.LocationNo,w.Name AS WarehouseName,la.RepresentativeSlotId AS SlotId,
       b.OnHandQty,b.OnHandQty-b.ReservedQty AS AvailableQty
FROM MES.FVN_MaterialLot lot
LEFT JOIN MES.FVN_ComponentLot cl ON cl.MaterialLotId=lot.MaterialLotId
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=lot.SiteCode AND ip.PartNo=lot.PartNo
LEFT JOIN MES.FVN_InventoryBalance b ON b.SiteCode=lot.SiteCode AND b.MaterialLotId=lot.MaterialLotId AND b.OnHandQty>0
LEFT JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=b.SiteCode AND la.LocationNo=b.LocationNo AND la.AreaCount=1
LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=la.SiteCode AND w.WarehouseId=la.WarehouseId
WHERE lot.SiteCode=@SiteCode AND lot.LotNo=@LotNo
ORDER BY CASE la.AreaCode WHEN 'PART' THEN 0 WHEN 'WIP' THEN 1 ELSE 2 END,b.LocationNo;",cn))
            {
                cmd.Parameters.Add("@SiteCode",SqlDbType.NVarChar,30).Value=site;
                cmd.Parameters.Add("@LotNo",SqlDbType.NVarChar,120).Value=lotNo;
                var dt=new DataTable(); using(var da=new SqlDataAdapter(cmd)) da.Fill(dt); return dt;
            }
        }
        public DataTable GetHandlingUnitForIssue(string site,string qrPayload)
        {
            using(var cn=new SqlConnection(_cs))
            using(var cmd=new SqlCommand("MES.usp_FVN_ComponentIssue_ResolveHandlingUnit",cn))
            {
                cmd.CommandType=CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode",SqlDbType.NVarChar,30).Value=site;
                cmd.Parameters.Add("@HandlingUnitQrPayload",SqlDbType.NVarChar,PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value=qrPayload;
                var dt=new DataTable(); using(var da=new SqlDataAdapter(cmd)) da.Fill(dt);
                AttachOpenCombineHold(cn,dt,site,qrPayload);
                return dt;
            }
        }
        /// <summary>234: thùng nằm trong tem ghép LOT (FVNG) còn OPEN đã được giữ chỗ cho tem đó; màn hình quét lẻ phải báo thay vì cho xuất lẻ.</summary>
        private static void AttachOpenCombineHold(SqlConnection cn,DataTable carton,string site,string qrPayload)
        {
            carton.Columns.Add("OpenCombineNo",typeof(string));
            carton.Columns.Add("OpenCombineQr",typeof(string));
            carton.Columns.Add("OpenCombineHeldQty",typeof(decimal));
            if(carton.Rows.Count==0) return;
            const string sql=@"
IF OBJECT_ID(N'MES.FVN_ComponentLotCombineLine',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ComponentLotCombine',N'U') IS NULL
    SELECT CAST(NULL AS nvarchar(20)) AS CombineNo,CAST(NULL AS nvarchar(40)) AS QrPayload,CAST(NULL AS decimal(19,6)) AS Quantity WHERE 1=0;
ELSE
    SELECT g.CombineNo,g.QrPayload,y.Quantity
    FROM MES.FVN_ComponentLotCombineLine y
    JOIN MES.FVN_ComponentLotCombine g ON g.ComponentLotCombineId=y.ComponentLotCombineId AND g.Status='OPEN'
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=y.HandlingUnitId
    WHERE h.SiteCode=@SiteCode AND h.QrPayload=@Qr
    ORDER BY g.ComponentLotCombineId;";
            var hold=new DataTable();
            using(var cmd=new SqlCommand(sql,cn))
            {
                cmd.Parameters.Add("@SiteCode",SqlDbType.NVarChar,30).Value=site;
                cmd.Parameters.Add("@Qr",SqlDbType.NVarChar,PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value=qrPayload;
                using(var da=new SqlDataAdapter(cmd)) da.Fill(hold);
            }
            if(hold.Rows.Count==0) return;
            var nos=new System.Collections.Generic.List<string>();
            decimal held=0M;
            foreach(DataRow h in hold.Rows){ nos.Add(Convert.ToString(h["CombineNo"])); held+=Convert.ToDecimal(h["Quantity"]); }
            foreach(DataRow r in carton.Rows)
            {
                r["OpenCombineNo"]=string.Join(", ",nos);
                r["OpenCombineQr"]=Convert.ToString(hold.Rows[0]["QrPayload"]);
                r["OpenCombineHeldQty"]=held;
            }
        }
        public DataTable GetHandlingUnitMaterialBalance(string site,string qrPayload)
        {
            using(var cn=new SqlConnection(_cs))
            using(var cmd=new SqlCommand("MES.usp_FVN_HandlingUnit_GetMaterialBalance",cn))
            {
                cmd.CommandType=CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode",SqlDbType.NVarChar,30).Value=site;
                cmd.Parameters.Add("@HandlingUnitQrPayload",SqlDbType.NVarChar,PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value=qrPayload;
                var dt=new DataTable(); using(var da=new SqlDataAdapter(cmd)) da.Fill(dt); return dt;
            }
        }
        public DataTable GetHandlingUnitIssueCandidates(string site,string partNo)
        {
            using(var cn=new SqlConnection(_cs))
            using(var cmd=new SqlCommand("MES.usp_FVN_ComponentHU_ListIssueCandidates",cn))
            {
                cmd.CommandType=CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode",SqlDbType.NVarChar,30).Value=site;
                cmd.Parameters.Add("@PartNo",SqlDbType.NVarChar,100).Value=partNo;
                var dt=new DataTable(); using(var da=new SqlDataAdapter(cmd)) da.Fill(dt); return dt;
            }
        }
        public DataTable SplitHandlingUnit(string site,string sourceQr,decimal splitQty,string reason,string user,string idempotencyKey)
        {
            throw new NotSupportedException("Thủ tục legacy MES.usp_FVN_ComponentHU_Split đã bị loại bỏ (migration 380). Hãy dùng HandlingUnitOperationService.DraftSplit + QR FVN v3.");
        }
        public DataTable MergeHandlingUnits(string site,System.Collections.Generic.IList<string> sourceQrs,string reason,string user,string idempotencyKey)
        {
            throw new NotSupportedException("Thủ tục legacy MES.usp_FVN_ComponentHU_Merge đã bị loại bỏ (migration 380). Hãy dùng HandlingUnitOperationService.DraftMerge + QR FVN v3.");
        }
        // ---------------- v3 HU label reader (thay usp_FVN_ComponentHU_LabelData đã xóa ở migration 380) ----------------
        private DataTable Fill(string proc,Action<SqlParameterCollection> bind,int timeout=60)
        {
            using(var cn=new SqlConnection(_cs))
            using(var cmd=new SqlCommand(proc,cn))
            {
                cmd.CommandType=CommandType.StoredProcedure; cmd.CommandTimeout=timeout;
                bind(cmd.Parameters);
                var dt=new DataTable(); using(var da=new SqlDataAdapter(cmd)) da.Fill(dt); return dt;
            }
        }
        public DataTable GetHandlingUnitLabels(string site,string qrList)
        {
            var qrs = new System.Collections.Generic.List<string>();
            if (!string.IsNullOrWhiteSpace(qrList))
                foreach (string raw in qrList.Split(new[] { ';' }, StringSplitOptions.RemoveEmptyEntries))
                {
                    string q = raw.Trim();
                    if (q.Length > 0) qrs.Add(q);
                }
            var dt = new DataTable();
            if (qrs.Count == 0) return dt;
            var placeholders = new string[qrs.Count];
            for (int i = 0; i < qrs.Count; i++) placeholders[i] = "@Qr" + i;
            string sql = @"
SELECT b.HandlingUnitId, b.SiteCode, b.ContainerCode, b.QrPayload, h.LabelId,
       b.PartNo, ip.Description AS PartDescription, b.MaterialLotId, b.LotNo,
       cl.TemNo, b.PackedQty, b.EffectivePackedQty, b.PartNotIssuedQty,
       b.WipRemainingQty, b.CartonMaterialState, b.HandlingUnitStatus,
       lc.LifecycleState
FROM MES.vw_FVN_HandlingUnitWipBalance b
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId = b.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId = b.HandlingUnitId
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = b.SiteCode AND ip.PartNo = b.PartNo
OUTER APPLY (SELECT TOP(1) c.TemNo FROM MES.FVN_ComponentLot c WHERE c.HandlingUnitId = b.HandlingUnitId ORDER BY c.ComponentLotId DESC) cl
WHERE b.SiteCode = @SiteCode
  AND b.QrPayload IN (" + string.Join(",", placeholders) + @")
ORDER BY b.QrPayload, b.LotNo;";
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand(sql, cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                for (int i = 0; i < qrs.Count; i++)
                    cmd.Parameters.Add(placeholders[i], SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = qrs[i];
                using (var da = new SqlDataAdapter(cmd)) da.Fill(dt);
            }
            return dt;
        }
        public DataTable SplitHandlingUnitMulti(string site,string sourceQr,string quantityList,string reason,string user,string idempotencyKey)
        {
            throw new NotSupportedException("Thủ tục legacy MES.usp_FVN_ComponentHU_SplitMulti đã bị loại bỏ (migration 380). Hãy dùng HandlingUnitOperationService.DraftSplit + QR FVN v3.");
        }
        public DataTable CreateLotCombine(string site,string lineList,string user,string idempotencyKey)
        {
            throw new NotSupportedException("Kiến trúc tem ghép FVNG| / ComponentLotCombine đã bị loại bỏ (migration 380). Hãy dùng HandlingUnitOperationService.DraftMerge + QR FVN v3.");
        }
        public DataTable GetLotCombine(string site,string combineQr)
        {
            throw new NotSupportedException("Kiến trúc tem ghép FVNG| / ComponentLotCombine đã bị loại bỏ (migration 380). Hãy dùng QR FVN v3.");
        }
        public DataTable VoidLotCombine(string site,string combineQr,string reason,string user)
        {
            throw new NotSupportedException("Kiến trúc tem ghép FVNG| / ComponentLotCombine đã bị loại bỏ (migration 380).");
        }
        public void MarkLotCombineIssued(string site,string combineQr,string issueNo,string user)
        {
            throw new NotSupportedException("Kiến trúc tem ghép FVNG| / ComponentLotCombine đã bị loại bỏ (migration 380).");
        }
        public DataTable PrintHandoverSlip(string site,string issueNo)
        {
            using(var cn=new SqlConnection(_cs))
            using(var cmd=new SqlCommand("MES.usp_FVN_ComponentIssue_PrintHandoverSlip",cn))
            {
                cmd.CommandType=CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode",SqlDbType.NVarChar,30).Value=site;
                cmd.Parameters.Add("@IssueNo",SqlDbType.NVarChar,80).Value=issueNo;
                var dt=new DataTable(); using(var da=new SqlDataAdapter(cmd)) da.Fill(dt); return dt;
            }
        }
        public DataTable PostIssueHandlingUnit(string site,string issueNo,long demandLineId,string qrPayload,int fromSlot,int toSlot,decimal qty,string user,string key,string combineQr=null)
        {
            using(var cn=new SqlConnection(_cs))
            using(var cmd=new SqlCommand("MES.usp_FVN_ComponentIssue_PostHandlingUnit",cn))
            {
                cn.Open();
                bool hasCombine=!string.IsNullOrWhiteSpace(combineQr);
                // Trigger tr_FVN_HandlingUnitMaterialEvent_CombineHold (migration 235) đọc SESSION_CONTEXT trên đúng kết nối này.
                if(hasCombine) SetCombineContext(cn,combineQr);
                try
                {
                cmd.CommandType=CommandType.StoredProcedure; cmd.CommandTimeout=90;
                cmd.Parameters.Add("@SiteCode",SqlDbType.NVarChar,30).Value=site;
                cmd.Parameters.Add("@IssueNo",SqlDbType.NVarChar,80).Value=issueNo;
                cmd.Parameters.Add("@ComponentDemandLineId",SqlDbType.BigInt).Value=demandLineId;
                cmd.Parameters.Add("@HandlingUnitQrPayload",SqlDbType.NVarChar,PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value=qrPayload;
                cmd.Parameters.Add("@FromSlotId",SqlDbType.Int).Value=fromSlot;
                cmd.Parameters.Add("@ToSlotId",SqlDbType.Int).Value=toSlot;
                var p=cmd.Parameters.Add("@Quantity",SqlDbType.Decimal); p.Precision=19;p.Scale=6;p.Value=qty;
                cmd.Parameters.Add("@IssuedBy",SqlDbType.NVarChar,100).Value=user;
                cmd.Parameters.Add("@IdempotencyKey",SqlDbType.NVarChar,180).Value=key;
                var dt=new DataTable(); using(var da=new SqlDataAdapter(cmd)) da.Fill(dt); return dt;
                }
                finally { if(hasCombine) SetCombineContext(cn,null); }
            }
        }

        private static void SetCombineContext(SqlConnection cn,string combineQr)
        {
            using(var ctx=new SqlCommand("EXEC sys.sp_set_session_context @key=N'FVN_COMBINE_QR', @value=@v;",cn))
            {
                ctx.Parameters.Add("@v",SqlDbType.NVarChar,40).Value=(object)combineQr??DBNull.Value;
                ctx.ExecuteNonQuery();
            }
        }

        public DataTable PostIssue(string site,string issueNo,long demandLineId,long lotId,int fromSlot,int toSlot,decimal qty,string user,string key)
        {
            using(var cn=new SqlConnection(_cs))
            using(var cmd=new SqlCommand("MES.usp_FVN_ComponentIssue_Post",cn))
            {
                cmd.CommandType=CommandType.StoredProcedure; cmd.CommandTimeout=60;
                cmd.Parameters.Add("@SiteCode",SqlDbType.NVarChar,30).Value=site;
                cmd.Parameters.Add("@IssueNo",SqlDbType.NVarChar,80).Value=issueNo;
                cmd.Parameters.Add("@ComponentDemandLineId",SqlDbType.BigInt).Value=demandLineId;
                cmd.Parameters.Add("@MaterialLotId",SqlDbType.BigInt).Value=lotId;
                cmd.Parameters.Add("@FromSlotId",SqlDbType.Int).Value=fromSlot;
                cmd.Parameters.Add("@ToSlotId",SqlDbType.Int).Value=toSlot;
                var p=cmd.Parameters.Add("@Quantity",SqlDbType.Decimal); p.Precision=19;p.Scale=6;p.Value=qty;
                cmd.Parameters.Add("@IssuedBy",SqlDbType.NVarChar,100).Value=user;
                cmd.Parameters.Add("@IdempotencyKey",SqlDbType.NVarChar,180).Value=key;
                var dt=new DataTable(); using(var da=new SqlDataAdapter(cmd)) da.Fill(dt); return dt;
            }
        }
    }
}