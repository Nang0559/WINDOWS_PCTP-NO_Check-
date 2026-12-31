/* Chuyển nhu cầu ĐÃ SINH của dòng kế hoạch 46 sang quy tắc 451. Mặc định CHỈ XEM TRƯỚC (@Apply = 0).
   Chỉ đổi @Apply = 1 sau khi truy vấn số 4 trong 451_VERIFY_READONLY.sql trả toàn 0 và đã sao lưu.
   Apply KHÔNG hoàn tác bằng 451_ROLLBACK (rollback không sửa dữ liệu). */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 64680, N'Chỉ chạy trong FVN_PCTP.', 1;
EXEC MES.usp_FVN_ComponentDemand_SyncNoTrack
     @SiteCode = N'VN2W', @ProductionPlanLineId = 46, @ActorCode = N'<user>', @Apply = 0;
