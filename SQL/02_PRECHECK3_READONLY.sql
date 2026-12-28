/* Chỉ đọc. N-06 / N-13 / N-14 và xác định bản sao hay máy đang chạy. Lưu toàn bộ kết quả làm log. */
SET NOCOUNT ON;
SELECT CONNECTIONPROPERTY('local_net_address') AS Ip, CONNECTIONPROPERTY('local_tcp_port') AS Port;
SELECT DB_NAME() AS DbName,@@SERVERNAME AS ServerName,(SELECT sqlserver_start_time FROM sys.dm_os_sys_info) AS SqlStart;
GO
/* Lịch sử restore và phiên đang nối (cần quyền msdb / VIEW SERVER STATE) */
SELECT TOP(5) restore_date,user_name FROM msdb.dbo.restorehistory WHERE destination_database_name=DB_NAME() ORDER BY restore_date DESC;
SELECT host_name,program_name,login_name,COUNT(*) AS Sessions,MAX(last_request_end_time) AS LastRequest
FROM sys.dm_exec_sessions WHERE is_user_process=1 AND database_id=DB_ID() GROUP BY host_name,program_name,login_name;
GO
SELECT MAX(CreatedAtUtc) AS LastHuCreatedUtc,SYSUTCDATETIME() AS NowUtc FROM MES.FVN_HandlingUnit;
SELECT MigrationVersion,MigrationName,AppliedAtUtc,HostName FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('424','425','426','427','428') ORDER BY MigrationVersion;
SELECT name,max_length/2 AS MaxChars FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_HandlingUnitOperation') AND name=N'IdempotencyKey';
/* Chứng từ còn DRAFT của kế hoạch LOT, và khóa dài hơn 170 */
SELECT OperationId,SiteCode,OperationType,OperationStatus,LEN(IdempotencyKey) AS KeyLen,LEFT(IdempotencyKey,60) AS KeyHead
FROM MES.FVN_HandlingUnitOperation
WHERE (IdempotencyKey LIKE N'LOTPLAN-%' AND OperationStatus='DRAFT') OR LEN(IdempotencyKey)>170;
/* N-14: đã ghi sổ ghép nhưng kế hoạch chưa LINKED */
SELECT p.LotPlanId,p.PlanStatus,o.OperationId,o.OperationStatus
FROM MES.FVN_LotPlan p JOIN MES.FVN_HandlingUnitOperation o
  ON o.IdempotencyKey LIKE N'LOTPLAN-'+CONVERT(nvarchar(20),p.LotPlanId)+N'-MERGE-%'
WHERE o.OperationStatus='POSTED' AND p.PlanStatus<>'LINKED';
/* Định nghĩa cần gửi lại */
SELECT SCHEMA_NAME(o.schema_id)+N'.'+o.name AS ObjectName,o.modify_date,m.definition
FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id
WHERE o.name LIKE N'usp[_]FVN[_]LotPlan[_]%' OR o.name LIKE N'usp[_]FVN[_]HandlingUnitOperation[_]%' OR o.name=N'usp_FVN_Label_Allocate';
