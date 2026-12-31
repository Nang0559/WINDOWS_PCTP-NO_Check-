using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.MesPlanning
{
    public interface IComponentRequestRepository
    {
        DataTable Create(long productionPlanLineId, string requestedBy, DateTime? neededAtUtc, string note);
        bool IsManualPlanLine(string siteCode, long productionPlanLineId);
        DataTable List(string siteCode, string status);
        DataTable GetLines(string siteCode, long componentRequestId);
        DataTable GetOpenRequestedByPlanLine(string siteCode, long productionPlanLineId);
        DataTable OpenReview(string siteCode, long productionPlanLineId, string actorCode, DateTime? neededAtUtc, string note);
        void SetReviewLine(string siteCode, long reviewLineId, decimal approvedQty, string reason, string actorCode);
        DataTable SubmitReview(string siteCode, long reviewId, string submittedBy, DateTime? neededAtUtc, string note);
        void Cancel(string siteCode, long componentRequestId, string cancelledBy, string reason);
        DataTable ReclassifyDemand(long productionPlanLineId, string actorCode, bool apply);
        DataTable SyncNoTrack(string siteCode, long productionPlanLineId, string actorCode, bool apply);
    }

    /// <summary>Phiếu "Request linh kiện" (migration 183): sản xuất yêu cầu, kho Linh kiện cấp PART → WIP.</summary>
    public sealed class ComponentRequestRepository : IComponentRequestRepository
    {
        private readonly string _connectionString;

        public ComponentRequestRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable Create(long productionPlanLineId, string requestedBy, DateTime? neededAtUtc, string note)
        {
            return Run("MES.usp_FVN_ComponentRequest_Create", cmd =>
            {
                cmd.Parameters.Add("@ProductionPlanLineId", SqlDbType.BigInt).Value = productionPlanLineId;
                cmd.Parameters.Add("@RequestedBy", SqlDbType.NVarChar, 100).Value = requestedBy;
                cmd.Parameters.Add("@NeededAtUtc", SqlDbType.DateTime2).Value = neededAtUtc.HasValue ? (object)neededAtUtc.Value : DBNull.Value;
                cmd.Parameters.Add("@Note", SqlDbType.NVarChar, 500).Value = string.IsNullOrWhiteSpace(note) ? (object)DBNull.Value : note.Trim();
            });
        }

        public bool IsManualPlanLine(string siteCode,long productionPlanLineId)
        {
            using(var cn=new SqlConnection(_connectionString))
            using(var cmd=new SqlCommand("DECLARE @Source varchar(8)='IFS'; IF COL_LENGTH(N'MES.FVN_ProductionPlanLine',N'ProductPartSource') IS NOT NULL EXEC sys.sp_executesql N'SELECT @Out=ProductPartSource FROM MES.FVN_ProductionPlanLine WHERE SiteCode=@Site AND ProductionPlanLineId=@Id;',N'@Site nvarchar(30),@Id bigint,@Out varchar(8) OUTPUT',@Site=@Site,@Id=@Id,@Out=@Source OUTPUT; SELECT @Source;",cn))
            {
                cmd.Parameters.Add("@Site",SqlDbType.NVarChar,30).Value=siteCode;
                cmd.Parameters.Add("@Id",SqlDbType.BigInt).Value=productionPlanLineId;
                cn.Open(); object source=cmd.ExecuteScalar();
                if(source==null||source==DBNull.Value) throw new InvalidOperationException("Không tìm thấy dòng kế hoạch sản xuất.");
                return string.Equals(Convert.ToString(source),"MANUAL",StringComparison.OrdinalIgnoreCase);
            }
        }

        public DataTable List(string siteCode, string status)
        {
            return Run("MES.usp_FVN_ComponentRequest_List", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@Status", SqlDbType.VarChar, 16).Value = string.IsNullOrWhiteSpace(status) ? (object)DBNull.Value : status;
            });
        }

        public DataTable GetLines(string siteCode, long componentRequestId)
        {
            return Run("MES.usp_FVN_ComponentRequest_Lines", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@ComponentRequestId", SqlDbType.BigInt).Value = componentRequestId;
            });
        }

        public DataTable GetOpenRequestedByPlanLine(string siteCode, long productionPlanLineId)
        {
            return Run("MES.usp_FVN_ComponentRequest_ByPlanLine", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@ProductionPlanLineId", SqlDbType.BigInt).Value = productionPlanLineId;
            });
        }

        public DataTable OpenReview(string siteCode, long productionPlanLineId, string actorCode, DateTime? neededAtUtc, string note)
        {
            return Run("MES.usp_FVN_ComponentDemandReview_Open", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@ProductionPlanLineId", SqlDbType.BigInt).Value = productionPlanLineId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actorCode;
                cmd.Parameters.Add("@NeededAtUtc", SqlDbType.DateTime2).Value = neededAtUtc.HasValue ? (object)neededAtUtc.Value : DBNull.Value;
                cmd.Parameters.Add("@Note", SqlDbType.NVarChar, 500).Value = string.IsNullOrWhiteSpace(note) ? (object)DBNull.Value : note.Trim();
            });
        }

        public void SetReviewLine(string siteCode, long reviewLineId, decimal approvedQty, string reason, string actorCode)
        {
            Run("MES.usp_FVN_ComponentDemandReview_SetLine", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@ComponentDemandReviewLineId", SqlDbType.BigInt).Value = reviewLineId;
                var qty = cmd.Parameters.Add("@ApprovedQty", SqlDbType.Decimal); qty.Precision = 19; qty.Scale = 6; qty.Value = approvedQty;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = string.IsNullOrWhiteSpace(reason) ? (object)DBNull.Value : reason.Trim();
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actorCode;
            });
        }

        public DataTable SubmitReview(string siteCode, long reviewId, string submittedBy, DateTime? neededAtUtc, string note)
        {
            return Run("MES.usp_FVN_ComponentDemandReview_Submit", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@ComponentDemandReviewId", SqlDbType.BigInt).Value = reviewId;
                cmd.Parameters.Add("@SubmittedBy", SqlDbType.NVarChar, 100).Value = submittedBy;
                cmd.Parameters.Add("@NeededAtUtc", SqlDbType.DateTime2).Value = neededAtUtc.HasValue ? (object)neededAtUtc.Value : DBNull.Value;
                cmd.Parameters.Add("@Note", SqlDbType.NVarChar, 500).Value = string.IsNullOrWhiteSpace(note) ? (object)DBNull.Value : note.Trim();
            });
        }

        public void Cancel(string siteCode, long componentRequestId, string cancelledBy, string reason)
        {
            Run("MES.usp_FVN_ComponentRequest_Cancel", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@ComponentRequestId", SqlDbType.BigInt).Value = componentRequestId;
                cmd.Parameters.Add("@CancelledBy", SqlDbType.NVarChar, 100).Value = cancelledBy;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 500).Value = reason;
            });
        }

        /// <summary>Phân loại lại nhu cầu linh kiện ĐÃ SINH (migration 195): BUY -> MAKE cho bán thành phẩm. apply=false chỉ xem trước.</summary>
        public DataTable ReclassifyDemand(long productionPlanLineId, string actorCode, bool apply)
        {
            return Run("MES.usp_FVN_ComponentDemand_Reclassify", cmd =>
            {
                cmd.Parameters.Add("@ProductionPlanLineId", SqlDbType.BigInt).Value = productionPlanLineId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actorCode;
                cmd.Parameters.Add("@Apply", SqlDbType.Bit).Value = apply;
            });
        }

        /// <summary>Migration 450: trạng thái / đồng bộ dòng NO_TRACK. apply=false chỉ đọc.</summary>
        public DataTable SyncNoTrack(string siteCode, long productionPlanLineId, string actorCode, bool apply)
        {
            return Run("MES.usp_FVN_ComponentDemand_SyncNoTrack", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@ProductionPlanLineId", SqlDbType.BigInt).Value = productionPlanLineId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actorCode;
                cmd.Parameters.Add("@Apply", SqlDbType.Bit).Value = apply;
            });
        }

        private DataTable Run(string procedure, Action<SqlCommand> bind)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(procedure, cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 30;
                bind(cmd);
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }
    }
}
